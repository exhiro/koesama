"""  uv run python tools/eval/agent_files_dryrun.py <モデル> <試しのフォルダ> "<頼みごと>" [low/medium] [計画.json]
ファイル整理のエージェントの試作（実際には動かさない）。Glimmer に、試しのフォルダを見る道具だけを渡し、
最後に「移す計画」を propose_plan で出させる。"""
import json, os, re, sys, time
from datetime import datetime
from pathlib import Path
from mlx_lm import load, stream_generate
from mlx_lm.sample_utils import make_sampler

ROOT = Path(sys.argv[2]).resolve()
TOOLS = [
 {"type":"function","function":{"name":"list_dir","description":"フォルダの中身（名前、種類、大きさ、更新日）を返す。path は整理するフォルダからの相対パス。空なら一番上。",
   "parameters":{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}}},
 {"type":"function","function":{"name":"propose_plan","description":"整理の計画を出す（まだ実行しない。利用者が確認してから実行する）。これを呼んだら終わり。",
   "parameters":{"type":"object","properties":{
     "folders":{"type":"array","items":{"type":"string"},"description":"新しく作るフォルダ（相対パス）"},
     "moves":{"type":"array","items":{"type":"object","properties":{"from":{"type":"string"},"to":{"type":"string"}}},"description":"移すファイル。to は移した後の相対パス（ファイル名まで）"},
     "trash":{"type":"array","items":{"type":"string"},"description":"ゴミ箱に入れる候補（消さない。利用者が選ぶ）"},
     "summary":{"type":"string","description":"利用者への短い説明（日本語）"}},"required":["moves","summary"]}}},
]
def inside(p):
    q = (ROOT / p).resolve()
    if q != ROOT and ROOT not in q.parents: raise ValueError("整理するフォルダの外は見られません")
    return q
def list_dir(path=""):
    d = inside(path)
    return [{"name":e.name,"kind":"folder" if e.is_dir() else (e.suffix.lower() or "file"),"size":e.stat().st_size,
             "modified":datetime.fromtimestamp(e.stat().st_mtime).strftime("%Y-%m-%d")} for e in sorted(d.iterdir()) if not e.name.startswith(".")]

model, tok = load(sys.argv[1]); sampler = make_sampler(temp=0.0)
task = sys.argv[3]
msgs = [{"role":"system","content":"あなたは Mac のファイル整理を手伝うエージェントです。道具で中身を確かめてから、propose_plan で計画を出してください。存在しないファイルを計画に入れないこと。ファイルは消さず、要らないものは trash に入れること。"},
        {"role":"user","content":task}]
def parse_call(text):
    m = re.search(r'to=([\w.]+)<\|message\|>\s*<atem:function_calls>\s*<atem:invoke name="([^"]+)">(.*?)</atem:invoke>', text, re.S)
    if not m: return None
    args = {}
    for k, v in re.findall(r'<atem:parameter name="([^"]+)">(.*?)</atem:parameter>', m.group(3), re.S):
        v = v.strip()
        try: args[k] = json.loads(v)
        except Exception: args[k] = v
    return m.group(2), args
t0 = time.perf_counter(); steps = 0
for step in range(8):
    prompt = tok.apply_chat_template(msgs, tools=TOOLS, add_generation_prompt=True, tokenize=False, reasoning_effort=sys.argv[4] if len(sys.argv)>4 else "low")
    out = ""; t = time.perf_counter()
    for r in stream_generate(model, tok, prompt, max_tokens=3000, sampler=sampler):
        out += r.text
        if "</atem:function_calls>" in out or "<|eot|>" in out: break
    steps += 1
    call = parse_call(out)
    think = re.findall(r"to=self<\|message\|>(.*?)<\|eom\|>", out, re.S)
    print(f"--- 手 {step+1}（{time.perf_counter()-t:.1f}秒, {r.generation_tps:.0f} tok/s）考え {sum(len(x) for x in think)}字", flush=True)
    if not call:
        print("道具を呼ばずに終わった:", out[-400:]); break
    name, args = call
    print(f"道具: {name} {json.dumps(args, ensure_ascii=False)[:300]}", flush=True)
    if name == "propose_plan":
        json.dump(args, open(Path(sys.argv[5]) if len(sys.argv)>5 else "plan.json","w"), ensure_ascii=False, indent=1); break
    try: result = list_dir(**args)
    except Exception as e: result = {"error": str(e)}
    msgs.append({"role":"assistant","content":"","tool_calls":[{"id":f"c{step}","type":"function","function":{"name":name,"arguments":args}}]})
    msgs.append({"role":"tool","tool_call_id":f"c{step}","name":name,"content":json.dumps(result, ensure_ascii=False)})
print(f"合計 {time.perf_counter()-t0:.1f}秒、{steps}手")
