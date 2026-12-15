"""待ち時間の見積もり: 録音の終わりの処理（全文の整え直し、指示の実行）に何秒かかったかを貯め、次は何秒かかりそうかを出す。

アプリはこの見積もりを見て、待ちが長くなりそうなときだけ「処理中」の演出を出す。
実績は data/sessions.jsonl の各行の "timing" に残るので、起動のたびにそこから読み直す（この Mac と今のLLMでの速さになる）。
"""

from __future__ import annotations

import json
from collections import deque
from pathlib import Path

# 実績がまだ少ないときに使う速さ（秒/字）。Gemma 4 12B（4bit）を M シリーズの Mac で動かしたときの実測から
DEFAULT_RATE = {"whole": 0.013, "instruct": 0.03, "remote": 0.03}
MIN_SAMPLES = 3


class Estimator:
    def __init__(self, path: Path | None = None, *, keep: int = 50) -> None:
        self.samples: dict[str, deque[tuple[int, float]]] = {}
        self.keep = keep
        if path is not None and path.exists():
            self._load(path)

    def _load(self, path: Path) -> None:
        try:
            lines = path.read_text(encoding="utf-8").splitlines()[-400:]
        except OSError:
            return
        for line in lines:
            try:
                timing = json.loads(line).get("timing") or {}
            except (ValueError, AttributeError):
                continue
            for kind, t in timing.items():
                if isinstance(t, dict) and t.get("chars") and t.get("seconds") is not None:
                    self.add(kind, int(t["chars"]), float(t["seconds"]))

    def add(self, kind: str, chars: int, seconds: float) -> None:
        if chars > 0 and seconds >= 0:
            self.samples.setdefault(kind, deque(maxlen=self.keep)).append((chars, seconds))

    def estimate(self, kind: str, chars: int) -> float:
        """chars 字の文章を kind の処理に掛けたとき、かかりそうな秒数。直近の実績の「合計秒 ÷ 合計字数」から出す。"""
        samples = self.samples.get(kind, ())
        if len(samples) >= MIN_SAMPLES:
            rate = sum(s for _, s in samples) / sum(c for c, _ in samples)
        else:
            rate = DEFAULT_RATE.get(kind, 0.02)
        return round(rate * max(chars, 0), 2)
