from haas2me.polish import load_commands, merge_punctuation, split_command


def test_merge_takes_only_punctuation_and_case():
    original = "ターミナルの場合はこうカーソルの位置を追従しないんだねなるほどこれは仕様ですかね"
    edited = "ターミナルの場合はこうなる。カーソルの位置を追従しないんだね。なるほど、これは仕様ですかね。"
    assert merge_punctuation(original, edited) == (
        "ターミナルの場合はこうカーソルの位置を追従しないんだね。なるほど、これは仕様ですかね。"
    )


def test_merge_keeps_case_fixes_and_reverts_rewording():
    assert merge_punctuation("私今macbook proのラムが128 gb を使ってる", "私、今MacBook ProのRAMが128GBを使っている。") == (
        "私、今MacBook Proのラムが128GBを使ってる。"
    )


def test_merge_with_unchanged_and_empty():
    assert merge_punctuation("こんにちは", "こんにちは。") == "こんにちは。"
    assert merge_punctuation("こんにちは", "") == "こんにちは"


def test_split_command():
    commands = {"英語にして": "translate"}
    assert split_command("明日は休みます。英語にして。", commands, "コマンド") == ("明日は休みます", "translate")
    assert split_command("明日は休みます。コマンド、関西弁にして", commands, "コマンド") == ("明日は休みます", "関西弁にして")
    assert split_command("明日は休みます。", commands, "コマンド") == ("明日は休みます。", None)
    assert split_command("英語にして", commands, "コマンド") == ("英語にして", None)
    assert split_command("コマンドを覚えたい", commands, "コマンド") == ("コマンドを覚えたい", None)
    assert split_command("休みます。ここから支持、短くして", commands, ("ここから指示", "ここから支持")) == ("休みます", "短くして")


def test_load_commands(tmp_path):
    f = tmp_path / "commands.txt"
    f.write_text("# c\n英語にして=自然な英語に翻訳する\n自由指示=コマンド # x\nbad line\n", encoding="utf-8")
    assert load_commands(f) == ({"英語にして": "自然な英語に翻訳する"}, ("コマンド",))


def test_merge_takes_same_reading_kanji_fix():
    assert merge_punctuation("五変換があるわけじゃん", "誤変換があるわけじゃん。", fix_words=True) == "誤変換があるわけじゃん。"
    # 既定（fix_words=False）では言葉は元のまま
    assert merge_punctuation("五変換があるわけじゃん", "誤変換があるわけじゃん。") == "五変換があるわけじゃん。"


def test_merge_takes_katakana_to_latin_fix():
    assert merge_punctuation("これスイフトで書いて", "これ、Swiftで書いて。", fix_words=True) == "これ、Swiftで書いて。"


def test_merge_refuses_other_word_changes():
    # 読みの違う置き換え（名前の取り違え）
    assert merge_punctuation("私の名前は山田太郎です", "私の名前は山田次郎です。", fix_words=True) == "私の名前は山田太郎です。"
    # 削除
    assert merge_punctuation("okok続けてください", "ok、続けてください。", fix_words=True).startswith("okok")
    # 漢字をひらがなに開くだけの変更
    assert merge_punctuation("見て欲しいけど", "見てほしいけど。", fix_words=True) == "見て欲しいけど。"
    # 助詞の差し替え
    assert merge_punctuation("許可が入れ直しが必要", "許可の入れ直しが必要。", fix_words=True) == "許可が入れ直しが必要。"


def test_fix_digit_words():
    from haas2me.polish import fix_digit_words, reading

    if reading("") is None:  # 読みを調べる部品が無い環境
        return
    # 数字と聞き違えられた言葉の頭を直す
    assert fix_digit_words("5変換を直したい") == "誤変換を直したい"
    assert fix_digit_words("3連休に行く") == "三連休に行く"
    # 数える言葉、どちらも正しい形、「字」は触らない
    for kept in ("5個から10個", "3秒とか4秒", "12月22日", "5時に帰る", "ビールを2本", "10分話す", "5字以内で", "3番目", "3人で", "1位だけ"):
        assert fix_digit_words(kept) == kept
    # 数字に普通の名詞が続く正しい形、小数、英字つきも触らない
    for kept in ("100作品ぐらい", "200種類", "10種類ぐらい", "21以降", "0.5秒", "1押したら", "A4 1枚"):
        assert fix_digit_words(kept) == kept


def test_merge_takes_near_reading_fix_to_dictionary_word():
    from haas2me.polish import reading

    if reading("") is None:
        return
    # 元が辞書に無い言葉で、読みが少しだけ違う辞書の言葉への直しは取り入れる
    assert merge_punctuation("本番にデプロしといて", "本番にデプロイしといて。", fix_words=True) == "本番にデプロイしといて。"
    assert merge_punctuation("デベオッパーのアプリ", "デベロッパーのアプリ", fix_words=True) == "デベロッパーのアプリ"
    # 辞書にある言葉を別の言葉に替えるもの、読みが大きく違うものは取り入れない
    assert merge_punctuation("普通に調理のページ", "普通にジョリのページ", fix_words=True) == "普通に調理のページ"
    assert merge_punctuation("音声シーズンの話", "音声認識の話", fix_words=True) == "音声シーズンの話"
    assert merge_punctuation("アップを入れる", "アプリを入れる", fix_words=True) == "アップを入れる"
    # fix_words を切れば取り入れない
    assert merge_punctuation("本番にデプロしといて", "本番にデプロイしといて") == "本番にデプロしといて"
