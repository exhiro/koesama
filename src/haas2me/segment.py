"""公式セグメンタに「発話直前の音を少し付け足す」機能を足したもの。

公式の PhraseSegmenter は、音量がしきい値を超えた最初のフレームからフレーズを始める。
語頭の弱い子音（「きょう」のkなど）はしきい値に届かず切り落とされ、語頭を読み違えやすい
（2026-11-26 確認: 「今日は」→「要は」）。そこで、捨てた無音の最後の preroll_seconds を
フレーズの頭に戻す。
"""

from __future__ import annotations

from collections import deque

import numpy as np

from haas2me._vendor.segmenter import SAMPLE_RATE, PhraseSegmenter, SegmenterConfig


class PrerollSegmenter(PhraseSegmenter):
    def __init__(
        self,
        config: SegmenterConfig | None = None,
        sample_rate: int = SAMPLE_RATE,
        *,
        preroll_seconds: float = 0.3,
    ) -> None:
        super().__init__(config, sample_rate)
        self._preroll_max = int(preroll_seconds * sample_rate)
        self._preroll: deque[np.ndarray] = deque()
        self._preroll_len = 0

    def push(self, frame: np.ndarray) -> None:
        waiting = self._speech == 0 and self._length == 0
        before = self._received
        super().push(frame)
        if not waiting:
            return
        if self._length == 0:
            # 無音として捨てられた: 直前の音として取っておく
            self._preroll.append(frame)
            self._preroll_len += frame.size
            while self._preroll and self._preroll_len - self._preroll[0].size >= self._preroll_max:
                self._preroll_len -= self._preroll.popleft().size
            return
        # フレーズが始まった: 取っておいた音を頭に付ける
        if self._preroll and self._preroll_max:
            head = np.concatenate(list(self._preroll))[-self._preroll_max :]
            self._frames = [head, *self._frames]
            self._length += head.size
            self._start = before - head.size
        self._preroll.clear()
        self._preroll_len = 0

    def has_some_speech(self, seconds: float = 0.09) -> bool:
        """開いているフレーズに、声らしい音が少しでも入っているか。"""
        return self._speech >= seconds * self.sample_rate

    def _reset(self, start: int) -> None:
        super()._reset(start)
        # 区切った直後の音はもう前のフレーズに入っているので、付け足しには使わない
        if hasattr(self, "_preroll"):
            self._preroll.clear()
            self._preroll_len = 0
