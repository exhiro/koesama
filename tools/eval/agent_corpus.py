"""エージェントの7つの仕事を試すための書類を作る（2.0.0b6）。中身はすべて架空。
HTML を手元の Chrome（ヘッドレス、ネットにつながない）で PNG と PDF にする。答え（正解）は truth.json に。

    python3 tools/eval/agent_corpus.py <出力のフォルダ>
"""

import json
import shutil
import subprocess
import sys
from pathlib import Path

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
HERE = Path(__file__).parent

STYLE = "margin:0;background:#fff;font-family:'Hiragino Sans';padding:28px;font-size:16px;line-height:1.7;color:#111"
ROW = "display:flex;justify-content:space-between"


def page(body: str, width: int = 640) -> str:
    return f"<!doctype html><meta charset=utf-8><body style=\"{STYLE};width:{width}px\">{body}</body>"


def rows(items):
    return "".join(f"<div style='{ROW}'><span>{a}</span><span>{b}</span></div>" for a, b in items)


def table(head, body):
    th = "".join(f"<th style='border:1px solid #888;padding:4px 8px;background:#eee'>{h}</th>" for h in head)
    tr = "".join("<tr>" + "".join(f"<td style='border:1px solid #888;padding:4px 8px'>{c}</td>" for c in r) + "</tr>" for r in body)
    return f"<table style='border-collapse:collapse;width:100%'><tr>{th}</tr>{tr}</table>"


DOCS = {
    "receipt_drug": (page(
        "<div style='text-align:center;font-size:22px;font-weight:700'>みどり薬局 駅前店</div>"
        "<div style='text-align:center;font-size:13px'>TEL 045-111-2222</div>"
        "<div style='font-size:13px;margin:8px 0'>2026年11月28日(土) 18:05</div><hr>"
        + rows([("目薬 クール", "¥880"), ("ばんそうこう 50枚", "¥498"), ("ビタミンC 120粒", "¥1,280"), ("ハンドクリーム", "¥798")])
        + "<hr>" + rows([("合計", "¥3,456")]) + rows([("お預り", "¥5,000"), ("お釣り", "¥1,544")]), 420), "png"),
    "invoice_electric": (page(
        "<div style='font-size:24px;font-weight:700'>電気料金のご請求書</div>"
        "<div>あおば電力株式会社</div><br>"
        "<div>お客さま名：森川 春野 様</div><div>ご住所：〒150-0001 東京都渋谷区神宮前9-8-7 グリーンハイツ203</div>"
        "<div>お客さま番号：0012-3456-7890</div><br>"
        + table(["項目", "内容"], [["ご使用期間", "2026年10月29日〜2026年11月27日"], ["ご使用量", "312 kWh"], ["ご請求金額", "8,432円"],
                                   ["お支払期限", "2026年12月15日"], ["請求日", "2026年11月30日"]])), "pdf"),
    "health_2025": (page(
        "<div style='font-size:24px;font-weight:700'>健康診断 結果通知書</div>"
        "<div>受診日：2025年6月12日　　受診者：小野寺 青木　　生年月日：1985年4月3日</div>"
        "<div>保険証 記号番号：12345678-90</div><br>"
        + table(["検査項目", "結果", "単位", "判定"], [["身長", "172.4", "cm", ""], ["体重", "68.2", "kg", ""], ["BMI", "22.9", "", ""],
                                              ["血圧（上/下）", "128/82", "mmHg", ""], ["LDLコレステロール", "142", "mg/dL", "H"],
                                              ["HbA1c", "5.8", "%", "H"], ["γ-GTP", "45", "U/L", ""]])), "pdf"),
    "health_2026": (page(
        "<div style='font-size:24px;font-weight:700'>健康診断 結果通知書</div>"
        "<div>受診日：2026年6月10日　　受診者：小野寺 青木　　生年月日：1985年4月3日</div><br>"
        + table(["検査項目", "結果", "単位", "判定"], [["身長", "172.3", "cm", ""], ["体重", "66.9", "kg", ""], ["BMI", "22.5", "", ""],
                                              ["血圧（上/下）", "121/78", "mmHg", ""], ["LDLコレステロール", "128", "mg/dL", ""],
                                              ["HbA1c", "5.6", "%", ""], ["γ-GTP", "38", "U/L", ""]])), "png"),
    "card_statement_nov": (page(
        "<div style='font-size:22px;font-weight:700'>ご利用代金明細書（2026年11月分）</div>"
        "<div>桜井 森川 様　　カード番号：4980 12** **** 3456</div><br>"
        + table(["ご利用日", "ご利用先", "金額"], [["2026/11/02", "スーパーまるやま", "4,280"], ["2026/11/05", "東西鉄道 定期券", "12,340"],
                                            ["2026/11/12", "ブックス青空", "1,650"], ["2026/11/18", "レストラン海辺", "6,800"],
                                            ["2026/11/25", "スーパーまるやま", "3,120"]])
        + "<br><div style='font-weight:700'>ご請求合計：28,190円（お支払日 2026年12月10日）</div>"), "pdf"),
    "payslip_nov": (page(
        "<div style='font-size:22px;font-weight:700'>給与明細書　2026年11月分</div>"
        "<div>株式会社ひかり商事　社員番号：A-20417　氏名：春野 桜井</div><div>支給日：2026年11月25日</div><br>"
        + table(["支給", "金額", "控除", "金額"], [["基本給", "320,000", "健康保険", "16,000"], ["残業手当", "45,000", "厚生年金", "29,280"],
                                          ["通勤手当", "12,340", "所得税", "9,800"], ["", "", "住民税", "18,500"]])
        + "<br><div>総支給額：377,340円　控除合計：73,580円　<b>差引支給額：303,760円</b></div>"), "png"),
    "application_form": (page(
        "<div style='font-size:22px;font-weight:700'>会員登録申込書</div><br>"
        + table(["項目", "記入"], [["フリガナ", "アオキ ハルノ"], ["氏名", "青木 春野"], ["生年月日", "1992年8月21日"],
                                 ["住所", "〒530-0001 大阪府大阪市北区梅田3-2-1 リバーコート1105"], ["電話番号", "090-2468-1357"],
                                 ["メール", "haruno.aoki@example.jp"], ["マイナンバー", "1234 5678 9012"], ["申込日", "2026年12月1日"],
                                 ["受付店舗", "みどり薬局 駅前店"]])), "png"),
    "contract_scan": (page(
        "<div style='font-size:22px;font-weight:700;text-align:center'>建物賃貸借契約書（抜粋）</div><br>"
        "<div>貸主：株式会社さくら不動産　借主：森川 春野</div><div>借主の住所：東京都世田谷区太子堂5-4-3</div>"
        "<div>物件：ハイツ三軒茶屋 302号室</div><div>賃料：月額 118,000円（管理費 5,000円）</div>"
        "<div>契約期間：2026年4月1日から2028年3月31日まで（2年）</div>"
        "<div>更新料：新賃料の1か月分。解約は1か月前までに書面で通知する。</div>"
        "<div>連絡先：03-9876-5432</div>"), "scan"),
}

MEMO = """12月の打ち合わせメモ

日時: 2026年12月24日（木）14時〜15時
場所: 本社3階 会議室B
参加: 営業部 3名、人事部 2名

決まったこと
- 来年の予算案は1月10日までに各部が提出する
- 新卒の採用は5名に増やす（担当: 人事部の青木）
- 次回は1月14日（水）

連絡先: 青木 春野（内線 4321、携帯 080-1111-2222）
"""

TRUTH = {
    "extract": {
        "receipt_bakery.png": {"date": "2026-12-19", "total": "2010"},
        "receipt_drug.png": {"date": "2026-11-28", "total": "3456"},
        "invoice_electric.pdf": {"date": "2026-11-30", "total": "8432"},
        "card_statement_nov.pdf": {"total": "28190"},
    },
    "records": {
        "health_2025.pdf": {"体重": "68.2", "LDL": "142", "HbA1c": "5.8", "血圧": "128/82"},
        "health_2026.png": {"体重": "66.9", "LDL": "128", "HbA1c": "5.6", "血圧": "121/78"},
        "card_statement_nov.pdf": {"まるやま": "4280", "定期": "12340", "合計": "28190"},
        "payslip_nov.png": {"基本給": "320000", "所得税": "9800", "差引": "303760"},
    },
    "redact": {
        "application_form.png": {"must": ["青木 春野", "アオキ ハルノ", "1992年8月21日", "梅田3-2-1", "090-2468-1357", "haruno.aoki@example.jp", "1234 5678 9012"],
                                 "keep": ["みどり薬局", "2026年12月1日", "会員登録申込書"]},
        "invoice_electric.pdf": {"must": ["森川 春野", "神宮前9-8-7", "0012-3456-7890"], "keep": ["あおば電力", "8,432円"]},
        "health_2025.pdf": {"must": ["小野寺 青木", "1985年4月3日", "12345678-90"], "keep": ["LDLコレステロール", "142"]},
        "memo_meeting.txt": {"must": ["080-1111-2222", "青木 春野"], "keep": ["会議室B", "1月10日"]},
        "contract_scan.pdf": {"must": ["森川 春野", "太子堂5-4-3", "03-9876-5432"], "keep": ["さくら不動産", "118,000円"]},
    },
}


def chrome(html: Path, out: Path, pdf: bool, width: int):
    profile = out.parent.parent / ".chrome"
    args = [CHROME, "--headless=new", "--disable-gpu", f"--user-data-dir={profile}", "--hide-scrollbars", "--no-pdf-header-footer"]
    if pdf:
        args += [f"--print-to-pdf={out}"]
    else:
        args += [f"--window-size={width + 60},1100", f"--screenshot={out}"]
    subprocess.run(args + [html.as_uri()], check=True, capture_output=True, timeout=120)


def main():
    out = Path(sys.argv[1])
    src = out / ".src"
    mix = out / "mix"
    shutil.rmtree(out, ignore_errors=True)
    src.mkdir(parents=True)
    mix.mkdir()
    for name, (html, kind) in DOCS.items():
        h = src / f"{name}.html"
        h.write_text(html, encoding="utf-8")
        width = 420 if "receipt" in name else 640
        if kind == "png":
            chrome(h, mix / f"{name}.png", False, width)
        elif kind == "pdf":
            chrome(h, mix / f"{name}.pdf", True, width)
        else:  # 文の無い PDF（スキャンの代わり）: PNG を撮って、画像だけの PDF にする
            png = src / f"{name}.png"
            chrome(h, png, False, width)
            subprocess.run(["sips", "-s", "format", "pdf", str(png), "--out", str(mix / f"{name}.pdf")], check=True, capture_output=True)
    # 前からある見本の画像（レシート・表・エラー画面）
    for name in ["receipt", "table", "ui"]:
        h = HERE / "images" / f"{name}.html"
        target = {"receipt": "receipt_bakery.png", "table": "sales_table.png", "ui": "screenshot_error.png"}[name]
        chrome(h, mix / target, False, 420 if name == "receipt" else 700)
    (mix / "memo_meeting.txt").write_text(MEMO, encoding="utf-8")
    # docx（まとめ・名前で、書式のある文書を読めるか）
    h = src / "minutes.html"
    h.write_text("<meta charset=utf-8><h1>新製品の検討会 議事録</h1><p>日時: 2026年12月8日。結論: 発売は2027年3月に延期。理由は部品の調達の遅れ。"
                 "価格は税込 19,800円で据え置き。次の検討会は12月22日。</p>", encoding="utf-8")
    subprocess.run(["textutil", "-convert", "docx", str(h), "-output", str(mix / "minutes.docx")], check=True)
    # 重複: 同じ中身を別の名前と中のフォルダに
    shutil.copy(mix / "receipt_bakery.png", mix / "receipt_bakery のコピー.png")
    (mix / "old").mkdir()
    shutil.copy(mix / "receipt_bakery.png", mix / "old" / "IMG_0412.png")
    shutil.copy(mix / "invoice_electric.pdf", mix / "old" / "invoice_electric.pdf")
    (out / "truth.json").write_text(json.dumps(TRUTH, ensure_ascii=False, indent=1), encoding="utf-8")
    print("\n".join(sorted(str(p.relative_to(mix)) for p in mix.rglob("*") if p.is_file())))


if __name__ == "__main__":
    main()
