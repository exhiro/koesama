"""録音ログ: フレーズごとに音声（FLAC）と認識結果を data/ に貯める。

data/audio/2026-11-26/153012_001.flac
data/log.jsonl   1行=1フレーズ。corrected は後から手で直した文字列を入れる欄（最初は null）
"""

from __future__ import annotations

import json
import shutil
from datetime import datetime, timedelta
from pathlib import Path

import numpy as np
import soundfile as sf

from haas2me.engine import HOME, SAMPLE_RATE, Reading

DATA_DIR = HOME / "data"


class Store:
    def __init__(self, data_dir: Path = DATA_DIR, *, source: str = "mic") -> None:
        self.data_dir = data_dir
        self.source = source
        now = datetime.now()
        self.session = now.strftime("%Y-%m-%d_%H%M%S")
        self.audio_dir = data_dir / "audio" / now.strftime("%Y-%m-%d")
        self.count = 0

    def save(self, audio: np.ndarray, reading: Reading, *, start_seconds: float, polished: str | None = None) -> Path:
        self.count += 1
        self.audio_dir.mkdir(parents=True, exist_ok=True)
        name = f"{self.session.split('_')[1]}_{self.count:03d}.flac"
        path = self.audio_dir / name
        sf.write(path, audio, SAMPLE_RATE, subtype="PCM_16")
        record = {
            "id": f"{self.session}_{self.count:03d}",
            "time": datetime.now().isoformat(timespec="seconds"),
            "source": self.source,
            "audio": str(path.relative_to(self.data_dir)),
            "start": round(start_seconds, 2),
            "seconds": round(len(audio) / SAMPLE_RATE, 2),
            "text": reading.text,
            "plain": reading.plain,
            "boosted": reading.boosted,
            "polished": polished,
            "corrected": None,
        }
        with (self.data_dir / "log.jsonl").open("a", encoding="utf-8") as f:
            f.write(json.dumps(record, ensure_ascii=False) + "\n")
        return path

    def save_full(self, audio: np.ndarray, *, threshold: float) -> dict:
        """録音1回分の音声をまるごと保存する（キーを押してから離すまで。区切りで捨てた部分も含む）。"""
        self.audio_dir.mkdir(parents=True, exist_ok=True)
        path = self.audio_dir / f"{self.session.split('_')[1]}_full.flac"
        sf.write(path, audio, SAMPLE_RATE, subtype="PCM_16")
        return {
            "path": str(path.relative_to(self.data_dir)),
            "seconds": round(len(audio) / SAMPLE_RATE, 2),
            "silence_rms": round(threshold, 4),
        }


def save_session(
    store: Store,
    *,
    raw: str,
    text: str,
    mode: str,
    instruction: str | None,
    style: str,
    audio: dict | None = None,
    target: str | None = None,
    timing: dict | None = None,
    llm: str | None = None,
    screen_words: int | None = None,
    language: str = "ja",
) -> None:
    """録音1回分の最終結果を data/sessions.jsonl に足す。raw は認識した全文、text は入力欄に入れた文章。"""
    record = {
        "session": store.session,
        "time": datetime.now().isoformat(timespec="seconds"),
        "phrases": store.count,
        "raw": raw,
        "text": text,
        "mode": mode,
        "style": style,
        "instruction": instruction,
        "target": target,
        "full_audio": audio,
        "timing": timing,  # 終わりの処理ごとの {"chars": 字数, "seconds": 実際の秒, "estimate": 見積もりの秒}
        "corrected": None,
        # どの設定で作った結果か（後から「この日から設定を変えた」を追えるように）
        "llm": llm,
        "screen_words": screen_words,
        "language": language,
        "version": VERSION,
    }
    store.data_dir.mkdir(parents=True, exist_ok=True)
    write_guide(store.data_dir)
    with (store.data_dir / "sessions.jsonl").open("a", encoding="utf-8") as f:
        f.write(json.dumps(record, ensure_ascii=False) + "\n")


LOGS = ("log.jsonl", "sessions.jsonl")

try:
    from importlib.metadata import version as _version

    VERSION = _version("haas2me")
except Exception:  # パッケージとして入っていない動かし方
    VERSION = None

GUIDE = """# このフォルダについて

Kotodama（音声入力アプリ）が、設定の「開発者向け」→「録音と認識結果を保存する」がオンの間に保存した記録です。
この Mac の外へは送っていません。消したいときは、設定の「今すぐ全部消す」か、このフォルダを消してください。
自分で、または AI に読ませて、「設定を変える前と後でどう変わったか」「どんな聞き違いが多いか」を調べるのに使えます。

## 中身

- `audio/2026-12-01/` … その日の音声（FLAC、16kHz、モノラル）
  - `093012_001.flac` … 9時30分12秒に始めた録音の、1つ目のフレーズ（無音で区切った1区間）
  - `093012_full.flac` … その録音のまるごと（キーを押してから離すまで）
- `sessions.jsonl` … 1行が録音1回（JSON）
- `log.jsonl` … 1行がフレーズ1つ（JSON）

## sessions.jsonl の項目（録音1回）

| 項目 | 中身 |
|---|---|
| `session` | 録音の名前（`2026-12-01_093012`）。`log.jsonl` の `id` の先頭と同じ |
| `time` | 終わった日時 |
| `phrases` | フレーズの数 |
| `raw` | 音声認識がそのまま出した全文（句読点なし、整える前） |
| `text` | 入力欄に入れた文章（整えた後。指示を実行したときはその結果） |
| `mode` | `raw`（整えていない）/ `polish`（整えた）/ `command`（合言葉や数字キーの指示を実行）/ `instruct`（話した言葉を指示として実行） |
| `style` | 整え方（`punct` は句読点と明らかな誤りだけ） |
| `instruction` | 実行した指示（無ければ null） |
| `target` | 指示の対象にした、もとの文章（無ければ null） |
| `full_audio` | まるごとの音声: `path`（このフォルダからの場所）、`seconds`（長さ）、`silence_rms`（無音と見なした大きさ） |
| `timing` | 終わりの処理にかかった時間。`whole` は全文の整え直し。`chars` 字数、`seconds` 実際の秒、`estimate` 見積もり |
| `llm` | 整えに使ったモデルの名前（例 `gemma-4-12B-it-4bit`。設定の 梅・竹・松 のどれか） |
| `language` | 聞いた言語（`ja` / `en`。英語は整えを通さないので `mode` は `raw`） |
| `screen_words` | その録音で、画面から拾って使える状態だった言葉の数（画面の語がオフなら 0） |
| `version` | アプリの版 |
| `corrected` | 正しい文章を後から手で書き込むための欄（アプリは書かない。最初は null） |

古い行には `llm`、`screen_words`、`language`、`version` がありません（2026-12-01 に足した項目）。

## log.jsonl の項目（フレーズ1つ）

| 項目 | 中身 |
|---|---|
| `id` | `2026-12-01_093012_001`（録音の名前＋フレーズの番号） |
| `time` | 確定した日時 |
| `source` | `app`（アプリから）/ `mic`・`simulate`（開発用のコマンドから） |
| `audio` | そのフレーズの音声の場所 |
| `start` / `seconds` | 録音の中での始まりの秒／長さ |
| `text` | 音声認識の結果（単語帳の置き換えをした後） |
| `plain` | 単語帳を使わなかったときの結果 |
| `boosted` | 単語帳の語を聞き取りやすくした結果（置き換えの前） |
| `polished` | 整えた後の文章 |
| `corrected` | 正しい文章を後から手で書き込むための欄（最初は null） |

## 調べ方の例

- 設定を変えた前後を比べる: `sessions.jsonl` を `time` で分け、`llm` や `version` ごとに `raw` と `text` の違いを見る
- モデルを比べる: `raw` を別のモデルで整え直して、`text` と比べる（音声認識は同じなので、音声を流し直す必要はない）
- 聞き違いを探す: `raw` の中の、文として通らない言葉を拾う。正しい文章を `corrected` に書いておくと、後で正解として使える
"""


def write_guide(data_dir: Path = DATA_DIR) -> None:
    """保存先のフォルダに、中身の説明（README.md）を置く。内容が変わっていれば書き直す。"""
    path = data_dir / "README.md"
    if not path.is_file() or path.read_text(encoding="utf-8") != GUIDE:
        data_dir.mkdir(parents=True, exist_ok=True)
        path.write_text(GUIDE, encoding="utf-8")


def prune(days: int, data_dir: Path = DATA_DIR, *, now: datetime | None = None) -> int:
    """days 日より前の録音と認識結果を消す。戻り値は消した音声フォルダと記録の行の数。days が 0 以下なら何もしない。"""
    if days <= 0:
        return 0
    cutoff = (now or datetime.now()) - timedelta(days=days)
    removed = 0
    audio = data_dir / "audio"
    if audio.is_dir():
        for folder in audio.iterdir():  # フォルダの名前は 2026-11-26
            try:
                old = datetime.strptime(folder.name, "%Y-%m-%d").date() < cutoff.date()
            except ValueError:
                continue  # 知らない名前のものは触らない
            if old and folder.is_dir():
                shutil.rmtree(folder)
                removed += 1
    limit = cutoff.isoformat(timespec="seconds")
    for name in LOGS:
        path = data_dir / name
        if not path.is_file():
            continue
        lines = path.read_text(encoding="utf-8").splitlines()
        kept = []
        for line in lines:
            try:
                time = json.loads(line).get("time", "")
            except (json.JSONDecodeError, AttributeError):
                time = ""
            if not time or time >= limit:  # 日時が読めない行は残す
                kept.append(line)
        if len(kept) != len(lines):
            removed += len(lines) - len(kept)
            temporary = path.with_suffix(".tmp")
            temporary.write_text("".join(line + "\n" for line in kept), encoding="utf-8")
            temporary.replace(path)
    return removed


def wipe(data_dir: Path = DATA_DIR) -> None:
    """録音と認識結果をすべて消す（設定の「今すぐ全部消す」）。"""
    shutil.rmtree(data_dir / "audio", ignore_errors=True)
    for name in LOGS:
        (data_dir / name).unlink(missing_ok=True)
