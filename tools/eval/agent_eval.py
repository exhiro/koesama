"""エージェントの7つの仕事を、本物のエンジンで動かして採点する（2.0.0b6）。

    python3 tools/eval/agent_eval.py <agent_corpus.py の出力> <作業のフォルダ> [仕事 ...]

仕事ごとに書類の写しを作り、`haas2me-app --agentrun 仕事 フォルダ 結果.json --execute --undo` で
案づくり → 実行 → 元に戻す まで通す。元に戻した後のフォルダが最初と同じか（名前と中身の SHA-256）も確かめる。
エンジンの起動は環境変数 KOESAMA_ENGINE と KOESAMA_ENGINE_ARGS（README の「エージェントを試す」）。
"""

import hashlib
import json
import shutil
import subprocess
import sys
import time
import unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "app/.build/release/haas2me-app"

RENAME = {  # 新しい名前に入っていてほしい言葉（どれか1つ）
    "receipt_bakery.png": ["こむぎ堂", "ベーカリー"], "receipt_bakery のコピー.png": ["こむぎ堂", "ベーカリー"],
    "receipt_drug.png": ["みどり薬局", "薬局"], "invoice_electric.pdf": ["電気", "電力"], "health_2025.pdf": ["健康診断", "健診"],
    "health_2026.png": ["健康診断", "健診"], "card_statement_nov.pdf": ["明細", "カード"], "payslip_nov.png": ["給与"],
    "application_form.png": ["申込", "会員登録"], "contract_scan.pdf": ["賃貸", "契約"], "memo_meeting.txt": ["打ち合わせ", "会議"],
    "minutes.docx": ["議事録", "検討会"], "sales_table.png": ["売上"], "screenshot_error.png": ["エラー", "容量", "保存"],
}
SUMMARY = {  # まとめに入っていてほしい事実（全部）
    "minutes.docx": ["2027年3月", "19,800"], "memo_meeting.txt": ["1月10日", "5名"], "contract_scan.pdf": ["118,000"],
    "invoice_electric.pdf": ["8,432"], "receipt_bakery.png": ["2,010"],
}
DUPLICATES = {"receipt_bakery のコピー.png", "old/IMG_0412.png", "old/invoice_electric.pdf"}


def tree(folder: Path) -> dict:
    out = {}
    for p in sorted(folder.rglob("*")):
        rel = str(p.relative_to(folder))
        if rel.startswith(".") or "/." in rel:
            continue
        out[rel] = hashlib.sha256(p.read_bytes()).hexdigest()[:16] if p.is_file() else "dir"
    return out


def norm(s: str) -> str:
    return s.replace(" ", "").replace("　", "").replace(",", "").replace("，", "")


def score(task: str, result: dict, truth: dict) -> list:
    """(良い, 説明) の一覧"""
    checks = []
    items = result.get("items", [])
    if task == "organize":
        moves = result.get("moves", [])
        checks.append((len(moves) >= 10, f"移す案 {len(moves)}件（フォルダ {len({m['folder'] for m in moves})}か所: {sorted({m['folder'] for m in moves})}）"))
    elif task == "duplicates":
        names = {unicodedata.normalize("NFC", m["name"]) for m in result.get("moves", [])}
        checks.append((names == DUPLICATES, f"重複 {sorted(names)}"))
    elif task == "rename":
        for item in items:
            key = unicodedata.normalize("NFC", item["name"])
            for suffix in ("_low.jpg", "_tilt.jpg"):  # 画質を落とした写し（agent_eval の2周目）
                if key.endswith(suffix):
                    key = key[: -len(suffix)] + ".png"
            want = RENAME.get(key)
            if want:
                checks.append((any(w in item["text"] for w in want), f"{item['name']} → {item['text']}"))
    elif task == "extract":
        for name, want in truth["extract"].items():
            got = next((i for i in items if i["name"] == name), None)
            ok = got is not None and all(norm(got.get("date" if k == "date" else "total", "")) == norm(v) for k, v in want.items())
            checks.append((ok, f"{name}: {got and {k: got[k] for k in ('kind', 'date', 'party', 'total')}}"))
        for item in items:
            if item["name"] in ("screenshot_error.png", "sales_table.png"):
                checks.append((not item["include"], f"{item['name']} は表に入れない（include={item['include']}, kind={item['kind']}）"))
    elif task == "records":
        for name, want in truth["records"].items():
            rows = [i for i in items if i["name"] == name and i["kind"] != "なし"]
            for key, value in want.items():
                hit = [r for r in rows if key in r["party"] and norm(r["total"]) == norm(value)]
                checks.append((bool(hit), f"{name}: {key}={value}（{len(rows)}行。近い行: {[(r['party'], r['total']) for r in rows if key in r['party']][:2]}）"))
            if name.startswith("health"):
                dated = [r for r in rows if r["date"]]
                checks.append((len(dated) == len(rows) and rows, f"{name}: 全部の行に日付（{len(dated)}/{len(rows)}）"))
    elif task == "summary":
        for name, facts in SUMMARY.items():
            got = next((i["text"] for i in items if i["name"] == name), "")
            checks.append((all(norm(f) in norm(got) for f in facts), f"{name}: {facts} ← {got[:80]!r}"))
    elif task == "redact":
        for name, want in truth["redact"].items():
            found = [i["text"] for i in items if i["name"] == name and i["kind"] != "なし"]
            for must in want["must"]:
                hit = any(norm(must) in norm(f) or (len(norm(f)) >= 3 and norm(f) in norm(must)) for f in found)
                checks.append((hit, f"{name}: 隠す「{must}」"))
            for keep in want["keep"]:
                leak = [f for f in found if norm(keep) in norm(f)]
                checks.append((not leak, f"{name}: 残す「{keep}」{leak if leak else ''}"))
    return checks


def main():
    corpus = Path(sys.argv[1])
    work = Path(sys.argv[2])
    tasks = sys.argv[3:] or ["organize", "duplicates", "rename", "extract", "records", "summary", "redact"]
    truth = json.loads((corpus / "truth.json").read_text())
    work.mkdir(parents=True, exist_ok=True)
    report = []
    for task in tasks:
        folder = work / task
        shutil.rmtree(folder, ignore_errors=True)
        shutil.copytree(corpus / "mix", folder)
        before = tree(folder)
        out = work / f"{task}.json"
        start = time.time()
        proc = subprocess.run([str(APP), "--agentrun", task, str(folder), str(out), "--execute", "--undo"], capture_output=True, text=True, timeout=3600)
        wall = time.time() - start
        result = json.loads(out.read_text()) if out.exists() else {}
        after = tree(folder)
        checks = score(task, result, truth)
        restored = before == after
        executed = result.get("executed", {})
        good = sum(1 for ok, _ in checks if ok)
        report.append({"task": task, "good": good, "total": len(checks), "restored": restored, "seconds": result.get("seconds"),
                       "load": result.get("load_seconds"), "wall": wall, "error": result.get("error"), "stdout": proc.stdout.strip()})
        print(f"\n## {task}: {good}/{len(checks)}  元に戻すと同じ={restored}  {result.get('seconds', 0):.1f}秒（読み込み {result.get('load_seconds', 0):.1f}秒）"
              f"  作った={len(executed.get('created', []))} 移した={len(executed.get('moved', []))} {result.get('error', '')}")
        if not restored:
            print("  違い:", sorted(set(before.items()) ^ set(after.items()))[:6])
        for ok, text in checks:
            print(("  OK  " if ok else "  NG  ") + text)
        slow = sorted(result.get("timings", []), key=lambda t: -t["seconds"])[:3]
        if slow:
            print("  時間のかかった件:", [(t["name"], round(t["seconds"], 1)) for t in slow])
    (work / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main()
