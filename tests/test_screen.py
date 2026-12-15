from haas2me.polish import reading
from haas2me.screen import ScreenWords, corrections, kanji_corrections, replace_heard, screen_terms


class FakeLLM:
    """読みを聞かれたら、決めた答えを返す。聞かれた語を覚えておく。"""

    def __init__(self, answers):
        self.answers, self.asked = answers, []

    def _generate(self, system, user, max_tokens):
        term = user.removeprefix("<語>").removesuffix("</語>")
        self.asked.append(term)
        return self.answers.get(term, "")


def test_screen_terms_takes_capitalized_latin_words():
    terms = screen_terms("OpenWhispr は MIT ライセンス。Aqua Voice と the model, polish.py を見た。OpenWhispr のコード")
    assert terms[0] == "OpenWhispr"
    assert "Aqua Voice" in terms and "MIT" in terms
    assert "the" not in terms and "model" not in terms and "polish" not in terms


def test_replace_heard():
    if reading("") is None:
        return
    readings = {"OpenWhispr": "オープンウィスパー", "Aqua Voice": "アクアボイス", "Claude": "クロード", "Scrawl": "スクロール"}
    assert replace_heard("オープンミスパーは参考になる", readings) == "OpenWhisprは参考になる"
    assert replace_heard("アクアブイズはいいらしい", readings) == "Aqua Voiceはいいらしい"
    assert replace_heard("クロードに入力する", readings) == "Claudeに入力する"
    # 読みが遠い語、辞書の普通名詞は触らない
    assert replace_heard("スクライブとか", readings) == "スクライブとか"
    assert replace_heard("コードを書くモデル", readings) == "コードを書くモデル"
    assert replace_heard("何も無い", {}) == "何も無い"


def test_screen_terms_skips_ids_addresses_and_random_strings():
    text = "user: JohnDoe42 john_doe@Example.com token=AbCdEfGh sk-XyZwQrTp GPLv3 Config.swift XkQzRtPwLmNb ID:Tanaka Taro_K https://Github.com/Foo"
    assert screen_terms(text) == []
    assert screen_terms("Claude と MacBook Pro、iPhone") == ["Claude", "MacBook Pro", "iPhone"]


def test_screen_words_keeps_readings_in_memory_and_saves_only_used_words(tmp_path):
    if reading("") is None:
        return
    path = tmp_path / "screen_words.txt"
    words = ScreenWords(path)
    words.see("OpenWhispr と Aqua Voice の話")
    assert words.fix("オープンミスパー") == "オープンミスパー"  # 読みをまだ知らない間は何もしない
    llm = FakeLLM({"OpenWhispr": "オープンウィスパー", "Aqua Voice": "アクア・ボイス"})
    assert words.learn_one(llm) and len(llm.asked) == 1  # 1回に1語だけ
    assert words.learn_one(llm) and not words.learn_one(llm)
    assert not path.exists()  # 読みを覚えただけでは、ファイルに残さない
    assert words.fix("オープンミスパーは参考になる") == "OpenWhisprは参考になる"
    # 残るのは、実際に話して置き換えた語だけ。画面の文字そのものも、話していない語も残さない
    saved = path.read_text(encoding="utf-8")
    assert "OpenWhispr=オープンウィスパー," in saved and "Aqua" not in saved and "の話" not in saved
    # 残した語は、次に起動したとき聞き直さない。残していない語は聞き直す
    again, llm2 = ScreenWords(path), FakeLLM({"Aqua Voice": "アクアボイス"})
    again.see("OpenWhispr と Aqua Voice")
    assert again.fix("オープンミスパー") == "OpenWhispr"
    assert again.learn_one(llm2) and llm2.asked == ["Aqua Voice"]
    # 話したことのある語は、画面に出ていなくても使う。話していない語（読みを覚えただけ）は、画面に無ければ使わない
    again.see("別の画面")
    assert again.fix("オープンミスパー") == "OpenWhispr"
    assert again.fix("アクアボイス") == "アクアボイス"


def test_screen_words_blocked_term_is_not_used_or_relearned(tmp_path):
    if reading("") is None:
        return
    path = tmp_path / "screen_words.txt"
    path.write_text("!Claude\nGemma=ジェマ,2026-12-01\n", encoding="utf-8")
    words, llm = ScreenWords(path), FakeLLM({"Claude": "クロード"})
    words.see("Claude と Gemma")
    assert not words.learn_one(llm) and llm.asked == []
    assert words.fix("クロードとジェマ") == "クロードとGemma"
    assert "!Claude" in path.read_text(encoding="utf-8")


def test_screen_words_expire_and_forget(tmp_path):
    import datetime

    if reading("") is None:
        return
    path = tmp_path / "screen_words.txt"
    path.write_text("保持=30\nGemma=ジェマ,2026-10-01\nClaude=クロード,2026-11-20\n", encoding="utf-8")
    words = ScreenWords(path, today=lambda: datetime.date(2026, 12, 1))
    assert list(words.kept) == ["Claude"]  # 30日より前に使ったきりの語は消える
    assert "Gemma" not in path.read_text(encoding="utf-8")
    path.write_text("保持=0\nGemma=ジェマ,2020-01-01\n", encoding="utf-8")
    words.load()
    assert list(words.kept) == ["Gemma"]  # 0 は消さない
    words.see("Gemma")
    words.forget()
    assert not path.exists() and words.readings == {} and words.current == []


def test_spoken_words_are_used_even_when_not_on_screen(tmp_path):
    from haas2me.screen import ScreenWords

    path = tmp_path / "s.txt"
    path.write_text("OpenWhispr=オープンウィスパー,2026-12-01\n!Ghostty\n", encoding="utf-8")
    words = ScreenWords(path)
    assert words.current == []  # 画面には何も無い
    assert words.fix("オープンウィスパを試した") == "OpenWhisprを試した"
    # 前の言葉の伸ばし（さー）は、カタカナ語に含めない
    assert words.fix("というかさーオープンミスパーとか") == "というかさーOpenWhisprとか"
    assert words.fix("モデルを替える") == "モデルを替える"


def test_corrections_finds_words_the_user_fixed():
    typed = "今日はオープンミスパーを試してみました。"
    assert corrections(typed, "メモ\n今日はOpenWhisprを試してみました。\n送信") == [("オープンミスパー", "OpenWhispr")]
    assert corrections(typed, "今日はオープンウィスパーを試してみました。") == [("オープンミスパー", "オープンウィスパー")]
    assert corrections(typed, "前の文。" + typed) == []  # 直していない
    assert corrections(typed, "まったく別の画面") == []
    # 言葉でないもの（数字入り、長い書き換え、漢字）は拾わない
    assert corrections(typed, "今日はGPT4を試してみました。") == []
    assert corrections(typed, "今日は新しい道具を試してみました。") == []
    # 文章の端の語は、行の端にあるものだけ
    assert corrections("コトダマを使っています", "題\nKotodamaを使っています") == [("コトダマ", "Kotodama")]
    assert corrections("コトダマを使っています", "題XKotodamaを使っています") == []


def test_screen_words_learn_from_user_fixes(tmp_path):
    if reading("") is None:
        return
    path = tmp_path / "screen_words.txt"
    words = ScreenWords(path)
    llm = FakeLLM({"OpenWhispr": "オープンウィスパー", "Kotodama": "コトダマ", "Obsidian": "オブシディアン"})
    typed = ["今日はオープンミスパーを試してみました。", "それからオープンミシュパを開いたんですよ。", "あとでスクライブを見ておきます。"]
    screen = "今日はOpenWhisprを試してみました。\nそれからOpenWhisprを開いたんですよ。\nあとでKotodamaを見ておきます。"
    words.notice(typed, screen)
    assert words.waiting and not path.exists()  # 拾っただけでは残さない
    while words.learn_one(llm):
        pass
    saved = path.read_text(encoding="utf-8")
    # 読みが近い直しは覚える。少し遠い聞こえ方は、その形も並べて残す。読みが遠い直し（書き換え）は覚えない
    assert "OpenWhispr=オープンウィスパー/オープンミシュパ," in saved and "Kotodama" not in saved
    again = ScreenWords(path)
    assert again.fix("オープンミスパーとオープンミシュパ") == "OpenWhisprとOpenWhispr"
    # 消した語は、直しからも覚え直さない
    path.write_text("!Obsidian\n", encoding="utf-8")
    blocked = ScreenWords(path)
    blocked.notice(["メモはオブシディアンに書いています。"], "メモはObsidianに書いています。")
    assert not blocked.waiting


def test_kanji_corrections_takes_only_same_reading_nouns():
    if reading("") is None:
        return
    assert kanji_corrections("今日は意思に連絡しました。", "今日は医師に連絡しました。") == ["医師"]
    assert kanji_corrections("これは五変換が多いですね。", "これは誤変換が多いですね。") == ["誤変換"]  # 直した所を含む語
    assert kanji_corrections("音声入力のせいどが上がる場合があります。", "音声入力の精度が上がる場合があります。") == ["精度"]
    # 読みが変わる書き換え、名詞でない言葉、直していない文章、別の画面は拾わない
    assert kanji_corrections("明日は会議があります。", "明日は打ち合わせがあります。") == []
    assert kanji_corrections("薬がよく聞くと思います。", "薬がよく効くと思います。") == []
    assert kanji_corrections("今日は意思に連絡しました。", "今日は意思に連絡しました。") == []
    assert kanji_corrections("今日は意思に連絡しました。", "別の画面") == []


def test_screen_words_keep_kanji_fixes_as_hints(tmp_path):
    if reading("") is None:
        return
    path = tmp_path / "screen_words.txt"
    path.write_text("!誤変換\nOpenWhispr=オープンウィスパー,2026-11-01\n", encoding="utf-8")
    words = ScreenWords(path)
    words.notice(["今日は意思に連絡しました。", "これは五変換が多いですね。"], "今日は医師に連絡しました。\nこれは誤変換が多いですね。")
    assert words.hints() == ["医師"]  # 漢字の言葉だけ。消した語（誤変換）は覚え直さない
    assert "医師=イシ," in path.read_text(encoding="utf-8")
    assert words.fix("意思を伝える") == "意思を伝える"  # 必ず置き換えるのではない（選ぶのは整えのモデル）
