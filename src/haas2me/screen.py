"""画面の語: 入力先の画面に出ている固有名詞で、聞き違えられたカタカナ語を直す。

流れ（2026-12-01 の実験で決めた。READMEに記録）:
1. アプリが録音の開始時に、入力先の窓の文字を渡す。ここでは語だけを抜き、文字そのものは持たない・保存しない
2. 英字の語にはカタカナの読みが要る。読みは LLM に1語ずつ聞く（1語0.16秒ほど）。
   聞くのは手の空いた時だけ（serve.py）。入力の処理を待たせない
3. 整えた文章のカタカナ語と、いま画面に出ている語の読みを突き合わせ、近ければ画面の表記に置き換える。ここに LLM は使わない

何を覚えるか（利用者と決めた）:
- 画面から抜いた語と読みは、メモリの中だけ。アプリを終われば消える
- ファイルに残すのは、実際に話して置き換えが起きた語だけ（自分専用の単語帳）。設定画面から見て消せる
- 数字を含む語、記号とつながった語（メールアドレス、ユーザー名、ファイル名、キーの類）、でたらめな並びは、そもそも抜かない
直すのに使うのは、その録音の画面に出ている語と、これまでに話した語（ファイルに残してある語）。
話した語を画面に無いときにも使うのは、利用者の指摘から（「過去に聞き取った一覧にあるのに、なぜ直らないのか」）。

利用者の直しから覚える（0.2.0）:
- 入力した文章のカタカナ語が、次の録音の開始時の画面で別の言葉に替わっていたら、利用者が直したとみなす（corrections）
- 読みが近い直しだけを覚える。遠いものは、聞き違いの直しではなく書き換えなので捨てる（ScreenWords._adopt）
- 聞こえた形が読みから遠いときは、その形も読みの欄に「/」で並べて残す（オープンウィスパー/オープンミスパー）
"""

from __future__ import annotations

import datetime
import re
from collections import Counter, deque
from pathlib import Path

from haas2me import polish

LIMIT = 40  # 1つの画面から抜く語の上限
MEMORY = 2000  # メモリに持つ読みの上限（古いものから捨てる）
# 英字だけの語。前後が数字や記号（@ _ . - = : / \）とつながっているものは、IDやアドレスや名前の一部なので外す。
# 大文字で始まる語が空白で続くものは1つにまとめる（Aqua Voice）
_JOINED = r"A-Za-z0-9@_\-=:/\\"
_LATIN = re.compile(
    rf"(?<![{_JOINED}.])[A-Za-z]+(?: [A-Z][A-Za-z]+){{0,2}}(?![{_JOINED}]|\.[A-Za-z0-9])"
)
_KATAKANA = re.compile(r"[ァ-ヺ][ァ-ヺー]{2,}")  # 長音で始まるものは、前の言葉の伸ばし（さー）なので含めない

_TERM = re.compile(r"[A-Za-z]+(?: [A-Za-z]+){0,2}")  # 利用者が直した先として認める英字の語
_CONTEXT = 8  # 直しを探すときに、前後の何文字を目印にするか
_EDGE = r"[\n\r\t 　]"  # 目印が片側に無いとき（文章の端）は、行や欄の端にあるものだけを認める

READING_PROMPT = """あなたは読み仮名を付ける係です。<語>は、製品名・会社名・技術用語などの英字の言葉です。
日本語で普通に発音するときの読みを、カタカナだけで答えてください。説明や記号は付けません。"""


def _wordlike(word: str) -> bool:
    """言葉らしい並びか（でたらめな文字の並びやキーの類を外す）。"""
    if not 3 <= len(word) <= 24:
        return False
    if word.isupper():
        return len(word) <= 6  # 略語（LLM、MIT、LINE）
    return any(c in "aeiouyAEIOUY" for c in word) and sum(c.isupper() for c in word) <= max(2, len(word) // 3)


def screen_terms(text: str, limit: int = LIMIT) -> list[str]:
    """画面の文字から、聞き違えられやすい語を多い順に抜く。

    - 大文字を含む英字の語（3字以上）。数字を含む語、記号とつながった語、でたらめな並びは抜かない
    - 辞書に無いカタカナ語（3字以上）
    """
    count: Counter[str] = Counter()
    for m in _LATIN.finditer(text):
        word = m.group()
        if any(c.isupper() for c in word) and all(_wordlike(w) for w in word.split(" ")):
            count[word] += 1
    if polish.reading("") is not None:
        for m in _KATAKANA.finditer(text):
            tokens = polish._tokenizer.tokenize(m.group())
            if len(tokens) == 1 and tokens[0].is_oov():
                count[m.group()] += 1
    return [word for word, _ in count.most_common(limit)]


def _katakana(text: str) -> str:
    return "".join(c for c in text if "ァ" <= c <= "ヺ" or c == "ー")


def _alternates(reading: str) -> list[str]:
    """読みの欄を、読みと「聞こえた形」に分ける（「/」区切り。カタカナ以外は落とす）。"""
    return [k for k in (_katakana(part) for part in reading.split("/")) if k]


def _replaced(typed: str, a: int, b: int, screen: str, limit: int):
    """typed[a:b] が、画面では別の言葉に替わっていれば、その言葉（の候補）を順に返す。替わっていなければ何も返さない。

    前後の文字を目印に、同じ場所を画面から探す。目印ごと書き換えられていれば見つからない。
    """
    pre, post = typed[max(0, a - _CONTEXT) : a], typed[b : b + _CONTEXT]
    # 目印は、両側に2文字ずつ・合わせて6文字以上。文章の端なら、反対側に5文字以上
    if not ((len(pre) >= 2 and len(post) >= 2 and len(pre) + len(post) >= 6) or (not pre and len(post) >= 5) or (not post and len(pre) >= 5)):
        return
    if pre + typed[a:b] + post in screen:
        return  # 直されていない
    head = re.escape(pre) if pre else rf"(?:^|(?<={_EDGE}))"
    tail = re.escape(post) if post else rf"(?=$|{_EDGE})"
    for found in re.finditer(head + rf"(.{{1,{limit}}}?)" + tail, screen, re.MULTILINE):
        if found.group(1).strip() != typed[a:b]:
            yield found.group(1).strip()


def corrections(typed: str, screen: str) -> list[tuple[str, str]]:
    """入力した文章 typed のカタカナ語のうち、画面 screen では別の言葉に替わっているものを（聞こえた形, 直した形）で返す。

    直した先として認めるのは、英字の語（数字や記号を含まない、言葉らしい並び）か、カタカナの語だけ。
    """
    out: list[tuple[str, str]] = []
    for m in _KATAKANA.finditer(typed):
        for term in _replaced(typed, m.start(), m.end(), screen, 30):
            latin = _TERM.fullmatch(term) and all(_wordlike(w) for w in term.split(" "))
            if latin or _KATAKANA.fullmatch(term):
                out.append((m.group(), term))
                break
    return out


_JAPANESE = re.compile(r"[ぁ-ゖァ-ヺー一-鿿々〆]+")
_NOUNISH = ("名詞", "接頭辞", "接尾辞")


def kanji_corrections(typed: str, screen: str) -> list[str]:
    """入力した文章 typed の言葉のうち、画面 screen では「同じ読みの、漢字を含む別の書き方」に直されているものを探し、
    直した後の言葉（辞書の区切りで、直した所を含む語）を返す。例: 意思に連絡 → 医師に連絡 なら「医師」。

    読みが同じものだけを拾うので、書き換え（別の言葉への言い換え）は拾わない。名詞（と、それに付く接頭辞・接尾辞）だけ。
    読みを調べる部品（SudachiPy）が使えなければ、何も返さない。
    """
    whole = polish.reading(typed)
    if whole is None:
        return []
    tokens = polish._words(typed)
    out: list[str] = []
    done = -1  # ここまでは、もう直しを見つけた
    for n, (a, _, _) in enumerate(tokens):
        if a < done:
            continue
        for k in (1, 2, 3):  # 誤変換は、辞書の区切りで1〜3語にまたがる（しの目 → 東雲）
            if n + k > len(tokens):
                break
            b = tokens[n + k - 1][1]
            if b - a > 6 or not _JAPANESE.fullmatch(typed[a:b]):
                break
            term = None
            for new in _replaced(typed, a, b, screen, 6):
                fixed = typed[:a] + new + typed[b:]
                if not (_JAPANESE.fullmatch(new) and any(polish._is_kanji(c) for c in new)) or polish.reading(fixed) != whole:
                    continue
                # 直した所を含む語を、直した後の文章の区切りで取る（五 → 誤 なら「誤変換」）
                cover = [(x, y, m) for x, y, m in polish._words(fixed) if x < a + len(new) and y > a]
                word = fixed[cover[0][0] : cover[-1][1]]
                if all(m.part_of_speech()[0] in _NOUNISH for _, _, m in cover) and 2 <= len(word) <= 8:
                    term = word
                    break
            if term is not None:
                if term not in out:
                    out.append(term)
                done = b
                break
    return out


def replace_heard(text: str, readings: dict[str, str], used: set[str] | None = None) -> str:
    """text のカタカナ語（3字以上）を、読みが近い画面の語に置き換える。readings は 表記→読み（カタカナ）。

    - 辞書の普通名詞（モデル、コード…）は触らない
    - 辞書の1語（固有名詞）は、読みが完全に同じときだけ（クロード→Claude）
    - 辞書に無い語・細切れは、違いが2文字以内かつ読みの長さの3分の1以内（オープンミスパー→OpenWhispr）
    used を渡すと、置き換えに使った語を足す。読みを調べる部品（SudachiPy）が使えなければ、何もしない。
    """
    if not readings or polish.reading("") is None:
        return text

    def swap(m: re.Match) -> str:
        heard = m.group()
        if heard in readings:
            return heard
        tokens = polish._tokenizer.tokenize(heard)
        known = len(tokens) == 1 and not tokens[0].is_oov()
        if known and tokens[0].part_of_speech()[1] == "普通名詞":
            return heard
        best: tuple[int, str] | None = None
        for term, joined in readings.items():
            for reading in joined.split("/"):  # 読みと、利用者の直しから覚えた「聞こえた形」
                if not reading:
                    continue
                d = polish._distance(heard, reading)
                if d <= (0 if known else min(2, len(reading) // 3)) and (best is None or d < best[0]):
                    best = (d, term)
        if best is None:
            return heard
        if used is not None:
            used.add(best[1])
        return best[1]

    return _KATAKANA.sub(swap, text)


class ScreenWords:
    """画面の語。読みはメモリに持ち、実際に話して置き換えに使った語だけをファイルに残す。

    ファイルは1行に「表記=読み,最後に使った日」。「!表記」は利用者が消した語（もう使わない・覚え直さない）。
    「保持=日数」は、最後に使ってからその日数で消す（0 か行が無ければ消さない）。
    """

    def __init__(self, path: Path | None = None, *, today=datetime.date.today) -> None:
        self.path = path
        self.today = today
        self.readings: dict[str, str] = {}  # メモリの中だけ: 表記 → 読み（付けられなかった語は空文字）
        self.kept: dict[str, tuple[str, str]] = {}  # ファイルに残す語: 表記 → (読み, 最後に使った日)
        self.blocked: set[str] = set()
        self.days = 0
        self.current: list[str] = []  # いまの録音の画面に出ている語
        self.pending: deque[str] = deque()  # 読みをまだ聞いていない語
        self.fixes: deque[tuple[str, str]] = deque()  # 利用者の直し（聞こえた形, 直した形）のうち、まだ調べていないもの
        self.load()

    def load(self) -> None:
        self.kept, self.blocked, self.days = {}, set(), 0
        stale = False
        if self.path is not None and self.path.is_file():
            for line in self.path.read_text(encoding="utf-8").splitlines():
                line = line.split("#", 1)[0].strip()
                if line.startswith("!"):
                    self.blocked.add(line[1:].strip())
                elif "=" in line:
                    term, _, rest = (part.strip() for part in line.partition("="))
                    if term == "保持":
                        self.days = int(rest) if rest.isdigit() else 0
                    elif term:
                        reading, _, day = rest.partition(",")
                        if _alternates(reading) and day.strip():
                            self.kept[term] = ("/".join(_alternates(reading)), day.strip())
                        else:
                            stale = True  # 最初の作りのファイル（画面に出た語を全部残していた）の行は、捨てる
        if self._expire() or stale:
            self.save()
        for term, (reading, _) in self.kept.items():
            self.readings[term] = reading
        for term in self.blocked:
            self.readings.pop(term, None)
        self.current = [t for t in self.current if t not in self.blocked]
        self.pending = deque(t for t in self.pending if t not in self.readings and t not in self.blocked)
        self.fixes = deque(f for f in self.fixes if f[1] not in self.blocked)

    def _expire(self) -> bool:
        """最後に使ってから保持の日数を過ぎた語を消す。消したら True。"""
        if self.days <= 0:
            return False
        limit = (self.today() - datetime.timedelta(days=self.days)).isoformat()
        old = [term for term, (_, day) in self.kept.items() if day < limit]
        for term in old:
            del self.kept[term]
            self.readings.pop(term, None)
        return bool(old)

    def save(self) -> None:
        if self.path is None:
            return
        lines = ["# 画面の語: 画面に出ていて、実際に話した言葉と、その読み・最後に使った日。設定画面から見て消せる。"]
        lines += ["# 「!」は消した語（もう使わない）。「保持」は、最後に使ってから消すまでの日数（0 は消さない）。"]
        lines += [f"保持={self.days}"]
        lines += [f"{term}={reading},{day}" for term, (reading, day) in self.kept.items()]
        lines += [f"!{term}" for term in sorted(self.blocked)]
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.path.write_text("\n".join(lines) + "\n", encoding="utf-8")

    def forget(self) -> None:
        """覚えた語をすべて消す（メモリも、ファイルも、消した語の印も）。"""
        self.readings, self.kept, self.blocked = {}, {}, set()
        self.current, self.pending, self.fixes = [], deque(), deque()
        if self.path is not None and self.path.is_file():
            self.path.unlink()

    def see(self, text: str) -> None:
        """録音の開始時: 画面の文字から語を抜く。文字そのものは持たない。"""
        self.current = [t for t in screen_terms(text) if t not in self.blocked]
        waiting = set(self.pending)
        for term in self.current:
            if term not in self.readings and term not in waiting:
                self.pending.append(term)

    def clear(self) -> None:
        self.current = []

    @property
    def waiting(self) -> bool:
        """手の空いた時にする仕事（読みを聞く、直しを調べる）が残っているか。"""
        return bool(self.pending or self.fixes)

    def notice(self, typed, text: str) -> None:
        """録音の開始時: 前に入力した文章 typed（複数）と画面の文字を見比べ、利用者が直した言葉を拾う。

        拾うだけで、覚えるかどうかは手の空いた時に調べる（learn_one）。文章も画面の文字も、ここでは持たない。
        """
        found = False
        for sentence in typed:
            for fix in corrections(sentence, text):
                if fix[1] not in self.blocked and fix not in self.fixes:
                    self.fixes.append(fix)
            # 同じ読みの漢字への直しは、読みが同じことで確かめ済みなので、その場で覚える
            for term in kanji_corrections(sentence, text):
                if term not in self.blocked and term not in self.kept:
                    self.kept[term] = (polish.reading(term) or "", self.today().isoformat())
                    found = True
        if found:
            self.save()

    def hints(self, limit: int = 20) -> list[str]:
        """整えのモデルに「この表記を使うかもしれない」と渡す言葉: 覚えた言葉のうち、漢字を含むもの。最近使った順に limit 個まで。

        カタカナ語の置き換え（fix）と違い、必ず置き換えるのではない。モデルが文脈を見て選び、
        取り入れるのは読みが同じ直しだけ（polish.safe_fix）。
        """
        terms = [t for t in self.kept if t not in self.blocked and any(polish._is_kanji(c) for c in t)]
        return sorted(terms, key=lambda t: self.kept[t][1], reverse=True)[:limit]

    def _adopt(self, heard: str, term: str, polisher) -> None:
        """利用者の直し（heard → term）を、聞き違いの直しなら覚える。書き換え（読みが遠い）なら捨てる。"""
        if term in self.blocked:
            return
        known = self.kept[term][0] if term in self.kept else self.readings.get(term, "")
        if not known and _KATAKANA.fullmatch(term):
            known = term
        if not known:
            answer = polisher._generate(READING_PROMPT, f"<語>{term}</語>", max_tokens=32)
            known = _katakana(answer.splitlines()[0] if answer else "")
            known = known if 2 <= len(known) <= 3 * len(term) else ""
        forms = _alternates(known)
        if not forms:
            return  # 読みが分からない語は、近いかどうかを確かめられないので覚えない
        if replace_heard(heard, {term: "/".join(forms)}) != term:
            # いまの読みでは直らない。読みがある程度近ければ、聞こえた形も並べて残す（多くて3つ。古いものから捨てる）
            if polish._distance(heard, forms[0]) > max(3, len(forms[0]) // 2):
                return
            forms = [forms[0], *forms[1:][-2:], heard]
            if replace_heard(heard, {term: "/".join(forms)}) != term:
                return  # 辞書の普通名詞など、置き換えの対象にしない言葉
        reading = "/".join(forms)
        self.readings[term] = reading
        self.kept[term] = (reading, self.today().isoformat())
        self.save()

    def usable(self) -> dict[str, str]:
        """直すのに使う語: これまでに話した語（ファイルに残してある語。画面に無くても使う）と、
        いまの画面の語のうち読みが分かっているもの。カタカナの語は、表記がそのまま読み。"""
        out = {term: reading for term, (reading, _) in self.kept.items() if term not in self.blocked}
        for term in self.current:
            reading = self.readings.get(term) or (term if _KATAKANA.fullmatch(term) else "")
            if reading:
                out[term] = reading
        return out

    def fix(self, text: str) -> str:
        """text を直す。置き換えに使った語は、ファイルに残す（最後に使った日を今日にする）。"""
        readings, used = self.usable(), set()
        if not readings:
            return text
        out = replace_heard(text, readings, used)
        day = self.today().isoformat()
        changed = False
        used |= {t for t in self.hints(len(self.kept)) if t in out}  # 漢字の言葉は、文章に出たら「使った」
        for term in used:
            if self.kept.get(term) != (readings[term], day):
                self.kept[term] = (readings[term], day)
                changed = True
        if changed:
            self._expire()
            self.save()
        return out

    def learn_one(self, polisher) -> bool:
        """読みをまだ聞いていない語を1つだけ LLM に聞いて、メモリに覚える。聞いたら True。手の空いた時に1語ずつ呼ぶ。

        利用者の直しが拾ってあれば、先にそれを1つ調べる。"""
        if self.fixes:
            self._adopt(*self.fixes.popleft(), polisher)
            return True
        while self.pending:
            term = self.pending.popleft()
            if term in self.readings or term in self.blocked:
                continue
            if _KATAKANA.fullmatch(term):
                self.readings[term] = term
                continue
            answer = polisher._generate(READING_PROMPT, f"<語>{term}</語>", max_tokens=32)
            reading = _katakana(answer.splitlines()[0] if answer else "")
            self.readings[term] = reading if 2 <= len(reading) <= 3 * len(term) else ""
            while len(self.readings) > MEMORY:  # 古いものから捨てる（ファイルに残す語は捨てない）
                oldest = next((t for t in self.readings if t not in self.kept), None)
                if oldest is None:
                    break
                del self.readings[oldest]
            return True
        return False
