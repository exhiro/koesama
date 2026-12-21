"""Gemma 4 12B: 画像の細かさ（max_soft_tokens）を 1120 に上げ、「位置や空白は再現しない」と頼んでレシートを読む。
  <mlx-vlm の環境>/bin/python tools/eval/gemma_receipt_hires.py <モデル> <画像のフォルダ>
"""
import sys, time
from mlx_vlm import load, generate
model, processor = load(sys.argv[1])
ip = processor.image_processor
q = "この画像の文字をすべて書き起こしてください。位置や空白は再現せず、1行ずつ「品目 金額」のように半角スペース1つで区切ってください。そのあと、合計金額と、いちばん高い品目を答えてください。"
for n in [1120]:
    ip.max_soft_tokens = n
    msgs = [{"role": "user", "content": [{"type": "image"}, {"type": "text", "text": q}]}]
    prompt = processor.apply_chat_template(msgs, add_generation_prompt=True, tokenize=False, enable_thinking=False)
    t = time.perf_counter()
    r = generate(model, processor, prompt, image=[f"{sys.argv[2]}/receipt.png"], max_tokens=700, temperature=0.0, verbose=False)
    print(f"\n===== max_soft_tokens={n} {time.perf_counter()-t:.1f}s prompt {r.prompt_tokens} tok\n{r.text[:1100]}", flush=True)
