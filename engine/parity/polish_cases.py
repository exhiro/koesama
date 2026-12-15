"""Python のエンジンの整え（Gemma）の答えを作る。Swift の `kotodama-engine parity-polish` が同じ答えになるかを比べる。

  .venv/bin/python -I engine/parity/polish_cases.py <置き場> <LLMのフォルダ> [本数]

記録（data/）の文を使うので、置き場はリポジトリの外にする。
"""
import json, random, sys, time
from pathlib import Path

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / "src"))
from haas2me import polish  # noqa: E402
from haas2me.engine import load_vocabulary  # noqa: E402
from haas2me.screen import READING_PROMPT  # noqa: E402

out, llm = Path(sys.argv[1]), Path(sys.argv[2])
count = int(sys.argv[3]) if len(sys.argv) > 3 else 40
out.mkdir(parents=True, exist_ok=True)
rows = [json.loads(l) for l in (root / "data/sessions.jsonl").read_text(encoding="utf-8").splitlines() if l.strip()]
raws = list(dict.fromkeys(r["raw"] for r in rows if r.get("raw") and r.get("language", "ja") == "ja" and 8 <= len(r["raw"]) <= 160))
random.Random(5).shuffle(raws)
words = tuple(load_vocabulary(root / "vocab.txt").words)
p = polish.Polisher(llm)
p.warm_up()
cases = []
def timed(f):
    t = time.perf_counter(); r = f(); return r, time.perf_counter() - t
for i, text in enumerate(raws[:count]):
    kind = "clean" if i % 8 == 7 else "punct"
    context = raws[count + i] if i % 3 == 1 else ""
    w = words if i % 2 == 0 else ()
    r, s = timed(lambda: p.polish(text, style=kind, words=w, context=context))
    cases.append({"kind": "polish", "style": kind, "text": text, "words": list(w), "context": context,
                  "out": r.text, "raw": r.raw_output, "accepted": r.accepted, "seconds": s})
for i, (text, instruction) in enumerate(zip(raws[2 * count: 2 * count + 8], ["英語に翻訳する", "箇条書きにする", "敬語にする", "要約する"] * 2)):
    r, s = timed(lambda: p.instruct(text, instruction))
    cases.append({"kind": "instruct", "text": text, "instruction": instruction, "out": r.text, "raw": r.raw_output, "accepted": r.accepted, "seconds": s})
for term in ["Kubernetes", "GitHub", "Anthropic", "PostgreSQL", "Figma", "Notion", "TypeScript", "Vercel"]:
    r, s = timed(lambda: p._generate(READING_PROMPT, f"<語>{term}</語>", 32))
    cases.append({"kind": "reading", "text": term, "out": r, "seconds": s})
(out / "polish.json").write_text(json.dumps({"llm": llm.name, "cases": cases}, ensure_ascii=False), encoding="utf-8")
print(len(cases), "件、採用されなかった", sum(not c.get("accepted", True) for c in cases))
