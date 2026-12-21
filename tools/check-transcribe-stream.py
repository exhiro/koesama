# 録音の文字起こし（koesama-engine transcribe-stream）を確かめる: python3 -I tools/check-transcribe-stream.py <エンジン> <16kHz の WAV>...
# WAV を順にトラック 0・1・0… の枠で標準入力へ渡し、返った JSON を出す。KOESAMA_HOME と KOESAMA_ENGINE_RESOURCES を付けて動かす
import sys, struct, subprocess, json, wave, os
engine, *wavs = sys.argv[1:]
p = subprocess.Popen([engine, "transcribe-stream", "--no-vocab"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
def frame(kind, payload): p.stdin.write(kind + struct.pack("<I", len(payload)) + payload); p.stdin.flush()
ready = json.loads(p.stdout.readline()); print("ready", ready)
t = 0.0
for i, w in enumerate(wavs):
    with wave.open(w) as f:
        pcm = f.readframes(f.getnframes()); n = f.getnframes()
    frame(b"A", struct.pack("<Bd", i % 2, t) + pcm); t += n / 16000
frame(b"E", b"")
for line in p.stdout:
    o = json.loads(line); print(o.get("type"), o.get("track"), round(o.get("start", 0), 2), o.get("text", ""))
print("exit", p.wait())
