"""Python のエンジンの日本語の認識（語彙の後押しつき）と、トークナイザ・長い音声の分け方の答えを作る。
Swift の `kotodama-engine parity-asr <置き場> <モデル>` が同じ答えになるかを比べる。

  .venv/bin/python -I engine/parity/asr_cases.py <置き場> [本数]

記録（data/）の録音を使うので、置き場はリポジトリの外にする。
"""
import json, random, sys, time
from pathlib import Path

import numpy as np

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / "src"))
from haas2me.boost import word_forms  # noqa: E402
from haas2me.engine import DEFAULT_MODEL, Engine, load_vocabulary  # noqa: E402
from haas_ja_local import load_audio  # noqa: E402
from haas_ja_local.longform import split_at_quiet_points  # noqa: E402

out = Path(sys.argv[1]); out.mkdir(parents=True, exist_ok=True)
count = int(sys.argv[2]) if len(sys.argv) > 2 else 150
rows = [json.loads(l) for l in (root / "data/sessions.jsonl").read_text(encoding="utf-8").splitlines() if l.strip()]
# 語彙: 利用者の単語帳と、録音によく出る言葉（後押しが効く所を作る）
extra = ["Claude=クロード", "Swift=スイフト", "Kotodama=コトダマ,ことだま", "GitHub=ギットハブ", "LLM", "Gemma=ジェマ", "OpenAI=オープンエーアイ", "音声入力", "整え", "誤変換"]
vocab = load_vocabulary(root / "vocab.txt", extra)
engine = Engine(DEFAULT_MODEL, vocab)
engine.warm_up()
tok = engine.tokenizer
texts = list(dict.fromkeys(t for r in rows for t in (r.get("raw"), r.get("text")) if isinstance(t, str) and t))
words = list(vocab.spellings) + ["ハース", "▁", " ", "  二つの空白", "ﾊﾝｶｸｶﾅ", "①②", "㍻", "ｱｲｳ", "Ａｂｃ", "　全角空白", "😀", "é", "x\ty", "<unk>", "<0x41>"]
entries = [l.split("#", 1)[0].strip() for l in (root / "vocab.txt").read_text(encoding="utf-8").splitlines()] if (root / "vocab.txt").exists() else []
cases = {"vocab": [e for e in entries if e] + extra, "encode": [[t, list(map(int, tok._sp.encode(t)))] for t in words + texts[:1500]],
         "forms": [[w, word_forms(tok, w)] for w in vocab.spellings], "readings": [], "split": []}
files = sorted((root / "data/audio").rglob("*.flac"))
random.Random(3).shuffle(files)
phrases = [f for f in files if not f.name.endswith("_full.flac")]
fulls = [f for f in files if f.name.endswith("_full.flac")]
n = 0
for f in phrases:
    audio = load_audio(f)
    if not 0.3 <= len(audio) / 16000 <= 29:
        continue
    name = f"p{n}.f32"; audio.astype(np.float32).tofile(out / name)
    t = time.perf_counter(); r = engine.read(audio); s = time.perf_counter() - t
    cases["readings"].append({"file": name, "text": r.text, "plain": r.plain, "boosted": r.boosted, "seconds": s})
    n += 1
    if n >= count:
        break
m = 0
for f in fulls:
    audio = load_audio(f)
    if len(audio) / 16000 <= 31:
        continue
    name = f"f{m}.f32"; audio.astype(np.float32).tofile(out / name)
    t = time.perf_counter(); r = engine.read(audio); s = time.perf_counter() - t
    cases["readings"].append({"file": name, "text": r.text, "plain": r.plain, "boosted": r.boosted, "seconds": s})
    cases["split"].append([name, [list(x) for x in split_at_quiet_points(audio, sample_rate=16000, chunk_seconds=30.0)]])
    m += 1
    if m >= 8:
        break
(out / "asr.json").write_text(json.dumps(cases, ensure_ascii=False), encoding="utf-8")
print("認識", len(cases["readings"]), "（長いもの", m, "）、トークン", len(cases["encode"]),
      "、後押しで変わった", sum(r["plain"] != r["boosted"] for r in cases["readings"]))
