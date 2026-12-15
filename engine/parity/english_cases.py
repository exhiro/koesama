"""Python のエンジンの英語の認識（Parakeet）の答えを作る。Swift の `kotodama-engine parity-english` が同じ答えになるかを比べる。

  .venv/bin/python -I engine/parity/english_cases.py <置き場> [日本語の録音の本数]

<置き場> の *.wav（16kHz・モノラル。例: macOS の say で作ったもの）と、記録（data/）の日本語の録音を英語のモデルで読む
（日本語はでたらめな英語になるが、計算が同じかは確かめられる）。記録を含むので、置き場はリポジトリの外にする。
"""
import json, random, sys, time
from pathlib import Path

import numpy as np
import soundfile as sf

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / "src"))
from haas2me.english import ENGLISH_MODEL, EnglishEngine  # noqa: E402
from haas_ja_local import load_audio  # noqa: E402

out = Path(sys.argv[1]); count = int(sys.argv[2]) if len(sys.argv) > 2 else 30
engine = EnglishEngine(ENGLISH_MODEL)
from parakeet_mlx.audio import hanning  # noqa: E402
cfg = engine.model.preprocessor_config
np.array(cfg._filterbanks).astype(np.float32).tofile(out / "filterbank.f32")
np.array(hanning(cfg.win_length).astype(engine._mx.float32)).tofile(out / "window.f32")
items = []
sources = [(f, sf.read(f, dtype="float32")[0]) for f in sorted(out.glob("*.wav"))]
files = sorted((root / "data/audio").rglob("*.flac"))
random.Random(7).shuffle(files)
sources += [(f, load_audio(f)) for f in files[:count]]
# 長いもの（40秒）と、ごく短いもの
if len(sources) >= 3:
    sources.append((Path("long"), np.concatenate([a for _, a in sources[:12]])[: 16000 * 40]))
    sources.append((Path("short"), sources[0][1][:300]))
for n, (f, audio) in enumerate(sources):
    name = f"e{n}.f32"
    audio = np.ascontiguousarray(audio, dtype=np.float32)
    audio.tofile(out / name)
    t = time.perf_counter(); r = engine.read(audio); s = time.perf_counter() - t
    items.append({"file": name, "text": r.text, "seconds": s})
(out / "english.json").write_text(json.dumps(items, ensure_ascii=False), encoding="utf-8")
print(len(items), "件", [i["text"] for i in items[:4]])
