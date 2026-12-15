"""認識エンジン: モデルの読み込みと、語彙つきの1回読み。"""

from __future__ import annotations

import os
import time
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from haas_ja_local import load_model
from haas_ja_local.features import log_mel
from haas_ja_local.longform import split_at_quiet_points

from haas2me._vendor.vocabulary import Vocabulary
from haas2me.boost import BoostTree, build_tree, decode_dual, guarded, has_speech

ROOT = Path(__file__).resolve().parents[2]  # ソースの置き場（開発用。配るアプリの中では意味を持たない）
# 利用者のデータの置き場（単語帳、指示、記録、取得したモデル）。配るアプリは
# ~/Library/Application Support/Kotodama/ を KOTODAMA_HOME で渡す。無ければ開発フォルダ（uv run のとき）
HOME = Path(os.environ["KOTODAMA_HOME"]) if os.environ.get("KOTODAMA_HOME") else ROOT
# アプリに同梱したモデルの置き場（読むだけ）。日本語の認識モデルだけを入れる
BUNDLED_MODELS = Path(os.environ["KOTODAMA_BUNDLED_MODELS"]) if os.environ.get("KOTODAMA_BUNDLED_MODELS") else None


def model_path(name: str) -> Path:
    """モデルのフォルダ。利用者の置き場に無く、同梱してあれば同梱の方。"""
    path = HOME / "models" / name
    if not path.exists() and BUNDLED_MODELS is not None and (BUNDLED_MODELS / name).exists():
        return BUNDLED_MODELS / name
    return path


DEFAULT_MODEL = model_path("Haas-ja-v1.0-mlx")
DEFAULT_VOCAB = HOME / "vocab.txt"
SAMPLE_RATE = 16000


@dataclass(frozen=True)
class Reading:
    text: str  # 最終結果（ガード済み・表記置き換え済み）
    plain: str  # ブーストなしの認識結果そのまま
    boosted: str  # ブーストありの認識結果そのまま（語彙なしならplainと同じ）
    seconds: float  # 認識にかかった時間


def load_vocabulary(path: Path | None = None, extra: list[str] | None = None, *, alpha: float = 2.0) -> Vocabulary:
    """語彙ファイル（1行に「表記=読み,読み」。#以降はコメント）と追加の登録を読む。"""
    entries: list[str] = []
    if path is not None and path.is_file():
        for line in path.read_text(encoding="utf-8").splitlines():
            line = line.split("#", 1)[0].strip()
            if line:
                entries.append(line)
    entries += extra or []
    return Vocabulary.parse(entries, alpha=alpha)


class Engine:
    def __init__(self, model_dir: Path = DEFAULT_MODEL, vocabulary: Vocabulary | None = None) -> None:
        self.backend, self.tokenizer = load_model(model_dir)
        self.vocabulary: Vocabulary | None = None
        self.tree: BoostTree | None = None
        self.set_vocabulary(vocabulary)

    def set_vocabulary(self, vocabulary: Vocabulary | None) -> None:
        self.vocabulary = vocabulary if vocabulary else None
        self.tree = build_tree(vocabulary, self.tokenizer) if vocabulary else None

    def warm_up(self) -> None:
        """最初の1回は遅いので、無音を1秒読んでおく。"""
        self._read_chunk(np.zeros(SAMPLE_RATE, dtype=np.float32), boost=False)

    def _text(self, tokens) -> str:
        return self.tokenizer.decode([t.id for t in tokens]).strip()

    def _read_chunk(self, audio: np.ndarray, *, boost: bool) -> tuple[str, str, str]:
        cfg = self.backend.config
        if len(audio) < cfg.hop_length:
            return "", "", ""
        mel, n_frames = log_mel(audio, self.backend.window_np, self.backend.fb_np, cfg)
        if n_frames == 0:
            return "", "", ""
        encoded = self.backend.encode(mel, n_frames)
        vocabulary = self.vocabulary
        use = boost and vocabulary is not None and has_speech(audio)
        result = decode_dual(self.backend, encoded, self.tree if use else None, vocabulary.alpha if use else 0.0)
        plain = self._text(result.plain)
        if not use:
            text = vocabulary.format(plain) if vocabulary is not None and boost else plain
            return text, plain, plain
        boosted = self._text(result.boosted)
        text = plain if boosted == plain else guarded(plain, boosted, vocabulary)
        return vocabulary.format(text), plain, boosted

    def read(self, audio: np.ndarray, *, boost: bool = True, chunk_seconds: float = 30.0) -> Reading:
        """16kHzモノラルfloat32を読む。chunk_secondsを超える音声は静かな所で分けて読む。"""
        began = time.perf_counter()
        audio = np.ascontiguousarray(audio, dtype=np.float32)
        if len(audio) <= chunk_seconds * SAMPLE_RATE:
            spans = [(0, len(audio))]
        else:
            spans = split_at_quiet_points(audio, sample_rate=SAMPLE_RATE, chunk_seconds=chunk_seconds)
        parts = [self._read_chunk(audio[a:b], boost=boost) for a, b in spans]
        text, plain, boosted = ("".join(p[i] for p in parts) for i in range(3))
        return Reading(text, plain, boosted, time.perf_counter() - began)
