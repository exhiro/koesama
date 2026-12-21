"""整え: Gemma 4 12B と Muse Glimmer 1.5 30B を同じ入力で比べる（速さ・仕上がり・メモリ）。
  uv run python tools/eval/compare_polish.py <モデルのフォルダ> <結果.json>
"""
import json, sys, time
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "src"))
import mlx.core as mx
from haas2me import polish

# 音声認識の生の出力に似せた入力（句読点なし、同じ読みの取り違え、言いよどみ）。人の名前は使わない
RAWS = [
    "今日はいい天気ですね午後から駅前のカフェで打ち合わせがあります",
    "来週の会議の資料を金曜日までに送ってもらえますか",
    "えーとあの明日の朝は雨らしいので傘を忘れないようにしましょう",
    "このプルリクエストはテストが通ったらマージしてくださいレビューは私がやります",
    "患者は三日前から心窩部痛と悪心を訴え既往歴に逆流性食道炎があります",
    "血液検査でシーアールピーが上昇しており白血球数も一万二千と高値でした",
    "抗凝固薬を内服中のため抜歯の前に休薬するか主治医に確認してください",
    "二型糖尿病で通院中の患者さんでエイチビーエーワンシーは七点八パーセントでした",
    "見積もりの金額は税抜きで三十二万円納期は来月の十五日でお願いします",
    "週末は家族で公園に行ってお弁当を食べる予定です天気が良ければですけど",
    "このアプリは音声を外に送らずに全部マックの中で処理しますだから安心です",
    "昨日のミーティングで決まったことを議事録にまとめて共有しておきました",
    "あのすみませんさっきの件ですがやっぱり来週に変更してもいいですか",
    "サーバーのメモリが足りなくなっているのでインスタンスのサイズを上げましょう",
    "契約書の第三条の内容について法務の確認が終わるまで署名は待ってください",
    "新しいキーボードを買ったんですけど打鍵感がすごく良くて気に入ってます",
    "会議室の予約が取れなかったのでオンラインで実施しますリンクは後で送ります",
    "子供の学校の行事が重なっているので来週の水曜日は午後から休みます",
    "このバグは再現手順が分からないのでログを集めてから調べることにします",
    "お世話になっております先日ご依頼いただいた件について進捗をご報告します",
]
INSTRUCT = [("昨日のミーティングで決まったことを議事録にまとめて共有しておきました", "英語に翻訳する"),
            ("会議室の予約が取れなかったのでオンラインで実施しますリンクは後で送ります", "敬語にする"),
            ("このバグは再現手順が分からないのでログを集めてから調べることにします", "箇条書きにする")]

model, out = Path(sys.argv[1]), Path(sys.argv[2])
if "Glimmer" in model.name:
    # Glimmer: 既定は「考える」が最大（xhigh）。考えを飛ばして、利用者への答え（to=user）から書かせる
    import re
    from mlx_lm import generate
    def _gen(self, system, user, max_tokens):
        prompt = self.tokenizer.apply_chat_template(
            [{"role": "system", "content": system}, {"role": "user", "content": user}],
            add_generation_prompt=True, tokenize=False, reasoning_effort="low") + " to=user<|message|>"
        o = generate(self.model, self.tokenizer, prompt=prompt, max_tokens=max_tokens, sampler=self._sampler)
        return re.split(r"<\|eot\|>|<\|eom\|>|<\|start\|>", o)[0].strip()
    polish.Polisher._generate = _gen
t = time.perf_counter(); p = polish.Polisher(model); p.warm_up(); load = time.perf_counter() - t
rows = []
for i, text in enumerate(RAWS):
    t = time.perf_counter(); r = p.polish(text, style="punct"); s = time.perf_counter() - t
    rows.append({"kind": "polish", "text": text, "out": r.text, "raw": r.raw_output, "accepted": r.accepted, "seconds": round(s, 2)})
    print(f"{s:5.2f}s {r.text}", flush=True)
for text, ins in INSTRUCT:
    t = time.perf_counter(); r = p.instruct(text, ins); s = time.perf_counter() - t
    rows.append({"kind": "instruct", "instruction": ins, "text": text, "out": r.text, "seconds": round(s, 2)})
    print(f"{s:5.2f}s [{ins}] {r.text}", flush=True)
peak = mx.get_peak_memory() / 2**30 if hasattr(mx, "get_peak_memory") else mx.metal.get_peak_memory() / 2**30
pol = [r["seconds"] for r in rows if r["kind"] == "polish"]
summary = {"model": model.name, "load_s": round(load, 1), "peak_gb": round(peak, 1),
           "polish_avg_s": round(sum(pol) / len(pol), 2), "polish_max_s": max(pol)}
print(json.dumps(summary, ensure_ascii=False))
out.write_text(json.dumps({"summary": summary, "rows": rows}, ensure_ascii=False, indent=1))
