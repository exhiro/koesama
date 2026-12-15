import base64
import io
import json
import subprocess
import sys
from pathlib import Path

import numpy as np
import pytest

from haas2me.engine import DEFAULT_MODEL, Engine, load_vocabulary
from haas2me.serve import Server, common_prefix

ROOT = Path(__file__).parents[1]
SAMPLE = ROOT / "third_party/haas-ja-local/tests/data/ja_short.flac"
needs_model = pytest.mark.skipif(
    not (DEFAULT_MODEL / "model.safetensors").is_file() or not SAMPLE.is_file(), reason="model not converted"
)


def audio_lines(audio: np.ndarray, frame: int = 480) -> list[str]:
    pcm = (np.clip(audio, -1, 1) * 32767).astype("<i2")
    return [
        json.dumps({"type": "audio", "pcm": base64.b64encode(pcm[i : i + frame].tobytes()).decode()})
        for i in range(0, len(pcm), frame)
    ]


def sample_audio() -> np.ndarray:
    from haas_ja_local import load_audio

    gap = np.zeros(16000, dtype=np.float32)
    one = load_audio(SAMPLE)
    return np.concatenate([gap, one, gap, one, gap[:4000]])


def test_common_prefix():
    assert common_prefix("今日は良い", "今日はよい天気") == 3
    assert common_prefix("", "abc") == 0


@needs_model
def test_session_messages():
    out = io.StringIO()
    server = Server(Engine(vocabulary=load_vocabulary(None, ["天気=てんき"])), out, wall_clock=False)
    lines = ['{"type":"start"}', *audio_lines(sample_audio()), '{"type":"stop"}', "not json", '{"type":"nope"}']
    server.run(lines)
    messages = [json.loads(line) for line in out.getvalue().splitlines()]
    assert messages[0] == {"type": "ready", "words": 1, "commands": []}
    updates = [m for m in messages if m["type"] == "update"]
    # settled は伸びるだけ
    for a, b in zip(updates, updates[1:], strict=False):
        assert b["settled"].startswith(a["settled"])
    assert all(0 <= m["stable"] <= len(m["pending"]) for m in updates)
    assert any(m["pending"] and m["stable"] > 0 for m in updates)
    stopped = [m for m in messages if m["type"] == "stopped"]
    text = "今日は良い天気ですね。今日は良い天気ですね。"
    assert stopped == [{"type": "stopped", "text": text, "raw": text, "phrases": 2, "mode": "raw", "on_target": False}]
    assert [m["type"] for m in messages[-2:]] == ["error", "error"]


@needs_model
def test_cancel_discards_and_audio_outside_a_session_is_ignored():
    out = io.StringIO()
    server = Server(Engine(), out, wall_clock=False)
    lines = audio_lines(sample_audio())
    server.run([*lines[:20], '{"type":"start"}', *lines[:60], '{"type":"cancel"}'])
    messages = [json.loads(line) for line in out.getvalue().splitlines()]
    assert messages[-1] == {"type": "stopped", "text": "", "raw": "", "phrases": 0, "mode": "raw", "on_target": False}


@needs_model
def test_subprocess_stdout_is_json_only():
    lines = ['{"type":"start"}', *audio_lines(sample_audio()), '{"type":"stop"}', '{"type":"quit"}']
    done = subprocess.run(
        [sys.executable, "-m", "haas2me.cli", "serve", "--no-save", "--no-vocab", "--no-llm"],
        input="\n".join(lines) + "\n",
        capture_output=True,
        text=True,
        timeout=120,
        cwd=ROOT,
    )
    assert done.returncode == 0, done.stderr
    messages = [json.loads(line) for line in done.stdout.splitlines()]
    assert messages[0]["type"] == "ready"
    assert messages[-1]["type"] == "stopped" and messages[-1]["phrases"] == 2


class FakePolisher:
    def polish(self, text, *, style, words, context=""):
        from haas2me.polish import Polished

        return Polished("【整】" + text, text, True, 0.0)

    def instruct(self, text, instruction):
        from haas2me.polish import Polished

        return Polished(f"[{instruction}]{text}", "", True, 0.0)


@needs_model
def test_stop_polishes_or_runs_a_command():
    out = io.StringIO()
    server = Server(
        Engine(), out, wall_clock=False, polisher=FakePolisher(), commands={"今日は良い天気ですね": "英訳"}, keyword=None
    )
    lines = ['{"type":"start"}', *audio_lines(sample_audio()), '{"type":"stop"}']
    server.run(lines)
    messages = [json.loads(line) for line in out.getvalue().splitlines()]
    polishing = [m for m in messages if m["type"] == "polishing"]
    # 全文の整え直し（command なし）と、指示の実行。どちらも待ち時間の見積もりが付く
    assert [m["command"] for m in polishing] == [None, "英訳"]
    assert all(m["text"] == "今日は良い天気ですね。今日は良い天気ですね。" and m["estimate"] >= 0 for m in polishing)
    assert messages[-2] == polishing[-1]
    assert messages[-1]["mode"] == "command"
    # 2フレーズ以上のときは、最後に全文をまとめて整え直す（【整】は先頭に1つだけ付く）
    assert messages[-1]["text"] == "[英訳]【整】今日は良い天気ですね"
    # 話している最中の update で、確定分はすでに整っている
    assert any(m["type"] == "update" and m["settled"] == "【整】今日は良い天気ですね。" for m in messages)

    out = io.StringIO()
    Server(Engine(), out, wall_clock=False, polisher=FakePolisher()).run(lines)
    last = json.loads(out.getvalue().splitlines()[-1])
    assert last["mode"] == "polish" and last["text"] == "【整】今日は良い天気ですね。今日は良い天気ですね。"
    assert last["raw"] == "今日は良い天気ですね。今日は良い天気ですね。"


def test_noise_floor_threshold():
    from haas2me.serve import NoiseFloor

    n = NoiseFloor()
    assert n.threshold() == NoiseFloor.START
    for level in [0.003] * 100 + [0.03] * 100:
        n.add(np.full(480, level, dtype=np.float32))
    assert n.threshold() == pytest.approx(0.0075, abs=1e-4)
    for _ in range(400):
        n.add(np.full(480, 0.02, dtype=np.float32))
    assert n.threshold() == NoiseFloor.HIGH


@needs_model
def test_quiet_speech_and_short_tail_are_kept(tmp_path):
    from haas_ja_local import load_audio

    from haas2me.store import Store

    rng = np.random.default_rng(0)
    one = load_audio(SAMPLE)
    quiet = one * (0.008 / float(np.sqrt(np.mean(one**2))))  # 公式の線（0.012）より小さい声
    noise = lambda seconds: (rng.standard_normal(int(seconds * 16000)) * 0.002).astype(np.float32)  # noqa: E731
    audio = np.concatenate([noise(1.0), quiet, noise(1.0), quiet[:12000]])  # 最後は言いかけで切れる
    audio += noise(len(audio) / 16000)[: len(audio)]
    out = io.StringIO()
    store = Store(tmp_path, source="test")
    server = Server(Engine(), out, wall_clock=False, store_factory=lambda: store)
    # 100msずつ届いても同じに扱える
    server.run(['{"type":"saving","on":true}', '{"type":"start"}', *audio_lines(audio, frame=1600), '{"type":"stop"}'])
    last = json.loads(out.getvalue().splitlines()[-1])
    assert last["phrases"] == 2 and last["text"].startswith("今日は")
    session = json.loads((tmp_path / "sessions.jsonl").read_text(encoding="utf-8"))
    assert session["full_audio"]["seconds"] == pytest.approx(len(audio) / 16000, abs=0.01)
    assert (tmp_path / session["full_audio"]["path"]).is_file()


@needs_model
def test_stop_with_target_runs_the_spoken_words_as_an_instruction():
    out = io.StringIO()
    server = Server(Engine(), out, wall_clock=False, polisher=FakePolisher())
    from haas_ja_local import load_audio

    one = np.concatenate([np.zeros(8000, dtype=np.float32), load_audio(SAMPLE), np.zeros(4000, dtype=np.float32)])
    stop = json.dumps({"type": "stop", "target": "こんにちは"})
    server.run(['{"type":"start"}', *audio_lines(one), stop])
    last = json.loads(out.getvalue().splitlines()[-1])
    assert last["mode"] == "instruct"
    assert last["text"] == "[今日は良い天気ですね]こんにちは"

    # LLMなしでは何も入力しない
    out = io.StringIO()
    Server(Engine(), out, wall_clock=False).run(['{"type":"start"}', *audio_lines(one), stop])
    lines = [json.loads(line) for line in out.getvalue().splitlines()]
    assert lines[-1]["text"] == "" and lines[-2]["type"] == "error"


@needs_model
def test_stop_with_a_preset_instruction():
    from haas_ja_local import load_audio

    one = np.concatenate([np.zeros(8000, dtype=np.float32), load_audio(SAMPLE), np.zeros(4000, dtype=np.float32)])
    stop = json.dumps({"type": "stop", "instruction": "英訳", "target": "前の文章"})

    # 話した文章があれば、それに実行する
    out = io.StringIO()
    server = Server(Engine(), out, wall_clock=False, polisher=FakePolisher(), commands={"英語にして": "英訳"})
    server.run(['{"type":"start"}', *audio_lines(one), stop])
    messages = [json.loads(line) for line in out.getvalue().splitlines()]
    assert messages[0]["commands"] == [{"trigger": "英語にして", "instruction": "英訳"}]
    assert messages[-1]["mode"] == "command" and messages[-1]["on_target"] is False
    assert messages[-1]["text"] == "[英訳]【整】今日は良い天気ですね。"

    # 何も話していなければ、target に実行する
    out = io.StringIO()
    Server(Engine(), out, wall_clock=False, polisher=FakePolisher()).run(['{"type":"start"}', stop])
    last = json.loads(out.getvalue().splitlines()[-1])
    assert last["on_target"] is True and last["text"] == "[英訳]前の文章" and last["mode"] == "command"

    # 話しておらず target もなければ、何も入力しない
    out = io.StringIO()
    Server(Engine(), out, wall_clock=False, polisher=FakePolisher()).run(
        ['{"type":"start"}', '{"type":"stop","instruction":"英訳"}']
    )
    assert json.loads(out.getvalue().splitlines()[-1])["text"] == ""


def test_a_routed_instruction_goes_to_the_other_llm():
    """@名前 を付けた指示は別のLLM（OpenAI形式）へ送る。にせのサーバーを立てて、届いた中身と結果を確かめる。"""
    import threading
    from http.server import BaseHTTPRequestHandler, HTTPServer

    from haas2me.polish import load_commands
    from haas2me.remote import Remote

    seen = {}

    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            seen["path"], seen["auth"] = self.path, self.headers.get("Authorization")
            seen["body"] = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            reply = {"choices": [{"message": {"content": "<think>うーん</think>\n答えです"}}]}
            data = json.dumps(reply).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def log_message(self, *args):
            pass

    httpd = HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    try:
        remote = Remote("lm", f"http://127.0.0.1:{httpd.server_port}/v1", "some-model")
        out = io.StringIO()
        import types

        server = Server(types.SimpleNamespace(vocabulary=None), out, polisher=None, commands={"答えて": "質問に答える"}, routes={"答えて": remote})
        server.keys = {"lm": "secret"}
        server.ready()
        server.run(['{"type":"start"}', json.dumps({"type": "stop", "instruction": "質問に答える", "command": "答えて", "target": "空はなぜ青い"})])
    finally:
        httpd.shutdown()
    messages = [json.loads(line) for line in out.getvalue().splitlines()]
    assert messages[0]["commands"] == [{"trigger": "答えて", "instruction": "質問に答える", "model": "lm"}]
    sent = next(m for m in messages if m["type"] == "polishing")
    assert (sent["text"], sent["command"], sent["model"]) == ("", "質問に答える", "lm") and sent["estimate"] >= 0
    assert messages[-1]["text"] == "答えです" and messages[-1]["mode"] == "command"
    assert seen["path"] == "/v1/chat/completions" and seen["auth"] == "Bearer secret"
    assert seen["body"]["model"] == "some-model" and "空はなぜ青い" in seen["body"]["messages"][1]["content"]


def test_commands_file_routes(tmp_path):
    from haas2me.polish import load_commands

    path = tmp_path / "commands.txt"
    path.write_text("英語にして=英訳\n答えて@lm=質問に答える\n", encoding="utf-8")
    routes = {}
    commands, _ = load_commands(path, routes)
    assert commands == {"英語にして": "英訳", "答えて": "質問に答える"} and routes == {"答えて": "lm"}


def test_update_reports_a_spoken_keyword():
    import types

    server = Server(
        types.SimpleNamespace(vocabulary=None),
        io.StringIO(),
        polisher=FakePolisher(),
        commands={"英語にして": "英語に翻訳する"},
        keyword=("ジャービスよ",),
    )
    assert server._spotted("明日は晴れです。英語にして") == {"command": "英語にして", "body": "明日は晴れです"}
    assert server._spotted("明日は晴れです。英語にしてほしい") == {}
    assert server._spotted("英語にして") == {}  # 本文が無ければ、ただの文章
    assert server._spotted("明日は晴れです。ジャービスよ、短くして") == {
        "command": "短くして", "body": "明日は晴れです", "free": True}
    # 合言葉を言った瞬間（指示はまだ）から知らせる
    assert server._spotted("明日は晴れです。ジャービスよ") == {"command": "", "body": "明日は晴れです", "free": True}
    server.polisher = None
    assert server._spotted("明日は晴れです。英語にして") == {}


@needs_model
def test_a_trial_returns_what_was_heard_without_saving_or_polishing():
    out = io.StringIO()
    server = Server(Engine(vocabulary=load_vocabulary(None, ["天気=てんき"])), out, wall_clock=False, polisher=FakePolisher())
    server.run(['{"type":"start","trial":true}', *audio_lines(sample_audio()), '{"type":"stop"}'])
    messages = [json.loads(line) for line in out.getvalue().splitlines()]
    assert [m["type"] for m in messages] == ["ready", "heard"]  # update も stopped も出さない
    assert messages[1]["plain"] and not set(messages[1]["plain"]) & set("、。")
    assert server.trial is False and server.session is None


def test_keyword_before_a_fixed_command_is_not_left_in_the_body():
    from haas2me.polish import split_command

    commands, keyword = {"英語にして": "英語に翻訳する"}, ("ジャービスよ",)
    assert split_command("悪くはないですね。ジャービスよ英語にして", commands, keyword) == ("悪くはないですね", "英語に翻訳する")
    assert split_command("悪くはないですね。ジャービスよ、英語にして。", commands, keyword) == ("悪くはないですね", "英語に翻訳する")
    assert split_command("悪くはないですね。英語にして", commands, keyword) == ("悪くはないですね", "英語に翻訳する")
    # 1文字だけの指示は、指示として扱わない
    assert split_command("やばくね？ジャービスよで", commands, keyword) == ("やばくね？ジャービスよで", None)
    assert split_command("やばくね？ジャービスよ短くして", commands, keyword) == ("やばくね", "短くして")


def test_screen_words_are_learned_only_when_idle_and_one_at_a_time(tmp_path):
    from haas2me.polish import reading
    from haas2me.screen import ScreenWords

    if reading("") is None:
        return

    class Idle:  # 語彙なしのエンジンの代わり（この試験では認識しない）
        vocabulary = None

    class Reader(FakePolisher):
        asked: list[str] = []

        def _generate(self, system, user, max_tokens):
            self.asked.append(user)
            return {"<語>OpenWhispr</語>": "オープンウィスパー", "<語>Gemma</語>": "ジェマ"}[user]

    out = io.StringIO()
    words = ScreenWords(tmp_path / "screen_words.txt")
    server = Server(Idle(), out, wall_clock=False, polisher=Reader(), screen=words)
    server.handle('{"type":"screen","text":"OpenWhispr"}')  # 録音の外で届いた画面は使わない
    assert words.current == [] and not server.idle()
    server.session = object()  # 録音中のつもり
    server.handle(json.dumps({"type": "screen", "text": "OpenWhispr と Gemma の話"}))
    assert words.current == ["OpenWhispr", "Gemma"]
    assert server.idle() and len(Reader.asked) == 1  # 1回に1語
    assert not server.idle()  # 録音中は、続けては聞かない（0.5秒あける）
    server.session = None
    assert server.idle() and not server.idle()
    words.see("OpenWhispr と Gemma の話")
    assert words.fix("オープンミスパーとジェマ") == "OpenWhisprとGemma"
    assert "の話" not in (tmp_path / "screen_words.txt").read_text(encoding="utf-8")
    server.handle('{"type":"screen_forget"}')
    assert not (tmp_path / "screen_words.txt").exists() and words.readings == {}


def test_saving_switch_prunes_old_recordings_and_can_wipe(tmp_path):
    from datetime import datetime

    from haas2me.store import prune

    class Idle:
        vocabulary = None

    data = tmp_path / "data"
    for day in ("2026-10-01", "2026-11-25"):
        (data / "audio" / day).mkdir(parents=True)
        (data / "audio" / day / "a.flac").write_bytes(b"x")
    (data / "audio" / "notes").mkdir()  # 日付でない名前のものは触らない
    lines = [{"time": "2026-10-01T10:00:00", "text": "古い"}, {"time": "2026-11-25T10:00:00", "text": "新しい"}]
    for name in ("log.jsonl", "sessions.jsonl"):
        (data / name).write_text("".join(json.dumps(x, ensure_ascii=False) + "\n" for x in lines), encoding="utf-8")
    now = datetime(2026, 12, 1, 12, 0, 0)
    assert prune(0, data, now=now) == 0 and (data / "audio" / "2026-10-01").is_dir()  # 0 は消さない
    assert prune(30, data, now=now) == 3
    assert sorted(p.name for p in (data / "audio").iterdir()) == ["2026-11-25", "notes"]
    assert "古い" not in (data / "log.jsonl").read_text(encoding="utf-8")
    assert "新しい" in (data / "sessions.jsonl").read_text(encoding="utf-8")

    made = []
    server = Server(Idle(), io.StringIO(), wall_clock=False, store_factory=lambda: made.append(1), data_dir=data)
    server.handle('{"type":"saving","on":false,"days":30}')
    server._start()
    assert made == [] and server.store is None  # 保存しない設定では、保存の用意もしない
    server.session = None
    server.handle('{"type":"saving","on":true,"days":0}')
    server._start()
    assert made == [1] and (data / "audio" / "2026-11-25").is_dir()
    server.session = None
    server.handle('{"type":"recordings_delete"}')
    assert not (data / "audio").exists() and not (data / "log.jsonl").exists()


def test_english_recording_skips_polish_and_joins_phrases_with_spaces():
    from haas2me.engine import Reading
    from haas2me.live import Settled

    class Idle:
        vocabulary = None

    class English(Idle):
        pass

    class NeverPolish:
        name = "x"

        def polish(self, *a, **k):
            raise AssertionError("英語では整えない")

    out = io.StringIO()
    english = English()
    server = Server(Idle(), out, wall_clock=False, store_factory=lambda: None, polisher=NeverPolish(), english_loader=lambda: english)
    server.handle('{"type":"saving","on":false,"days":0}')
    server.handle('{"type":"start","language":"en"}')
    assert server.language == "en" and server.session.engine is english
    for text in ("Hello there.", "How are you?"):
        server._on_settled(Settled(audio=np.zeros(1600, dtype=np.float32), reading=Reading(text, text, text, 0.1), start_seconds=0.0))
    server.handle('{"type":"stop"}')
    stopped = [json.loads(line) for line in out.getvalue().splitlines() if '"stopped"' in line][-1]
    assert stopped["text"] == "Hello there. How are you?"
    server.handle('{"type":"start"}')
    assert server.language == "ja" and server.session.engine is not english

    def broken():
        raise FileNotFoundError("無い")

    server = Server(Idle(), io.StringIO(), wall_clock=False, store_factory=lambda: None, english_loader=broken)
    server.handle('{"type":"start","language":"en"}')
    assert server.language == "ja" and '"error"' in server.out.getvalue()


def test_remote_refuses_plain_http_outside_this_mac():
    from haas2me.remote import Remote

    with pytest.raises(ValueError):
        Remote("lm", "http://example.com/v1", "some-model").ask("文", "指示", key="secret")
    with pytest.raises(ValueError):
        Remote("lm", "file:///etc/passwd", "some-model").ask("文", "指示")
