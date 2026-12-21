"""Glimmer 1.5 の画像の読み取り（日本語の OCR・表・画面の説明）を試す。
mlx-vlm 0.8.5 は、プロジェクトの部品ではない。別の Python 環境に入れ、Hugging Face のモデルに付いている
mlx-vlm-muse-glimmer-1.5.patch を当てて使う（docs/dev/llm-glimmer-2026-12.md）。
  <環境>/bin/python tools/eval/glimmer_images.py <モデルのフォルダ> <画像のフォルダ>
画像は tools/eval/images/*.html を Chrome で画面写しにしたもの。
"""
import sys, time, re
import mlx.core as mx
from mlx_vlm import load, generate
M = sys.argv[1]
t = time.perf_counter(); model, processor = load(M); print(f"load {time.perf_counter()-t:.1f}s", flush=True)
TASKS = [
    ("receipt.png", "この画像の文字をすべて書き起こしてください。そのあと、合計金額と、いちばん高い品目を答えてください。"),
    ("table.png", "この表を Markdown の表に書き起こしてください。そのあと、12月にいちばん売上が多い部門と、7月から12月で伸び率がいちばん大きい部門を答えてください。"),
    ("ui.png", "これは何の画面ですか。何が起きていて、利用者は何をすればよいかを日本語で短く説明してください。"),
]
for img, q in TASKS:
    msgs = [{"role": "user", "content": [{"type": "image"}, {"type": "text", "text": q}]}]
    prompt = processor.apply_chat_template(msgs, add_generation_prompt=True, tokenize=False, reasoning_effort="low") + " to=user<|message|>"
    t = time.perf_counter()
    r = generate(model, processor, prompt, image=[f"{sys.argv[2]}/{img}"], max_tokens=900, temperature=0.0, verbose=False)
    text = r.text if hasattr(r, "text") else str(r)
    text = re.split(r"<\|eot\|>|<\|eom\|>|<\|start\|>", text)[0].strip()
    print(f"\n===== {img}  {time.perf_counter()-t:.1f}s  ({getattr(r,'generation_tokens','?')} tok, {getattr(r,'generation_tps',0):.1f} tok/s, prompt {getattr(r,'prompt_tokens','?')} tok)\n{text}", flush=True)
print(f"\npeak {mx.get_peak_memory()/2**30:.1f} GB")
