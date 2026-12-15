"""語彙のデコード時ブースト（層2）。MLXなどhaas-ja-localのバックエンド上で動く自作実装。

規則は公式（third-intelligence/Haas-ASR の boosting.py）が使う NeMo の実装に合わせた:

- 登録語のトークン列で木を作る。語の i 番目のトークンの加点は
  i=0 で CONTEXT_SCORE、i>0 で CONTEXT_SCORE*DEPTH_SCALING + ln(i+1)
  （NeMo ContextGraph._get_token_score）
- 語の途中で外れたら、それまでの加点を取り消す（負の点）。語を言い切った後は取り消さない
  （NeMo BoostingTreeStorage の backoff_weight）
- 加点は alpha 倍して、ブランク以外のトークンの生ロジットに足す。
  素のロジットでブランクが最大のときはブランクのまま（NeMo tdt_label_looping の
  "preserve blank / non-blank category"）。durationは素のロジットのまま

`word_forms`・`has_speech`・`guarded` は公式 boosting.py（Apache-2.0、コミット acc614f）を
haas-ja-local のトークナイザ向けに写したもの。
"""

from __future__ import annotations

import difflib
import math
from collections import deque
from collections.abc import Iterable, Sequence
from dataclasses import dataclass
from typing import Any

import numpy as np
from haas_ja_local.decode import Backend, TimedToken

from haas2me._vendor.vocabulary import Vocabulary

WORD_START = "▁"
CONTEXT_SCORE = 1.0
DEPTH_SCALING = 1.0
SPEECH_RMS = 0.012
SAMPLE_RATE = 16000
SPEECH_FRAME = int(0.03 * SAMPLE_RATE)


class BoostTree:
    """登録語のトークン列の木（Aho-Corasick）。状態0が根。"""

    def __init__(
        self,
        sequences: Iterable[Sequence[int]],
        vocab_size: int,
        *,
        context_score: float = CONTEXT_SCORE,
        depth_scaling: float = DEPTH_SCALING,
    ) -> None:
        self.vocab_size = vocab_size
        self.children: list[dict[int, int]] = [{}]
        self.node_score: list[float] = [0.0]
        self.is_end: list[bool] = [False]
        for seq in sequences:
            seq = [int(t) for t in seq]
            if not seq:
                continue
            if any(not 0 <= t < vocab_size for t in seq):
                raise ValueError(f"token id out of range in {seq}")
            node = 0
            for i, token in enumerate(seq):
                nxt = self.children[node].get(token)
                if nxt is None:
                    score = context_score if i == 0 else context_score * depth_scaling + math.log(i + 1)
                    nxt = len(self.children)
                    self.children[node][token] = nxt
                    self.children.append({})
                    self.node_score.append(self.node_score[node] + score)
                    self.is_end.append(False)
                node = nxt
            self.is_end[node] = True

        # 失敗時の戻り先（その状態までの列の、木に載っている最長の真の接尾辞）
        self.fail: list[int] = [0] * len(self.children)
        queue = deque(self.children[0].values())
        while queue:
            node = queue.popleft()
            for token, child in self.children[node].items():
                f = self.fail[node]
                while f and token not in self.children[f]:
                    f = self.fail[f]
                target = self.children[f].get(token, 0)
                self.fail[child] = target if target != child else 0
                queue.append(child)
        # 戻るときの点。語を言い切った状態からは取り消さない
        self.backoff: list[float] = [
            0.0 if self.is_end[s] else self.node_score[self.fail[s]] - self.node_score[s]
            for s in range(len(self.children))
        ]
        self._scores: dict[int, np.ndarray] = {}

    def __bool__(self) -> bool:
        return len(self.children) > 1

    def advance(self, state: int, token: int) -> tuple[float, int]:
        """stateでtokenを出したときの(加点, 次の状態)。"""
        score = 0.0
        s = state
        while True:
            child = self.children[s].get(token)
            if child is not None:
                return score + self.node_score[child] - self.node_score[s], child
            if s == 0:
                return score, 0
            score += self.backoff[s]
            s = self.fail[s]

    def scores(self, state: int) -> np.ndarray:
        """stateでの全トークンの加点 [vocab_size] float32（alphaを掛ける前）。"""
        cached = self._scores.get(state)
        if cached is not None:
            return cached
        chain, acc, s = [], 0.0, state
        while True:
            chain.append((s, acc))
            if s == 0:
                break
            acc += self.backoff[s]
            s = self.fail[s]
        out = np.full(self.vocab_size, acc, dtype=np.float32)
        for s, base in reversed(chain):  # 手前の状態（長い一致）が後から上書きする
            for token, child in self.children[s].items():
                out[token] = base + self.node_score[child] - self.node_score[s]
        self._scores[state] = out
        return out


def word_forms(tokenizer, word: str) -> list[list[int]]:
    """wordをブーストするトークン列: 発話の途中（語頭記号なし）と発話の先頭（あり）。

    公式 boosting.word_forms と同じ。語頭記号は単独のpiece（▁ ハ ー ス）か先頭pieceに付いている
    （▁大 和）。付いている場合は、同じ文字で語頭記号なしのpiece（1つ、または1文字ずつ）に置き換える。
    """
    sp = tokenizer._sp
    ids = [int(i) for i in sp.encode(word)]
    first = sp.id_to_piece(ids[0]) if ids else ""
    if not first.startswith(WORD_START):
        return [ids]
    rest = first[len(WORD_START) :]
    inside = (_pieces(sp, [rest]) or _pieces(sp, list(rest))) if rest else []
    if inside is None or not inside + ids[1:]:
        return [ids]
    return [inside + ids[1:], ids]


def _pieces(sp, pieces: list[str]) -> list[int] | None:
    ids = [int(sp.piece_to_id(p)) for p in pieces]
    return ids if [sp.id_to_piece(i) for i in ids] == pieces else None


def build_tree(vocabulary: Vocabulary, tokenizer) -> BoostTree:
    sequences = [seq for spelling in vocabulary.spellings for seq in word_forms(tokenizer, spelling)]
    return BoostTree(sequences, tokenizer.vocab_size)


@dataclass(frozen=True)
class DualDecode:
    plain: list[TimedToken]  # ブーストなし
    boosted: list[TimedToken]  # ブーストあり（木が空ならplainと同じ）
    steps: int  # step（予測ネットワーク+joint）を呼んだ回数


@dataclass
class _Cursor:
    t: int
    last: int
    state: Any
    symbols: int


def _run(
    backend: Backend,
    encoded: Any,
    cur: _Cursor,
    out: list[TimedToken],
    tree: BoostTree | None,
    alpha: float,
) -> tuple[int, tuple[_Cursor, int] | None]:
    """curからgreedy TDTを最後まで進める（haas_ja_local.decode.greedy_tdtと同じ規則）。

    treeがあれば加点して選ぶ。戻り値は(stepの回数, 素の選択と最初に食い違った位置)。
    食い違い位置は(その直前のカーソル, その時点のoutの長さ)で、素のデコードをそこから続けられる。
    """
    cfg = backend.config
    n_vocab = cfg.vocab_size + 1
    blank = cfg.blank_id
    total = backend.num_frames(encoded)
    bstate = 0
    steps = 0
    fork: tuple[_Cursor, int] | None = None
    while cur.t < total:
        logits, new_state = backend.step(encoded, cur.t, cur.last, cur.state)
        steps += 1
        k = int(np.argmax(logits[:n_vocab]))
        d = int(cfg.durations[int(np.argmax(logits[n_vocab:]))])
        if k == blank:
            cur.t += max(d, 1)
            cur.symbols = 0
            continue
        if tree is not None:
            kb = int(np.argmax(logits[:blank] + alpha * tree.scores(bstate)))
            if kb != k and fork is None:
                fork = (_Cursor(cur.t, cur.last, cur.state, cur.symbols), len(out))
            k = kb
            _, bstate = tree.advance(bstate, k)
        out.append(TimedToken(k, cur.t, d))
        cur.last, cur.state = k, new_state
        cur.t += d
        if d == 0:
            cur.symbols += 1
            if cur.symbols >= cfg.max_symbols:
                cur.t += 1
                cur.symbols = 0
        else:
            cur.symbols = 0
    return steps, fork


def decode_dual(backend: Backend, encoded: Any, tree: BoostTree | None, alpha: float) -> DualDecode:
    """エンコーダ出力1つを、ブーストあり・なしの両方でデコードする。

    ブーストありを先に走らせ、素の選択と最初に食い違った所からだけ素のデコードをやり直す。
    食い違いが無ければ1回分の計算で済む。
    """
    if not tree:
        tree = None
    start = _Cursor(0, backend.config.blank_id, backend.init_state(), 0)
    boosted: list[TimedToken] = []
    steps, fork = _run(backend, encoded, start, boosted, tree, alpha)
    if fork is None:
        return DualDecode(boosted, boosted, steps)
    cursor, n = fork
    plain = boosted[:n]
    more, _ = _run(backend, encoded, cursor, plain, None, alpha)
    return DualDecode(plain, boosted, steps + more)


def has_speech(audio: np.ndarray, rms: float = SPEECH_RMS) -> bool:
    """30msのフレームのどれかがrms以上の大きさか（公式 boosting.has_speech と同じ）。"""
    audio = np.asarray(audio, dtype=np.float32).ravel()
    if not audio.size:
        return False
    padded = np.pad(audio, (0, -audio.size % SPEECH_FRAME))
    frames = padded.reshape(-1, SPEECH_FRAME)
    return bool((np.sqrt((frames**2).mean(axis=1)) >= rms).any())


def guarded(plain: str, boosted: str, vocabulary: Vocabulary) -> str:
    """boostedのうち、plainと同じ所と登録語を丸ごと含む変更だけ採用し、他はplainに戻す
    （公式 boosting.guarded と同じ）。"""
    found = [(start, end) for start, end, _ in vocabulary.find(boosted)]
    matcher = difflib.SequenceMatcher(None, plain, boosted, autojunk=False)
    out = []
    for tag, i1, i2, j1, j2 in matcher.get_opcodes():
        if tag == "equal" or (tag in ("replace", "insert") and any(s < j2 and e > j1 for s, e in found)):
            out.append(boosted[j1:j2])
        elif tag == "delete" and i2 - i1 <= 1 and any(j1 in (s, e) for s, e in found):
            continue
        else:
            out.append(plain[i1:i2])
    return "".join(out)
