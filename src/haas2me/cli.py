"""コマンド `haas2me`。

haas2me live                     マイクでライブ認識（Ctrl-Cで終了）
haas2me live --simulate a.wav    ファイルをマイクの代わりに流す
haas2me file a.wav b.flac        ファイルをまとめて認識
haas2me words                    登録語と、ブーストに使うトークン列を表示
haas2me serve                    アプリ本体の子プロセスとして動く（標準入出力で1行1JSON）
"""

from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
import unicodedata
from pathlib import Path

from haas2me.screen import ScreenWords
from haas2me.engine import DEFAULT_MODEL, DEFAULT_VOCAB, HOME, Engine, load_vocabulary


def _width(text: str) -> int:
    return sum(2 if unicodedata.east_asian_width(c) in "WFA" else 1 for c in text)


def _tail(text: str, width: int) -> str:
    """端末1行に収まるよう、長ければ末尾側だけ残す。"""
    if _width(text) <= width:
        return text
    out, used = [], 1
    for c in reversed(text):
        w = 2 if unicodedata.east_asian_width(c) in "WFA" else 1
        if used + w > width:
            break
        out.append(c)
        used += w
    return "…" + "".join(reversed(out))


def _add_common(p: argparse.ArgumentParser) -> None:
    p.add_argument("--model", type=Path, default=DEFAULT_MODEL, help="変換済みMLXモデルのフォルダ")
    p.add_argument("--vocab", type=Path, default=DEFAULT_VOCAB, help="語彙ファイル（既定: vocab.txt）")
    p.add_argument("--words", nargs="*", default=[], help='追加の登録語 "表記=読み,読み"')
    p.add_argument("--alpha", type=float, default=2.0, help="ブーストの強さ（既定2）")
    p.add_argument("--no-vocab", action="store_true", help="語彙を使わない")


def _engine(args: argparse.Namespace) -> Engine:
    vocabulary = None if args.no_vocab else load_vocabulary(args.vocab, args.words, alpha=args.alpha)
    engine = Engine(args.model, vocabulary)
    engine.warm_up()
    return engine


def _cmd_live(args: argparse.Namespace) -> int:
    from haas_ja_local import load_audio

    from haas2me import live
    from haas2me.store import Store

    engine = _engine(args)
    store = None if args.no_save else Store(source="simulate" if args.simulate else "mic")
    tty = sys.stdout.isatty()
    texts: list[str] = []

    def on_pending(text: str, seconds: float) -> None:
        if not tty:
            return
        cols = shutil.get_terminal_size().columns
        line = _tail(text, cols - 1) if text else ""
        sys.stdout.write("\r\x1b[2K" + (f"\x1b[2m{line}\x1b[0m" if line else ""))
        sys.stdout.flush()

    def on_settled(s: live.Settled) -> None:
        texts.append(s.reading.text)
        if store is not None:
            store.save(s.audio, s.reading, start_seconds=s.start_seconds)
        mark = ""
        if args.verbose and s.reading.plain != s.reading.text:
            mark = f"   \x1b[2m← 語彙なし: {s.reading.plain}\x1b[0m" if tty else f"\t(語彙なし: {s.reading.plain})"
        print(f"{s.reading.text}{mark}", flush=True)

    if args.simulate:
        audio = load_audio(args.simulate)
        frames = live.file_frames(audio, realtime=not args.fast)
        wall_clock = not args.fast
    else:
        frames = live.mic_frames(args.device)
        wall_clock = True
        print("話してください（Ctrl-Cで終了）", file=sys.stderr)
    live.run(engine, frames, on_pending=on_pending, on_settled=on_settled, wall_clock=wall_clock)

    if args.copy and texts:
        subprocess.run(["pbcopy"], input="".join(texts).encode("utf-8"), check=False)
        print("（クリップボードにコピーしました）", file=sys.stderr)
    if store is not None and store.count:
        print(f"（{store.count}フレーズを {store.data_dir} に保存）", file=sys.stderr)
    return 0


def _cmd_file(args: argparse.Namespace) -> int:
    from haas_ja_local import load_audio

    engine = _engine(args)
    for path in args.audio:
        audio = load_audio(path)
        r = engine.read(audio)
        prefix = f"{path}\t" if len(args.audio) > 1 else ""
        print(f"{prefix}{r.text}")
        if args.verbose:
            seconds = len(audio) / 16000
            print(f"  語彙なし: {r.plain}", file=sys.stderr)
            print(f"  ブースト: {r.boosted}", file=sys.stderr)
            print(f"  {seconds:.1f}秒の音声を{r.seconds:.2f}秒で認識（{seconds / r.seconds:.0f}倍速）", file=sys.stderr)
    return 0


def _cmd_serve(args: argparse.Namespace) -> int:
    import os

    from haas2me.serve import Server
    from haas2me.store import Store

    # 標準出力はJSON専用にする。ライブラリが何か書いても混ざらないよう、元の出力先を取っておいて
    # ファイル記述子1を標準エラーへ向ける
    out = os.fdopen(os.dup(1), "w", encoding="utf-8")
    os.dup2(2, 1)
    vocabulary = None if args.no_vocab else load_vocabulary(args.vocab, args.words, alpha=args.alpha)
    engine = Engine(args.model, vocabulary)
    engine.warm_up()
    from haas2me.polish import load_commands
    from haas2me.remote import load_remotes

    polisher = None

    def load_config():
        names: dict[str, str] = {}
        commands, keyword = load_commands(args.commands, names)
        remotes = load_remotes(args.models)
        routes = {t: remotes[n] for t, n in names.items() if n in remotes}
        for n in sorted({n for n in names.values() if n not in remotes}):
            print(f"haas2me: commands.txt の @{n} が {args.models} にありません（手元のLLMで実行します）", file=sys.stderr)
        for r in {r.name: r for r in routes.values()}.values():
            where = "このMacの中" if r.local else "外部（話した内容の文字が外へ出ます）"
            print(f"haas2me: 別のLLM {r.name} = {r.url} {r.model}［{where}］", file=sys.stderr)
        return commands, keyword, routes

    commands, keyword, routes = load_config()
    if not args.no_llm:
        from haas2me.polish import Polisher, llm_for

        if args.llm is None:
            args.llm = llm_for(args.tier)
        print(f"haas2me: 整え用LLM = {args.llm.name}", file=sys.stderr)

        if (args.llm / "config.json").is_file():
            polisher = Polisher(args.llm)
            polisher.warm_up()
        else:
            print(f"haas2me: LLMがありません: {args.llm}（整えずに動かします）", file=sys.stderr)
    def load_llm(tier: str):
        """設定画面でモデルを選び直したとき: その段階のLLMを読み込む。"""
        from haas2me.polish import Polisher, llm_for

        path = llm_for(tier)
        print(f"haas2me: 整え用LLM = {path.name}", file=sys.stderr)
        if not (path / "config.json").is_file():
            print(f"haas2me: LLMがありません: {path.name}（整えずに動かします）", file=sys.stderr)
            return None
        loaded = Polisher(path)
        loaded.warm_up()
        return loaded

    from haas2me.timing import Estimator

    server = Server(
        engine,
        out,
        store_factory=(lambda: None) if args.no_save else (lambda: Store(source="app")),
        vocab_path=None if args.no_vocab else args.vocab,
        extra_words=args.words,
        alpha=args.alpha,
        polisher=polisher,
        style=args.style,
        commands=commands,
        keyword=keyword,
        routes=routes,
        config_loader=load_config,
        llm_loader=None if args.no_llm else load_llm,
        estimator=Estimator(HOME / "data" / "sessions.jsonl"),
        screen=ScreenWords(HOME / "screen_words.txt"),
        data_dir=None if args.no_save else HOME / "data",
        english_loader=_english,
    )
    server.run(sys.stdin)
    return 0


def _cmd_words(args: argparse.Namespace) -> int:
    from haas_ja_local.tokenizer import Tokenizer

    from haas2me.boost import word_forms

    vocabulary = load_vocabulary(args.vocab, args.words, alpha=args.alpha)
    if not vocabulary:
        print(f"登録語なし（{args.vocab} に「表記=読み」を1行ずつ書く）")
        return 0
    tokenizer = Tokenizer(args.model / "tokenizer.model")
    for text, readings in vocabulary.words.items():
        print(f"{text}" + (f" = {', '.join(readings)}" if readings else ""))
    print("\nブーストするつづりとトークン列:")
    for spelling in vocabulary.spellings:
        for ids in word_forms(tokenizer, spelling):
            print(f"  {spelling}\t{' '.join(tokenizer.pieces(ids))}")
    return 0


def _english():
    from haas2me.english import EnglishEngine

    return EnglishEngine()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="haas2me", description="Haas-ja-v1.0 をMacでローカルに動かす音声入力")
    commands = parser.add_subparsers(dest="command", required=True)

    p = commands.add_parser("live", help="マイクでライブ認識")
    _add_common(p)
    p.add_argument("--device", help="入力デバイス（番号か名前。既定はシステムの既定入力）")
    p.add_argument("--simulate", type=Path, help="この音声ファイルをマイクの代わりに流す")
    p.add_argument("--fast", action="store_true", help="--simulate を実時間で待たずに流す")
    p.add_argument("--no-save", action="store_true", help="録音と結果を data/ に保存しない")
    p.add_argument("--copy", action="store_true", help="終了時に全文をクリップボードへコピー")
    p.add_argument("-v", "--verbose", action="store_true", help="語彙で変わった所は語彙なしの結果も表示")
    p.set_defaults(func=_cmd_live)

    p = commands.add_parser("file", help="音声ファイルを認識")
    _add_common(p)
    p.add_argument("audio", type=Path, nargs="+")
    p.add_argument("-v", "--verbose", action="store_true", help="語彙なし・ブーストありの結果と速度も表示")
    p.set_defaults(func=_cmd_file)

    p = commands.add_parser("words", help="登録語を表示")
    _add_common(p)
    p.set_defaults(func=_cmd_words)

    p = commands.add_parser("serve", help="アプリ本体の子プロセスとして動く（標準入出力で1行1JSON）")
    _add_common(p)
    p.add_argument("--no-save", action="store_true", help="録音と結果を data/ に保存しない")
    p.add_argument("--llm", type=Path, default=None, help="後処理用LLM（MLX形式のフォルダ。既定はこのMacのメモリに合う段階）")
    p.add_argument("--tier", choices=["auto", "ume", "take", "matsu"], default="auto", help="整え用LLMの段階（既定: このMacのメモリに合わせる）")
    p.add_argument("--no-llm", action="store_true", help="LLMでの後処理をしない")
    p.add_argument("--style", choices=["punct", "clean"], default="punct", help="整え方: punct=句読点だけ（既定）、clean=言いよどみも整理")
    p.add_argument("--commands", type=Path, default=HOME / "commands.txt", help="声のコマンドのファイル")
    p.add_argument("--models", type=Path, default=HOME / "models.txt", help="指示を実行させる別のLLMのファイル")
    p.set_defaults(func=_cmd_serve)

    args = parser.parse_args(argv)
    if not (args.model / "model.safetensors").is_file():
        print(f"haas2me: モデルがありません: {args.model}（READMEの「セットアップ」を参照）", file=sys.stderr)
        return 1
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
