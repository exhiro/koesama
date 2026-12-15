"""アプリ本体（Swift）の子プロセスとして動く受け口。標準入出力で1行1JSONをやりとりする。

ネットワークのポートは開かない。標準出力にはJSONだけを書く（それ以外は標準エラーへ）。

アプリ → エンジン
  {"type": "start"}                     録音を始める（途中の録音があれば捨てる）
  {"type": "screen", "text": "文字"}    録音中に1回: 入力先の窓に出ている文字（設定で有効なとき）。エンジンは語だけを抜いて、
                                        聞き違えられたカタカナ語を直すのに使う（screen.py）。文字そのものは保存しない
  {"type": "audio", "pcm": "<base64>"}  16kHz・モノラル・16bitリトルエンディアンのPCM。長さは自由（30ms前後を想定）
  {"type": "stop"}                      録音を終える。残りを確定して "stopped" を返す
  {"type": "stop", "target": "文章"}    指示のキーで録音したとき。今話した言葉を「指示」として target に実行し、
                                        結果を "stopped" の text で返す（mode は "instruct"。失敗時は text が空）
  {"type": "stop", "instruction": "指示", "target": "文章"}
                                        録音中に数字キーで指示を選んだとき。今話した文章に指示を実行する。
                                        何も話していなければ target（選択中か直前の文章。省略可）に実行する。
                                        "stopped" の mode は "command"、on_target は target に実行したかどうか
  {"type": "start", "trial": true}      試し聞き（設定画面の「言ってみる」）。保存も整えもしない。
                                        stop / cancel には "stopped" でなく "heard" を返す
  {"type": "cancel"}                    録音を捨てる（保存もしない分は保存しない）。"stopped" を返す
  {"type": "stop", ..., "command": "合言葉"}  数字キーの指示では合言葉も付ける（どのLLMで実行するかは合言葉で決まる）
  {"type": "reload"}                    語彙・指示・別のLLM・画面の語の設定ファイルを読み直す。"ready" を返す
  {"type": "llm", "tier": "auto" | "ume" | "take" | "matsu"}   整え用LLMを入れ替える。"ready" を返す
  {"type": "keys", "keys": {"名前": "APIキー"}}  別のLLMのAPIキー（アプリがキーチェーンから渡す。返事はしない）
  {"type": "start", "language": "en"}   この録音は英語で聞く（英語のモデルが無ければ error を返して日本語で聞く）。
                                        英語では整えない（句読点と大文字は音声認識が付ける）
  {"type": "saving", "on": true, "days": 30}
                                        録音と認識結果を保存するか（設定の「開発者向け」。アプリが起動時と変更時に送る）。
                                        on のとき、days 日より前のものを消す（0 は消さない）。返事はしない
  {"type": "recordings_delete"}         保存してある録音と認識結果をすべて消す。返事はしない
  {"type": "screen_forget"}             画面の語をすべて忘れる（メモリも、ファイルも）。返事はしない
  {"type": "quit"}                      終了（標準入力を閉じても終了する）

エンジン → アプリ
  {"type": "ready", "words": 登録語の数, "commands": [{"trigger": "合言葉", "instruction": "指示"}, ...]}
                                        commands は commands.txt の順。アプリは数字キー 1〜9 に順に割り当てる
  {"type": "update", "settled": "確定済みの全文", "pending": "開いているフレーズの今の読み",
   "stable": pendingのうち前回の読みと一致した先頭の文字数, "model_ms": 今回の読みにかかった時間,
   "command": "合言葉", "body": "合言葉より前の本文"}
                                        command と body は、いまの文章が合言葉で終わっているときだけ付く
                                        （自由な指示では、合言葉を言った時点から付く。command は合言葉より後ろに
                                        話した指示で、まだ無ければ空文字。"free": true も付く）。
                                        アプリは「合言葉が通じた」表示に切り替える
  {"type": "heard", "plain": "語彙なしで認識した文字", "text": "いまの語彙で直した後の文字"}
                                        試し聞きの結果（句読点は除く）
  {"type": "polishing", "text": "認識した全文", "command": "指示", "model": "名前", "estimate": 1.2}
                                        （estimate は、この処理にかかりそうな秒数。command が null のときは全文の整え直し）
                                        指示を実行し始めた（stopped の前に1回）。model は別のLLM（models.txt）に
                                        送るときだけ付く。時間がかかるので、アプリは待ちの表示を出す
  {"type": "stopped", "text": "入力欄に入れる文章", "raw": "認識した全文", "phrases": フレーズ数,
   "mode": "raw"（そのまま）| "polish"（整えた）| "command"（声のコマンドを実行した）}

整えるのはフレーズが確定するたび（話している最中）。update の settled は整えた後の文章。
録音を終えた時点で残っているのは最後のフレーズだけなので、長く話しても終わりの待ち時間は伸びない。
  {"type": "error", "message": "..."}

差し込み方との対応（READMEの「ライブプレビュー」）:
  ポップアップのみ      … stopped の text だけ入力欄へ
  安定部分のみ差し込み  … settled + pending[:stable] を入力欄へ、pending[stable:] をポップアップへ
  すべて差し込み        … settled + pending を入力欄へ
settled は伸びるだけで、前に出した内容が変わることはない。pending[:stable] は次の読みで変わりうる。
"""

from __future__ import annotations

import base64
import binascii
import json
import queue
import threading
import time
from collections.abc import Callable, Iterable
from pathlib import Path
from typing import TextIO

from collections import deque

import numpy as np

from haas2me._vendor.segmenter import SegmenterConfig
from haas2me.engine import SAMPLE_RATE, Engine, load_vocabulary
from haas2me.live import LiveSession, Settled
from haas2me.polish import PUNCTUATION, Polisher, split_command, split_keyword
from haas2me.screen import ScreenWords
from haas2me.timing import Estimator
from haas2me.store import Store, prune, save_session, wipe


def common_prefix(a: str, b: str) -> int:
    n = 0
    for x, y in zip(a, b, strict=False):
        if x != y:
            break
        n += 1
    return n


FRAME = 480  # 30ms。届いた音声はこの長さに切りそろえてから区切りの判定にかける


class NoiseFloor:
    """部屋の雑音の大きさを見積もり、「無音」と判定する線を決める。

    公式デモの固定値（0.012）は、MacBookの内蔵マイクでは普通の声の半分ほどの高さで、小声が無音扱いになる
    （2026-11-26、実際の録音107フレーズで確認: 発話フレームの中央値0.023、無音フレームの中央値0.004）。
    直近約12秒のフレームの静かな側（下位10%）を雑音とみなし、その2.5倍を線にする。録音をまたいで覚えておく。
    """

    LOW, HIGH, START = 0.004, 0.012, 0.008

    def __init__(self) -> None:
        self.recent: deque[float] = deque(maxlen=400)

    def add(self, frame: np.ndarray) -> None:
        self.recent.append(float(np.sqrt(np.mean(np.square(frame)))))

    def threshold(self) -> float:
        if len(self.recent) < 30:
            return self.START
        floor = float(np.percentile(np.fromiter(self.recent, dtype=np.float64), 10))
        return min(max(floor * 2.5, self.LOW), self.HIGH)


class Server:
    def __init__(
        self,
        engine: Engine,
        out: TextIO,
        *,
        store_factory: Callable[[], Store | None] = lambda: None,
        vocab_path: Path | None = None,
        extra_words: list[str] | None = None,
        alpha: float = 2.0,
        wall_clock: bool = True,
        polisher: Polisher | None = None,
        style: str = "punct",
        commands: dict[str, str] | None = None,
        keyword: str | tuple[str, ...] | None = None,
        routes: dict | None = None,
        config_loader: Callable[[], tuple] | None = None,
        llm_loader: Callable[[str], Polisher] | None = None,
        estimator: Estimator | None = None,
        screen: ScreenWords | None = None,
        data_dir: Path | None = None,
        english_loader=None,
    ) -> None:
        # 英語: {"type":"start","language":"en"} の録音だけ、英語の音声認識で聞く。最初に使う時に読み込む
        self.english_loader, self.english, self.language = english_loader, None, "ja"
        self.data_dir = data_dir  # 録音と認識結果の置き場（古いものを消す・全部消すときに使う。None なら消さない）
        self.saving, self.keep_days, self.pruned_on = False, 0, ""  # 保存するか（既定はしない。アプリが "saving" で伝える）、何日残すか、最後に古いものを消した日
        self.screen = screen or ScreenWords()  # 画面の語（読みの置き場が無ければ、覚えずに使うだけ）
        self.learned_at = 0.0  # 画面の語の読みを最後に聞き終えた時刻
        self.typed: deque[str] = deque(maxlen=5)  # 直近に入力した文章（メモリの中だけ。利用者の直しを拾うのに使う）
        self.estimator = estimator or Estimator()  # 待ち時間の見積もり（実績は sessions.jsonl の timing）
        self.timing: dict[str, dict] = {}  # この録音の終わりの処理にかかった時間
        self.llm_loader = llm_loader  # 段階の名前 → 読み込んだLLM
        self.routes = routes or {}  # 合言葉 → 別のLLM（remote.Remote）。無い指示は手元のLLMで実行する
        self.config_loader = config_loader  # reload のとき (commands, keyword, routes) を読み直す
        self.keys: dict[str, str] = {}  # 別のLLMの名前 → APIキー
        self.polisher = polisher
        self.style = style
        self.commands = commands or {}
        self.trial, self.heard = False, []  # 試し聞きの最中か、そこで認識した文字（語彙なし）
        self.keyword = keyword
        self.engine = engine
        self.out = out
        self.store_factory = store_factory
        self.vocab_path = vocab_path
        self.extra_words = extra_words or []
        self.alpha = alpha
        self.wall_clock = wall_clock
        self.session: LiveSession | None = None
        self.store: Store | None = None
        self.settled: list[str] = []  # 確定したフレーズ（整えた後）
        self.raw: list[str] = []  # 確定したフレーズ（認識結果そのまま）
        self.previous = ""
        self.noise = NoiseFloor()
        self.pending_pcm = np.zeros(0, dtype=np.float32)  # 30msに満たない端数
        self.full: list[np.ndarray] = []  # この録音で届いた音声すべて

    def send(self, **message) -> None:
        self.out.write(json.dumps(message, ensure_ascii=False) + "\n")
        self.out.flush()

    def ready(self) -> None:
        commands = [
            {"trigger": t, "instruction": i} | ({"model": self.routes[t].name} if t in self.routes else {})
            for t, i in self.commands.items()
            if self.polisher is not None or t in self.routes
        ]
        self.send(
            type="ready", words=len(self.engine.vocabulary.words) if self.engine.vocabulary else 0, commands=commands
        )

    def _spotted(self, text: str) -> dict:
        """いまの文章が合言葉で終わっていれば、update に付ける {"command", "body"}。"""
        if self.polisher is None or not text:
            return {}
        body, instruction = split_command(text, self.commands, self.keyword)
        trigger = next((t for t, i in self.commands.items() if i == instruction), None)
        if trigger is not None:
            return {"command": trigger, "body": body}
        # 自由な指示: 合言葉を言った瞬間から（指示をまだ話していなくても）知らせる
        parts = split_keyword(text, self.keyword)
        if parts is None:
            return {}
        return {"command": parts[1], "body": parts[0], "free": True}

    def _on_pending(self, text: str, seconds: float) -> None:
        if self.trial:
            return
        if not text:
            self.previous = ""
            return
        stable = common_prefix(self.previous, text)
        self.previous = text
        settled = "".join(self.settled)
        self.send(
            type="update",
            settled=settled,
            pending=text,
            stable=stable,
            model_ms=round(seconds * 1000),
            **self._spotted(settled + text),
        )

    def _hint_words(self) -> tuple[str, ...]:
        """整えのモデルに「この表記を使う」と渡す言葉: 単語帳の言葉と、利用者の直しから覚えた漢字の言葉。"""
        words = list(self.engine.vocabulary.words) if self.engine.vocabulary else []
        return tuple(words + [t for t in self.screen.hints() if t not in words])

    def _on_settled(self, s: Settled) -> None:
        raw = text = s.reading.text
        if self.trial:
            self.heard.append(s.reading.plain)
            self.settled.append(text)
            return
        if self.language == "en":
            # 英語: 句読点と大文字は音声認識が付けるので、整えない。フレーズは空白でつなぐ
            raw = text = (" " if self.settled and text else "") + text
        elif self.polisher is not None:
            try:
                words = self._hint_words()
                result = self.polisher.polish(raw, style=self.style, words=words, context="".join(self.settled))
                text = result.text
            except Exception as e:  # LLMが失敗しても、認識結果はそのまま使う
                self.send(type="error", message=f"polish failed: {type(e).__name__}: {e}")
            text = self.screen.fix(text)
        self.raw.append(raw)
        self.settled.append(text)
        self.previous = ""
        if self.store is not None:
            self.store.save(s.audio, s.reading, start_seconds=s.start_seconds, polished=text)
        self.send(
            type="update",
            settled="".join(self.settled),
            pending="",
            stable=0,
            model_ms=round(s.reading.seconds * 1000),
            **self._spotted("".join(self.settled)),
        )

    def _listener(self, language: str):
        """この録音を聞く音声認識。英語のモデルが使えなければ、知らせて日本語で聞く。"""
        self.language = "ja"
        if language != "en" or self.english_loader is None:
            return self.engine
        if self.english is None:
            try:
                self.english = self.english_loader()
            except Exception as e:
                self.send(type="error", message=f"英語のモデルを読み込めません: {e}")
                return self.engine
        self.language = "en"
        return self.english

    def _start(self, *, trial: bool = False, language: str = "ja") -> None:
        listener = self._listener("ja" if trial else language)
        self.settled, self.raw, self.previous = [], [], ""
        self.screen.clear()  # 画面の語は録音ごと。アプリが "screen" で渡し直す
        self.timing = {}
        self.trial, self.heard = trial, []
        self.store = None if trial or not self.saving else self.store_factory()
        self._prune()
        self.pending_pcm = np.zeros(0, dtype=np.float32)
        self.full = []
        # ホットキーで録音範囲を決めるので、短い一言や小声も捨てない側に倒す
        config = SegmenterConfig(silence_rms=self.noise.threshold(), min_audio_seconds=0.5, min_speech_seconds=0.15)
        self.session = LiveSession(
            listener,
            on_pending=self._on_pending,
            on_settled=self._on_settled,
            wall_clock=self.wall_clock,
            segmenter_config=config,
        )

    def _prune(self) -> None:
        """保存していて、残す日数が決まっているとき、古い録音と認識結果を消す（1日に1回）。"""
        today = time.strftime("%Y-%m-%d")
        if self.data_dir is None or not self.saving or self.keep_days <= 0 or self.pruned_on == today:
            return
        self.pruned_on = today
        prune(self.keep_days, self.data_dir)

    def _push(self, audio: np.ndarray) -> None:
        """届いた音声を30msずつに切りそろえて渡す。"""
        assert self.session is not None
        self.full.append(audio)
        data = np.concatenate([self.pending_pcm, audio]) if self.pending_pcm.size else audio
        whole = len(data) // FRAME * FRAME
        for i in range(0, whole, FRAME):
            frame = data[i : i + FRAME]
            self.noise.add(frame)
            self.session.push(frame)
        self.pending_pcm = data[whole:]

    def _route(self, instruction: str, trigger: str | None):
        """この指示を実行する別のLLM。無ければ None（手元のLLM）。合言葉が分からなければ指示の文から探す。"""
        if trigger is not None:
            return self.routes.get(trigger)
        return next((self.routes[t] for t, i in self.commands.items() if i == instruction and t in self.routes), None)

    def _instruct(self, body: str, instruction: str, raw: str, trigger: str | None = None):
        """指示を実行する。行き先が決めてある指示は別のLLMへ、他は手元のLLMへ。"""
        remote = self._route(instruction, trigger)
        kind = "instruct" if remote is None else "remote"
        estimate = self.estimator.estimate(kind, len(body))
        began = time.perf_counter()
        if remote is not None:
            self.send(type="polishing", text=raw, command=instruction, model=remote.name, estimate=estimate)
            result = remote.ask(body, instruction, key=self.keys.get(remote.name))
        else:
            self.send(type="polishing", text=raw, command=instruction, estimate=estimate)
            result = self.polisher.instruct(body, instruction)
        self._timed(kind, len(body), time.perf_counter() - began, estimate)
        return result

    def _timed(self, kind: str, chars: int, seconds: float, estimate: float) -> None:
        """終わりの処理にかかった時間を、見積もりの元と記録の両方に残す。"""
        self.estimator.add(kind, chars, seconds)
        self.timing[kind] = {"chars": chars, "seconds": round(seconds, 2), "estimate": estimate}

    def _stop_trial(self, *, keep: bool) -> None:
        """試し聞きの終わり: 認識がどう書いたか（語彙なし）と、いまの語彙で直した結果を返す。"""
        if self.session is not None and keep:
            if self.pending_pcm.size:
                self.session.push(self.pending_pcm)
            self.session.finish(keep_short=True)
        self.session, self.trial = None, False
        marks = "".join(PUNCTUATION)
        plain, text = ("".join(c for c in "".join(parts) if c not in marks) for parts in (self.heard, self.settled))
        self.send(type="heard", plain=plain if keep else "", text=text if keep else "")

    def _stop(
        self, *, keep: bool, target: str | None = None, preset: str | None = None, trigger: str | None = None
    ) -> None:
        if self.trial:
            self._stop_trial(keep=keep)
            return
        full_audio = None
        if self.session is not None and keep:
            if self.pending_pcm.size:
                self.session.push(self.pending_pcm)
            threshold = self.session.segmenter.config.silence_rms
            self.session.finish(keep_short=True)
            if self.store is not None and self.full:
                full_audio = self.store.save_full(np.concatenate(self.full), threshold=threshold)
        self.session = None
        raw = "".join(self.raw)
        text = "".join(self.settled)  # フレーズごとに整え済み
        if keep and self.polisher is not None and len(self.raw) >= 2 and self.language != "en":
            # 2フレーズ以上なら、全文をまとめて整え直す。フレーズごとでは見えなかった前後の文脈で、誤変換の直しが増える
            # （貯めた録音での実験: 取り入れられた直しが 4 → 12。待ちは平均1秒弱、長い録音で3秒ほど）
            try:
                words = self._hint_words()
                # 待ちが長くなりそうなら、アプリが「処理中」の演出を出せるように、見積もりを先に知らせる
                estimate = self.estimator.estimate("whole", len(raw))
                self.send(type="polishing", text=raw, command=None, estimate=estimate)
                began = time.perf_counter()
                whole = self.polisher.polish(raw, style=self.style, words=words)
                self._timed("whole", len(raw), time.perf_counter() - began, estimate)
                if whole.accepted:
                    text = self.screen.fix(whole.text)
            except Exception as e:  # 失敗したら、フレーズごとに整えた文章のまま
                self.send(type="error", message=f"polish failed: {type(e).__name__}: {e}")
        mode, instruction = ("polish" if self.polisher is not None and self.language != "en" else "raw"), None
        on_target = False
        if preset is not None:
            # 数字キーで選んだ指示: 話した文章に実行する。何も話していなければ target に実行する
            instruction, on_target = preset, not raw
            body, text = (target or "") if on_target else text, ("" if on_target else text)
            if body and (self.polisher is not None or self._route(instruction, trigger) is not None):
                try:
                    result = self._instruct(body, instruction, raw, trigger)
                    if result.accepted:
                        text, mode = result.text, "command"
                except Exception as e:  # 失敗したら、話した文章をそのまま（target のときは何も）入れる
                    self.send(type="error", message=f"command failed: {type(e).__name__}: {e}")
        elif target is not None:
            # 指示のキー: 話した言葉そのものが指示。入力欄に入れるのは target を書き換えた結果だけ
            instruction, text, mode = raw.strip("".join(PUNCTUATION)), "", "instruct"
            if instruction and target and self.polisher is not None:
                try:
                    result = self._instruct(target, instruction, raw)
                    text = result.text if result.accepted else ""
                except Exception as e:
                    self.send(type="error", message=f"command failed: {type(e).__name__}: {e}")
            elif self.polisher is None:
                self.send(type="error", message="指示の実行にはLLMが必要です")
        elif raw and self.polisher is not None:
            body, instruction = split_command(text, self.commands, self.keyword)
            if instruction is not None:
                try:
                    result = self._instruct(body, instruction, raw)
                    if result.accepted:
                        text, mode = result.text, "command"
                except Exception as e:  # LLMが失敗しても、整えた文章はそのまま渡す
                    self.send(type="error", message=f"command failed: {type(e).__name__}: {e}")
        if (raw or on_target) and self.store is not None:
            save_session(
                self.store,
                raw=raw,
                text=text,
                mode=mode,
                instruction=instruction,
                style=self.style,
                audio=full_audio,
                target=target,
                timing=self.timing or None,
                llm=getattr(self.polisher, "name", None),
                language=self.language,
                screen_words=len(self.screen.usable()),
            )
        if keep and text and self.language != "en":
            self.typed.append(text)  # メモリの中だけ。次の録音の開始時に、画面と見比べて利用者の直しを拾う（screen.py）
        self.send(type="stopped", text=text, raw=raw, phrases=len(self.settled), mode=mode, on_target=on_target)

    def handle(self, line: str) -> bool:
        """1行を処理する。終了すべきならFalse。"""
        line = line.strip()
        if not line:
            return True
        try:
            message = json.loads(line)
            kind = message.get("type") if isinstance(message, dict) else None
            if kind == "audio":
                if self.session is None:
                    return True  # 録音の外で届いた音は捨てる
                raw = base64.b64decode(message.get("pcm", ""), validate=True)
                pcm = np.frombuffer(raw[: len(raw) // 2 * 2], dtype="<i2")
                self._push(pcm.astype(np.float32) / 32768.0)
            elif kind == "start":
                self._start(trial=message.get("trial") is True, language=str(message.get("language") or "ja"))
            elif kind == "screen":
                text = message.get("text")
                if self.session is not None and not self.trial and isinstance(text, str):
                    self.screen.notice(self.typed, text)  # 前に入力した文章と見比べて、利用者の直しを拾う
                    self.screen.see(text)  # 語だけを抜く。文字そのものはここで手放す
            elif kind == "stop":
                target, preset = message.get("target"), message.get("instruction")
                trigger = message.get("command")
                self._stop(
                    keep=True,
                    target=target if isinstance(target, str) else None,
                    preset=preset if isinstance(preset, str) and preset else None,
                    trigger=trigger if isinstance(trigger, str) and trigger else None,
                )
            elif kind == "cancel":
                self._stop(keep=False)
            elif kind == "reload":
                self.engine.set_vocabulary(load_vocabulary(self.vocab_path, self.extra_words, alpha=self.alpha))
                if self.config_loader is not None:
                    self.commands, self.keyword, self.routes = self.config_loader()
                self.screen.load()
                self.ready()
            elif kind == "llm":
                if self.llm_loader is not None:
                    self.polisher = None  # 先に手放して、2つ分のメモリを同時に使わないようにする
                    import gc

                    gc.collect()
                    self.polisher = self.llm_loader(str(message.get("tier") or "auto"))
                self.ready()
            elif kind == "saving":
                days = message.get("days")
                self.saving = message.get("on") is True
                self.keep_days = days if isinstance(days, int) and not isinstance(days, bool) and days > 0 else 0
                self.pruned_on = ""
                self._prune()
            elif kind == "recordings_delete":
                if self.data_dir is not None and self.session is None:
                    wipe(self.data_dir)
            elif kind == "screen_forget":
                self.screen.forget()
                self.typed.clear()
            elif kind == "keys":
                keys = message.get("keys")
                self.keys = {str(k): str(v) for k, v in keys.items() if v} if isinstance(keys, dict) else {}
            elif kind == "quit":
                return False
            else:
                self.send(type="error", message=f"unknown message type: {kind!r}")
        except (json.JSONDecodeError, binascii.Error, ValueError) as e:
            self.send(type="error", message=f"bad message: {e}")
        except Exception as e:  # 認識の失敗など: 黙らずに知らせて、次の録音は受けられるようにする
            self.session = None
            self.send(type="error", message=f"{type(e).__name__}: {e}")
        return True

    def idle(self) -> bool:
        """届いている仕事が無い時に呼ばれる。画面の語の読みを1語だけ聞く。何かしたら True。

        入力の処理が最優先なので、1回に1語（0.25秒ほど）だけ。録音中は、続けて聞かずに0.5秒あける。
        """
        if self.polisher is None or not self.screen.waiting:
            return False
        if self.session is not None and time.monotonic() - self.learned_at < 0.5:
            return False
        try:
            return self.screen.learn_one(self.polisher)
        except Exception as e:  # 読みが聞けなくても、入力は続ける
            self.screen.pending.clear()
            self.screen.fixes.clear()
            self.send(type="error", message=f"screen words failed: {type(e).__name__}: {e}")
            return False
        finally:
            self.learned_at = time.monotonic()

    def run(self, lines: Iterable[str]) -> None:
        """1行ずつ処理する。行は別のスレッドで受け取り、届いている行が無い時だけ idle() の仕事をする。"""
        self.ready()
        inbox: queue.Queue[str | None] = queue.Queue()

        def read() -> None:
            for line in lines:
                inbox.put(line)
            inbox.put(None)  # 入力が閉じた

        threading.Thread(target=read, daemon=True).start()
        while True:
            # 聞く読みが残っている間だけ、短く待って idle の仕事をする。無ければ、次の行が来るまで何もせず眠る（電池を使わない）
            waiting = self.polisher is not None and self.screen.waiting
            try:
                line = inbox.get(timeout=0.1 if waiting else None)
            except queue.Empty:
                self.idle()
                continue
            if line is None or not self.handle(line):
                break
