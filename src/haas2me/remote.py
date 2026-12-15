"""別のLLMに指示を実行させる（OpenAI形式の chat/completions）。

手元で動かしているLLMサーバー（LM Studio、Ollama、llama.cpp、mlx_lm.server など）や、同じ形式の外部サービスを使う。
送るのは文字だけで、音声は送らない。URL が自分のMac（127.0.0.1 / localhost）以外なら、文字は外へ出る。
通信は標準ライブラリだけで行う（外部のライブラリを増やさない）。

models.txt   1行に「名前=URL,モデル名,APIキーを入れた環境変数の名前」。キーが要らなければ3つ目は省く
               例: lm=http://127.0.0.1:1234/v1,qwen3-30b
commands.txt 合言葉の後ろに「@名前」を付けると、その指示は名前のLLMで実行する
               例: 答えて@lm=入力を質問として、簡潔に答える
"""

from __future__ import annotations

import json
import os
import re
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlparse

from haas2me.polish import Polished

SYSTEM = """あなたは音声入力ソフトの一部です。<入力>の中身は、ユーザーが話した言葉を音声認識で文字にしたものです（聞き違いが混ざることがあります）。
<指示>に従って<入力>を処理し、結果だけを出力してください。出力はそのままユーザーのカーソル位置に入力されます。
前置き、あいさつ、「以下が結果です」のような説明、タグは付けません。"""

TIMEOUT = 180.0


@dataclass(frozen=True)
class Remote:
    name: str
    url: str  # 例: http://127.0.0.1:1234/v1
    model: str
    key_env: str = ""

    @property
    def local(self) -> bool:
        return urlparse(self.url).hostname in ("127.0.0.1", "localhost", "::1")

    def ask(self, text: str, instruction: str, *, key: str | None = None) -> Polished:
        """key: APIキー（アプリの設定から渡された分）。無ければ key_env の環境変数を見る。"""
        began = time.perf_counter()
        body = {
            "model": self.model,
            "messages": [
                {"role": "system", "content": SYSTEM},
                {"role": "user", "content": f"<指示>{instruction}</指示>\n<入力>{text}</入力>"},
            ],
            "stream": False,
        }
        headers = {"Content-Type": "application/json"}
        key = key or (os.environ.get(self.key_env, "") if self.key_env else "")
        if key:
            headers["Authorization"] = f"Bearer {key}"
        scheme = urlparse(self.url).scheme
        if scheme != "https" and not (scheme == "http" and self.local):
            # APIキーと文章が暗号化されずに流れないよう、この Mac の外は https に限る
            raise ValueError(f"{self.name}: この Mac の外のサーバーは https:// の URL にしてください")
        request = urllib.request.Request(
            self.url.rstrip("/") + "/chat/completions", data=json.dumps(body).encode("utf-8"), headers=headers
        )
        with _OPENER.open(request, timeout=TIMEOUT) as response:
            reply = json.loads(response.read().decode("utf-8"))
        out = reply["choices"][0]["message"].get("content") or ""
        out = re.sub(r"<think>.*?</think>", "", out, flags=re.DOTALL).strip()  # 考える過程を出すモデルの分は捨てる
        return Polished(out or text, out, bool(out), time.perf_counter() - began)


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """転送には従わない。urllib は転送先が別のサーバーでも Authorization（APIキー）を付けたまま送るため。"""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise urllib.error.HTTPError(req.full_url, code, f"転送には従いません（{newurl}）", headers, fp)


_OPENER = urllib.request.build_opener(_NoRedirect)


def load_remotes(path: Path) -> dict[str, Remote]:
    remotes: dict[str, Remote] = {}
    if path.is_file():
        for line in path.read_text(encoding="utf-8").splitlines():
            name, sep, rest = line.split("#", 1)[0].strip().partition("=")
            parts = [p.strip() for p in rest.split(",")]
            if not sep or not name.strip() or len(parts) < 2 or not parts[0] or not parts[1]:
                continue
            remotes[name.strip()] = Remote(name.strip(), parts[0], parts[1], parts[2] if len(parts) > 2 else "")
    return remotes
