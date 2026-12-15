"""ライブ認識: 話している最中のフレーズを約0.25秒ごとに読み直し、区切れたら確定する。

方式は公式デモ（Haas-ASR demos/realtime.py）と同じ。確定したフレーズは変えない。
音声の入口は2つ: マイク（sounddevice）か、ファイルをマイクの代わりに流すシミュレーション。
"""

from __future__ import annotations

import queue
import time
from collections.abc import Callable, Iterator
from dataclasses import dataclass

import numpy as np

from haas2me._vendor.segmenter import SegmenterConfig
from haas2me.engine import SAMPLE_RATE, Engine, Reading
from haas2me.segment import PrerollSegmenter

READ_INTERVAL = 0.25  # 開いているフレーズを読み直す間隔（秒）
FRAME = 480  # 30ms


@dataclass(frozen=True)
class Settled:
    audio: np.ndarray
    start_seconds: float
    reading: Reading


def mic_frames(device: int | str | None = None) -> Iterator[np.ndarray | None]:
    """マイクから30msずつ。届いていない間はNoneを返す（呼ぶ側が待たずに回れるように）。"""
    import sounddevice as sd

    q: queue.Queue[np.ndarray] = queue.Queue()

    def callback(indata, frames, time_info, status) -> None:
        q.put(indata[:, 0].copy())

    with sd.InputStream(
        samplerate=SAMPLE_RATE, channels=1, dtype="float32", blocksize=FRAME, device=device, callback=callback
    ):
        while True:
            try:
                yield q.get(timeout=0.02)
            except queue.Empty:
                yield None


def file_frames(audio: np.ndarray, *, realtime: bool) -> Iterator[np.ndarray | None]:
    """音声を30msずつ流す。realtime=Trueなら実時間の速さで、Falseなら待たずに流す。"""
    began = time.perf_counter()
    for i in range(0, len(audio), FRAME):
        if realtime:
            while time.perf_counter() - began < i / SAMPLE_RATE:
                yield None
                time.sleep(0.005)
        yield audio[i : i + FRAME]


class LiveSession:
    """1回の録音。フレームを受け取り、読み直しと確定を行ってコールバックで知らせる。

    on_pending(text, seconds): 開いているフレーズの今の読み（空文字は「なし」）
    on_settled(Settled): 確定したフレーズ。以後変わらない
    wall_clock=Falseでは読み直しの間隔を音声の時間で測る（待たずに流すシミュレーション用、結果が再現する）。
    """

    def __init__(
        self,
        engine: Engine,
        *,
        on_pending: Callable[[str, float], None],
        on_settled: Callable[[Settled], None],
        wall_clock: bool = True,
        segmenter_config: SegmenterConfig | None = None,
    ) -> None:
        self.engine = engine
        self.on_pending = on_pending
        self.on_settled = on_settled
        self.wall_clock = wall_clock
        self.segmenter = PrerollSegmenter(segmenter_config)
        self._received = 0
        self._last_read = -1.0
        self._fresh = False

    def _settle(self) -> None:
        phrase = self.segmenter.take_phrase()
        reading = self.engine.read(phrase.audio)
        self.on_pending("", 0.0)
        if reading.text:
            self.on_settled(Settled(phrase.audio, phrase.start_seconds, reading))

    def push(self, frame: np.ndarray | None) -> None:
        """フレームを足し（Noneは「まだ届いていない」）、必要なら確定か読み直しをする。"""
        if frame is not None and frame.size:
            self.segmenter.push(np.ascontiguousarray(frame, dtype=np.float32))
            self._received += frame.size
            self._fresh = True
        if self.segmenter.too_long() or self.segmenter.ended_by_pause():
            self._settle()
            self._fresh = False
            return
        now = time.perf_counter() if self.wall_clock else self._received / SAMPLE_RATE
        if self._fresh and self.segmenter.readable() and now - self._last_read >= READ_INTERVAL:
            self._last_read = now
            self._fresh = False
            reading = self.engine.read(self.segmenter.audio)
            self.on_pending(reading.text, reading.seconds)

    def finish(self, *, keep_short: bool = False) -> None:
        """録音の終わり。残りを確定する。

        keep_short=True では、読むには短すぎる断片でも、声が少しでも入っていれば確定する
        （ホットキーで録音範囲を決める使い方では、最後の一言を捨てない）。
        """
        if self.segmenter.readable() or (keep_short and self.segmenter.has_some_speech()):
            self._settle()
        self.on_pending("", 0.0)


def run(
    engine: Engine,
    frames: Iterator[np.ndarray | None],
    *,
    on_pending: Callable[[str, float], None],
    on_settled: Callable[[Settled], None],
    wall_clock: bool = True,
    segmenter_config: SegmenterConfig | None = None,
) -> None:
    """framesが尽きるかKeyboardInterruptまで回す。最後に残りを確定する。"""
    session = LiveSession(
        engine, on_pending=on_pending, on_settled=on_settled, wall_clock=wall_clock, segmenter_config=segmenter_config
    )
    try:
        for frame in frames:
            session.push(frame)
    except KeyboardInterrupt:
        pass
    session.finish()
