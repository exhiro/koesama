"""Python のエンジンの受け口（serve.Server）に、記録の録音から作ったメッセージの列を流し、返事と保存したものを残す。
Swift の `kotodama-engine serve --replay` に同じ列を流して比べる（engine/parity/serve_compare.py）。

  .venv/bin/python -I engine/parity/serve_cases.py <置き場> [録音の本数]

置き場に stream.jsonl（流す列）、home-py/（Python の置き場）、python.jsonl（返事）を作る。記録を含むので、置き場はリポジトリの外にする。
読み直しの間隔は届いた音声の長さで数える（wall_clock=False）。画面の語の読みは、録音の外にいる時に、聞くものが無くなるまで聞く。
"""
import base64, json, os, random, shutil, sys
from pathlib import Path

import numpy as np
import soundfile as sf

root = Path(__file__).resolve().parents[2]
out = Path(sys.argv[1]); count = int(sys.argv[2]) if len(sys.argv) > 2 else 30
home = out / "home-py"
shutil.rmtree(home, ignore_errors=True)
home.mkdir(parents=True)
for name in ("vocab.txt", "commands.txt"):
    shutil.copy(root / name, home / name)
(home / "models").mkdir()
for name in ("Haas-ja-v1.0-mlx", "parakeet-tdt-0.6b-v2-mlx", "llm"):
    (home / "models" / name).symlink_to(root / "models" / name)
os.environ["KOTODAMA_HOME"] = str(home)
sys.path.insert(0, str(root / "src"))

from haas_ja_local import load_audio  # noqa: E402

rng = random.Random(11)
rows = [json.loads(l) for l in (root / "data/sessions.jsonl").read_text(encoding="utf-8").splitlines() if l.strip()]
full = [r for r in rows if r.get("full_audio") and r.get("language", "ja") == "ja" and 1.5 <= r["full_audio"]["seconds"] <= 40]
commands = [r for r in full if r.get("mode") == "command"]
plain = [r for r in full if r.get("mode") != "command"]
rng.shuffle(plain)
picked = commands[:6] + plain[:count]
rng.shuffle(picked)
english = sorted((out / "en").glob("*.wav"))[:4] if (out / "en").is_dir() else []

lines: list[str] = []
def msg(**m): lines.append(json.dumps(m, ensure_ascii=False))
def audio(samples: np.ndarray):
    pcm = np.clip(np.round(samples * 32768), -32768, 32767).astype("<i2").tobytes()
    i = 0
    while i < len(pcm):
        n = rng.randrange(160, 2400) * 2
        msg(type="audio", pcm=base64.b64encode(pcm[i:i + n]).decode())
        i += n
screens = ["GitHub の Pull Request を Kubernetes の上で Copilot に見せる", "Notion と Figma と Vercel の話", "TypeScript と PostgreSQL"]
msg(type="saving", on=True, days=30)
msg(type="keys", keys={"なし": ""})
msg(type="audio", pcm="AAAA")  # 録音の外の音
lines.append("{これは JSON ではない")
msg(type="nothing")
for n, r in enumerate(picked):
    samples = load_audio(root / "data" / r["full_audio"]["path"])
    kind = n % 9
    if n == len(picked) // 2:
        msg(type="reload")
        msg(type="llm", tier="ume")
    if n == len(picked) // 3:
        msg(type="screen_forget")
    if kind == 5:
        msg(type="start", trial=True); audio(samples); msg(type="stop"); continue
    if kind == 6:
        msg(type="start"); audio(samples[: len(samples) // 2]); msg(type="cancel"); continue
    if kind == 7:
        msg(type="start"); msg(type="stop", instruction="箇条書きにして", command="箇条書きにして", target=r["raw"][:60]); continue
    msg(type="start")
    if n % 2 == 0:
        msg(type="screen", text=screens[n % 3] + "\n" + r["raw"][:40])
    audio(samples)
    if kind == 3:
        msg(type="stop", instruction="内容を変えずに、丁寧なビジネス文書の日本語に書き直す", command="丁寧にして", target="使わない")
    elif kind == 4:
        msg(type="stop", target="明日の会議は十時からです。資料は共有フォルダにあります。")
    else:
        msg(type="stop")
for f in english:
    samples, _ = sf.read(f, dtype="float32")
    msg(type="start", language="en"); audio(samples); msg(type="stop")
msg(type="quit")
(out / "stream.jsonl").write_text("\n".join(lines) + "\n", encoding="utf-8")

# Python のエンジンで流す（cli._cmd_serve と同じ組み立て。wall_clock だけ False）
import io  # noqa: E402
from haas2me import cli  # noqa: E402
from haas2me.engine import DEFAULT_MODEL, HOME, Engine, load_vocabulary  # noqa: E402
from haas2me.polish import Polisher, llm_for, load_commands  # noqa: E402
from haas2me.remote import load_remotes  # noqa: E402
from haas2me.screen import ScreenWords  # noqa: E402
from haas2me.serve import Server  # noqa: E402
from haas2me.store import Store  # noqa: E402
from haas2me.timing import Estimator  # noqa: E402

engine = Engine(DEFAULT_MODEL, load_vocabulary(HOME / "vocab.txt", [], alpha=2.0)); engine.warm_up()
def load_config():
    names = {}; c, k = load_commands(HOME / "commands.txt", names); remotes = load_remotes(HOME / "models.txt")
    return c, k, {t: remotes[n] for t, n in names.items() if n in remotes}
def load_llm(tier):
    p = Polisher(llm_for(tier)); p.warm_up(); return p
c, k, routes = load_config()
buffer = io.StringIO()
server = Server(engine, buffer, store_factory=lambda: Store(source="app"), vocab_path=HOME / "vocab.txt", alpha=2.0,
                wall_clock=False, polisher=load_llm("ume"), style="punct", commands=c, keyword=k, routes=routes,
                config_loader=load_config, llm_loader=load_llm, estimator=Estimator(HOME / "data" / "sessions.jsonl"),
                screen=ScreenWords(HOME / "screen_words.txt"), data_dir=HOME / "data", english_loader=cli._english)
server.ready()
for line in lines:
    if not server.handle(line):
        break
    while server.session is None and server.idle():
        pass
(out / "python.jsonl").write_text(buffer.getvalue(), encoding="utf-8")
print(len(lines), "行を流した。返事", buffer.getvalue().count("\n"), "行")
