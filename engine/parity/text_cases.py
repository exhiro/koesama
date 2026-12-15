"""Python のエンジンの文字の処理（整えの規則、語彙、画面の語）に、記録の文章を通して答えを作る。
Swift のエンジンの `kotodama-engine parity-text <答え>` が同じ答えになるかを比べる。

  .venv/bin/python -I engine/parity/text_cases.py <答えの置き場.json>

記録（data/）の文章を使うので、答えのファイルはリポジトリの外に置く。
"""
import json, random, sys
from pathlib import Path

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / "src"))
from haas2me import polish, screen  # noqa: E402
from haas2me.boost import guarded  # noqa: E402
from haas2me.engine import load_vocabulary  # noqa: E402
from haas2me._vendor.vocabulary import Vocabulary, spellings  # noqa: E402

rows = [json.loads(l) for l in (root / "data/sessions.jsonl").read_text(encoding="utf-8").splitlines() if l.strip()]
logs = [json.loads(l) for l in (root / "data/log.jsonl").read_text(encoding="utf-8").splitlines() if l.strip()]
rng = random.Random(7)
texts = list(dict.fromkeys(t for r in rows for t in (r.get("raw"), r.get("text")) if isinstance(t, str) and t))
pairs = [(r["raw"], r["text"]) for r in rows if r.get("mode") == "polish" and r.get("raw") and r.get("text")]
extra = ["", "五変換", "5変換", "誤変換", "3人", "1位", "2本", "10年", "鬼滅の刃", "スイフト", "１２３４５", "ＡＢＣ　ｄｅｆ", "😀絵文字", "\t改\n行",
         "Σίσυφος", "İstanbul", "ﬀ", "ﾊﾝｶｸ", "a.b", "e-mail", "OpenAI GPT", "デプロ", "デベオッパー"]
texts += extra

vocab = load_vocabulary(root / "vocab.txt")
cases = {"reading": [], "tokens": [], "merge": [], "digits": [], "split": [], "screen_terms": [], "corrections": [],
         "kanji": [], "replace": [], "vocab_format": [], "guarded": [], "spellings": []}
for t in texts:
    cases["reading"].append([t, polish.reading(t)])
    toks = polish._tokenizer.tokenize(t)
    cases["tokens"].append([t, [[m.surface(), m.reading_form(), list(m.part_of_speech()), m.is_oov()] for m in toks]])
    cases["digits"].append([t, polish.fix_digit_words(t)])
    cases["vocab_format"].append([t, vocab.format(t), [list(x) for x in vocab.find(t)]])
for a, b in pairs:
    cases["merge"].append([a, b, polish.merge_punctuation(a, b, fix_words=True), polish.merge_punctuation(a, b, fix_words=False)])
    cases["guarded"].append([a, b, guarded(a, b, vocab)])
# 声のコマンド
commands, keyword = polish.load_commands(root / "commands.txt")
for t in texts + [c + "英語にして" for c in texts[:50]] + [t + "ジャービス、要約して" for t in texts[:50]]:
    body, instruction = polish.split_command(t, commands, keyword)
    parts = polish.split_keyword(t, keyword)
    cases["split"].append([t, body, instruction, list(parts) if parts else None])
# 画面の語: 記録の文章を画面の文字の代わりにする。英字の多い文章と、入力した文章の組
screens = [r.get("target") or "" for r in rows if r.get("target")] + texts
for s in screens[:400]:
    cases["screen_terms"].append([s, screen.screen_terms(s)])
typed_screens = []
for raw, text in pairs[:300]:
    typed_screens.append((raw, text))  # raw を入力して、text に直したことにする
# 変化が起きる組も作る: カタカナ語を英字やカタカナに直したことにする／名詞をひらがなで入力して漢字に直したことにする
import re as _re
for t in texts[:800]:
    m = _re.search(r"[ァ-ヺ][ァ-ヺー]{2,}", t)
    if m:
        for new in ("OpenWhispr", "Claude Code", "オープンウィスパー", "GPT4"):
            typed_screens.append((t, "メモ\n" + t[: m.start()] + new + t[m.end():] + "\n送信"))
    for w in polish._tokenizer.tokenize(t):
        if w.part_of_speech()[0] == "名詞" and any(polish._is_kanji(c) for c in w.surface()) and 2 <= len(w.surface()) <= 4:
            hira = "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in w.reading_form())
            at = t.find(w.surface())
            typed_screens.append((t[:at] + hira + t[at + len(w.surface()):], t))
            break
vocab_word = next(iter(vocab.words), "言霊")
for a, b in pairs[:600]:
    if len(a) > 6:
        k = rng.randrange(1, len(a) - 3)
        cases["guarded"].append([a, a[:k] + vocab_word + a[k + 2 :], guarded(a, a[:k] + vocab_word + a[k + 2 :], vocab)])
        cases["guarded"].append([a, a[:k] + "x" + a[k + 1 :] + vocab_word, guarded(a, a[:k] + "x" + a[k + 1 :] + vocab_word, vocab)])
for typed, shown in typed_screens:
    cases["corrections"].append([typed, shown, [list(x) for x in screen.corrections(typed, shown)]])
    cases["kanji"].append([typed, shown, screen.kanji_corrections(typed, shown)])
readings = {"Claude": "クロード", "OpenWhispr": "オープンウィスパー/オープンミスパー", "Swift": "スイフト", "GitHub": "ギットハブ", "Kotodama": "コトダマ"}
for t in texts:
    used = set()
    cases["replace"].append([t, screen.replace_heard(t, readings, used), sorted(used)])
for text, rs in list(vocab.words.items()) + [("Haas", ("ハース", "はーす")), ("Third Intelligence", ("サードインテリジェンス",)), ("ＡＩモデル", ())]:
    cases["spellings"].append([text, list(rs), spellings(text, rs)])
cases["commands"] = [list(commands.items()), list(keyword)]
cases["vocab_entries"] = [l.split("#", 1)[0].strip() for l in (root / "vocab.txt").read_text(encoding="utf-8").splitlines() if l.split("#", 1)[0].strip()] if (root / "vocab.txt").exists() else []
cases["readings"] = list(readings.items())
Path(sys.argv[1]).write_text(json.dumps(cases, ensure_ascii=False), encoding="utf-8")
print({k: len(v) for k, v in cases.items()})
