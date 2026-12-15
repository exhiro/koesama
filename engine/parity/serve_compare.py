"""serve_cases.py の Python の返事・保存したものと、Swift の `serve --replay` のものを比べる。

  .venv/bin/python -I engine/parity/serve_compare.py <置き場>   （置き場に python.jsonl・swift.jsonl・home-py/・home-sw/）

かかった時間（model_ms・estimate・timing）、時刻、記録の名前（時刻から作る）、版は比べない。
"""
import json, sys
from pathlib import Path

import numpy as np
import soundfile as sf

out = Path(sys.argv[1])
TIMES = {"model_ms", "estimate"}

def norm(m: dict) -> dict:
    m = {k: v for k, v in m.items() if k not in TIMES}
    if m.get("type") == "error" and m.get("message", "").startswith("bad message"):
        m["message"] = "bad message"
    return m

py = [json.loads(l) for l in (out / "python.jsonl").read_text(encoding="utf-8").splitlines()]
sw = [json.loads(l) for l in (out / "swift.jsonl").read_text(encoding="utf-8").splitlines()]
same = sum(norm(a) == norm(b) for a, b in zip(py, sw))
print(f"返事: {same}/{max(len(py), len(sw))}")
shown = 0
for i, (a, b) in enumerate(zip(py, sw)):
    if norm(a) != norm(b) and shown < 8:
        shown += 1
        print(f"  [{i}] py: {json.dumps(norm(a), ensure_ascii=False)[:300]}\n       sw: {json.dumps(norm(b), ensure_ascii=False)[:300]}")
kinds = {}
for m in py:
    kinds[m["type"]] = kinds.get(m["type"], 0) + 1
print("  種類:", kinds, " stopped の mode:", sorted({m.get("mode") for m in py if m["type"] == "stopped"}))

DROP = {"id", "time", "session", "audio", "timing", "version"}
def records(home: Path, name: str):
    path = home / "data" / name
    rows = [json.loads(l) for l in path.read_text(encoding="utf-8").splitlines()] if path.exists() else []
    clean = []
    for r in rows:
        r = {k: v for k, v in r.items() if k not in DROP}
        if isinstance(r.get("full_audio"), dict):
            r["full_audio"] = {k: v for k, v in r["full_audio"].items() if k != "path"}
        clean.append(r)
    return clean, rows

ok = same == len(py) == len(sw)
for name in ("log.jsonl", "sessions.jsonl"):
    a, ra = records(out / "home-py", name)
    b, rb = records(out / "home-sw", name)
    s = sum(x == y for x, y in zip(a, b))
    print(f"{name}: {s}/{max(len(a), len(b))}")
    for x, y in [(x, y) for x, y in zip(a, b) if x != y][:3]:
        print("  py:", json.dumps(x, ensure_ascii=False)[:300], "\n  sw:", json.dumps(y, ensure_ascii=False)[:300])
    ok = ok and s == len(a) == len(b)
    if name == "log.jsonl":
        # Python 版は、同じ秒に始まった録音を同じ名前で上書きする（Swift 版は番号を付ける）。上書きされたものは比べない
        from collections import Counter
        names = Counter(x["audio"] for x in ra)
        pairs = [(x, y) for x, y in zip(ra, rb) if names[x["audio"]] == 1]
        audio_same = 0
        for x, y in pairs:
            pa = sf.read(out / "home-py" / "data" / x["audio"], dtype="int16")[0]
            pb = sf.read(out / "home-sw" / "data" / y["audio"], dtype="int16")[0]
            audio_same += int(len(pa) == len(pb) and np.array_equal(pa, pb))
        print(f"  フレーズの録音（FLAC を読んだ中身）: {audio_same}/{len(pairs)}（Python で上書きされた {len(ra) - len(pairs)} 件は除く）")
        ok = ok and audio_same == len(pairs)
for home in ("home-py", "home-sw"):
    f = out / home / "screen_words.txt"
    print(f"{home}/screen_words.txt:", f.read_text(encoding="utf-8").strip().replace("\n", " | ")[:200] if f.exists() else "（無し）")
sys.exit(0 if ok else 1)
