"""英語の音声認識（NVIDIA Parakeet TDT 0.6B v2、CC-BY-4.0。動かす部品は parakeet-mlx、Apache-2.0）。

日本語の Engine と同じ使い方（read が Reading を返す）にしてあるので、録音の流れ（live.py）にそのまま渡せる。
- 句読点と大文字はモデルが付ける。なので英語では整え（LLM）を通さない
- モデルは手元のフォルダから読む。通信はしない（名前で指定すると部品が自動で取りに行くので、必ずフォルダで渡す）
- 単語帳（語彙の後押し）は、まだ無い
"""

from __future__ import annotations

import time
from pathlib import Path

import numpy as np

from haas2me.engine import SAMPLE_RATE, Reading, model_path

ENGLISH_MODEL = model_path("parakeet-tdt-0.6b-v2-mlx")


class EnglishEngine:
    vocabulary = None

    def __init__(self, model_dir: Path = ENGLISH_MODEL) -> None:
        if not (Path(model_dir) / "model.safetensors").is_file():
            raise FileNotFoundError(f"英語のモデルがありません: {model_dir}")
        import mlx.core as mx
        from parakeet_mlx import from_pretrained
        from parakeet_mlx.audio import get_logmel

        self._mx, self._logmel = mx, get_logmel
        self.model = from_pretrained(str(model_dir))
        self.warm_up()

    def set_vocabulary(self, vocabulary) -> None:
        pass

    def warm_up(self) -> None:
        self.read(np.zeros(SAMPLE_RATE, dtype=np.float32))

    def read(self, audio: np.ndarray, *, boost: bool = True, chunk_seconds: float = 30.0) -> Reading:
        """16kHzモノラルfloat32を読む。"""
        began = time.perf_counter()
        config = self.model.preprocessor_config
        text = ""
        if len(audio) >= max(config.hop_length, config.win_length):
            mel = self._logmel(self._mx.array(np.ascontiguousarray(audio, dtype=np.float32)), config)
            text = self.model.generate(mel)[0].text.strip()
        return Reading(text, text, text, time.perf_counter() - began)
