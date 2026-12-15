import os
from pathlib import Path

import numpy as np
import pytest

from haas2me import live
from haas2me.engine import DEFAULT_MODEL, Engine, load_vocabulary

SAMPLE = Path(__file__).parents[1] / "third_party/haas-ja-local/tests/data/ja_short.flac"
needs_model = pytest.mark.skipif(
    not (DEFAULT_MODEL / "model.safetensors").is_file() or not SAMPLE.is_file(), reason="model not converted"
)


def test_load_vocabulary(tmp_path):
    f = tmp_path / "vocab.txt"
    f.write_text("# comment\nHaas=ハース,ハウス  # note\n\nAIモデル\n", encoding="utf-8")
    v = load_vocabulary(f, ["Mac=マック"])
    assert v.words == {"Haas": ("ハース", "ハウス"), "AIモデル": (), "Mac": ("マック",)}


@needs_model
def test_simulated_live_settles_each_phrase():
    from haas_ja_local import load_audio

    engine = Engine(vocabulary=load_vocabulary(None, ["天気=てんき"]))
    one = load_audio(SAMPLE)
    gap = np.zeros(16000, dtype=np.float32)
    audio = np.concatenate([gap, one, gap, one, gap])
    pending, settled = [], []
    live.run(
        engine,
        live.file_frames(audio, realtime=False),
        on_pending=lambda text, seconds: pending.append(text),
        on_settled=settled.append,
        wall_clock=False,
    )
    assert [s.reading.text for s in settled] == ["今日は良い天気ですね。"] * 2
    assert any(pending)
    assert 0.5 < settled[0].start_seconds < 1.1


def test_preroll_is_added_before_speech():
    from haas2me.segment import PrerollSegmenter

    seg = PrerollSegmenter(preroll_seconds=0.3)
    quiet = np.full(480, 0.001, dtype=np.float32)
    loud = np.full(480, 0.1, dtype=np.float32)
    for _ in range(40):  # 1.2秒の無音
        seg.push(quiet)
    for _ in range(40):
        seg.push(loud)
    assert seg.audio.size == 4800 + 40 * 480
    assert seg.start_seconds == pytest.approx(1.2 - 0.3)
    for _ in range(30):
        seg.push(quiet)
    assert seg.ended_by_pause()
    phrase = seg.take_phrase()
    assert phrase.start_seconds == pytest.approx(0.9)
    # 区切りの直後に始まる発話には、前のフレーズの音を付け足さない
    seg.push(loud)
    assert seg.audio.size == 480
