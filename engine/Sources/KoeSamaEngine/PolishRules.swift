// 整え（polish）のうち、LLM を使わない規則。Python の polish.py の同じ名前の関数を写したもの。
// LLM の出力から、何を取り入れて何を元に戻すかを決める。
import Foundation

public let punctuation: Set<Unicode.Scalar> = Set("、。，．,.？?！!・ 　\n".unicodeScalars)

/// 読みを調べる部品。Sudachi が無ければ、読みを使う規則は何もしない（Python で SudachiPy が無いときと同じ）
public struct Readings: Sendable {
    public let sudachi: Sudachi?
    public init(_ sudachi: Sudachi?) { self.sudachi = sudachi }

    /// polish.reading。部品が無ければ nil
    public func reading(_ text: String) -> String? { sudachi?.reading(text) }
    var available: Bool { sudachi != nil }
    func tokenize(_ text: String) -> [Morpheme] { sudachi?.tokenize(text) ?? [] }

    /// 辞書で区切った語の（始まり, 終わり, 語）
    func words(_ text: String) -> [(Int, Int, Morpheme)] {
        var out: [(Int, Int, Morpheme)] = []
        var at = 0
        for m in tokenize(text) {
            out.append((at, at + m.length, m))
            at += m.length
        }
        return out
    }
}

enum PolishRules {
    /// 比べるときの形: 全角英数は半角に、大文字は小文字に（1文字が複数になることもある。Python と同じ）
    static func fold(_ c: Unicode.Scalar) -> String {
        var c = c
        if (0xFF01...0xFF5E).contains(c.value) { c = Unicode.Scalar(c.value - 0xFEE0)! }
        return c.str.lowercased()
    }

    static func foldText(_ s: Scalars) -> Scalars { s.flatMap { fold($0).scalars } }

    /// (句読点・空白以外の文字の列, 各文字の直後に続く句読点・空白)。先頭の句読点は捨てる
    static func split(_ text: String) -> ([Unicode.Scalar], [String]) {
        var chars: [Unicode.Scalar] = []
        var tails: [String] = []
        for c in text.unicodeScalars {
            if punctuation.contains(c) {
                if !tails.isEmpty { tails[tails.count - 1].unicodeScalars.append(c) }
            } else {
                chars.append(c)
                tails.append("")
            }
        }
        return (chars, tails)
    }

    static func isKanji(_ c: Unicode.Scalar) -> Bool { (0x4E00...0x9FFF).contains(c.value) || c == "々" || c == "〆" }
    static func isKatakana(_ c: Unicode.Scalar) -> Bool { (0x30A1...0x30FA).contains(c.value) || c == "ー" }
    static func isLatin(_ c: Unicode.Scalar) -> Bool { c.isASCII && Py.isAlpha(c) }
    /// 文字列の isascii() and isalpha()（_fold は1文字を2文字にすることがある）
    static func isLatin(_ s: String) -> Bool { !s.isEmpty && s.unicodeScalars.allSatisfy(isLatin) }

    /// LLM が言葉を置き換えた所（a[i1..<i2] → new）を、取り入れてよいか
    static func safeFix(_ a: [Unicode.Scalar], _ i1: Int, _ i2: Int, _ new: [Unicode.Scalar], _ r: Readings) -> Bool {
        let old = Array(a[i1..<i2])
        if old.isEmpty || new.isEmpty { return false }
        if old.allSatisfy(isKatakana) && new.allSatisfy(isLatin) && old.count >= 2 && new.count >= 2 {
            let before = i1 > 0 ? a[i1 - 1] : nil
            let after = i2 < a.count ? a[i2] : nil
            return !(before.map(isKatakana) ?? false) && !(after.map(isKatakana) ?? false)
        }
        if new.contains(where: isKanji) && old.count <= 6 && new.count <= 6 {
            let was = r.reading(String(a))
            let now = r.reading(String(Array(a[..<i1]) + new + Array(a[i2...])))
            return was != nil && was == now
        }
        return false
    }

    // 数字 → (その数字の読みの始まり, 同じ読みの漢字)
    static let digitKanji: [String: ([String], String)] = [
        "0": (["レイ"], "零例冷"),
        "1": (["イチ", "イッ"], "一"),
        "2": (["ニ"], "二荷"),
        "3": (["サン"], "三参産賛算散"),
        "4": (["シ"], "四"),
        "5": (["ゴ"], "五誤護"),
        "6": (["ロク", "ロッ"], "六録"),
        "7": (["シチ"], "七"),
        "8": (["ハチ", "ハッ"], "八"),
        "9": (["キュウ"], "九急給休救"),
        "10": (["ジュウ"], "十重住充"),
        "100": (["ヒャク"], "百"),
        "1000": (["セン"], "千専先選"),
    ]

    /// text が辞書の1語なら、その読み
    static func oneWord(_ text: String, _ r: Readings) -> String? {
        let tokens = r.tokenize(text)
        return tokens.count == 1 && !tokens[0].oov ? tokens[0].reading : nil
    }

    /// 数字と聞き違えられた言葉の頭を、漢字に戻す（5変換→誤変換）
    static func fixDigitWords(_ text: String, _ r: Readings) -> String {
        if !r.available || !text.unicodeScalars.contains(where: Py.isDigit) { return text }
        let tokens = r.tokenize(text)
        var out: [String] = []
        for (i, t) in tokens.enumerated() {
            out.append(t.surface)
            let digit = t.surface.unicodeScalars.map(fold).joined()
            guard let (starts, kanji) = digitKanji[digit], i + 1 < tokens.count else { continue }
            if i > 0, let before = tokens[i - 1].surface.unicodeScalars.last {
                if Py.isDigit(before) || before == "." || before == "．" || isLatin(fold(before)) { continue }
            }
            let after = tokens[i + 1]
            let word = after.surface, pos = after.pos
            if word.pyCount < 2 || !word.unicodeScalars.allSatisfy(isKanji) || pos.first != "名詞" || pos.contains(where: { $0.contains("助数詞") }) {
                continue
            }
            let found = Array(kanji.unicodeScalars).filter { k in
                guard let reading = oneWord(k.str + word, r), !reading.isEmpty else { return false }
                return starts.contains { reading.hasPrefix($0) }
            }
            if found.count == 1 { out[out.count - 1] = found[0].str }
        }
        return out.joined()
    }

    /// 2つの読みの違い（足す・削る・替えるを1文字1回と数えた回数）
    static func distance(_ a: String, _ b: String) -> Int {
        let x = a.scalars, y = b.scalars
        var row = Array(0...y.count)
        for (i, xc) in x.enumerated() {
            var prev = row[0]
            row[0] = i + 1
            for (j, yc) in y.enumerated() {
                let cur = row[j + 1]
                row[j + 1] = min(row[j + 1] + 1, row[j] + 1, prev + (xc == yc ? 0 : 1))
                prev = cur
            }
        }
        return row[y.count]
    }

    /// 聞き違いの直しとして取り入れてよい opcodes の番号（デプロ→デプロイ）
    static func nearFixes(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar], _ opcodes: [(Opcode, Int, Int, Int, Int)], _ r: Readings) -> Set<Int> {
        if !r.available { return [] }
        let oldText = String(a), newText = String(b)
        var oldWords: [(Int, Int, Morpheme)]?
        var newWords: [(Int, Int, Morpheme)]?
        var accepted = Set<Int>()
        for (n, (tag, i1, i2, j1, j2)) in opcodes.enumerated() {
            if accepted.contains(n) || tag == .equal || tag == .delete { continue }
            if tag == .replace && safeFix(a, i1, i2, Array(b[j1..<j2]), r) { continue }
            if newWords == nil { oldWords = r.words(oldText); newWords = r.words(newText) }
            let over = newWords!.filter { $0.0 < j2 && $0.1 > j1 }
            if over.count != 1 { continue }
            let (w1, w2, word) = over[0]
            if word.oov || word.pos.first != "名詞" { continue }
            var o1: Int?, o2: Int?
            var inside: [Int] = []
            var broke = false
            for (k, (t, x1, x2, y1, y2)) in opcodes.enumerated() {
                if y1 >= w2 || (y2 <= w1 && !(y1 == y2 && y2 == w1)) { continue }
                var s: Int, e: Int
                if t == .equal {
                    let lo = max(y1, w1), hi = min(y2, w2)
                    s = x1 + lo - y1; e = x1 + hi - y1
                } else if y1 < w1 || y2 > w2 {
                    o1 = nil
                    broke = true
                    break
                } else {
                    s = x1; e = x2
                    inside.append(k)
                }
                o1 = o1.map { min($0, s) } ?? s
                o2 = o2.map { max($0, e) } ?? e
            }
            _ = broke
            guard let lo = o1, let hi = o2, hi > lo else { continue }
            let old = oldWords!.filter { $0.0 < hi && $0.1 > lo }
            if old.count == 1 && old[0].0 == lo && old[0].1 == hi && !old[0].2.oov { continue }
            let newReading = word.reading
            let d = distance(r.reading(String(a[lo..<hi])) ?? "", newReading)
            if 1 <= d && d <= 2 && newReading.pyCount >= 4 && d * 3 <= newReading.pyCount {
                accepted.formUnion(inside)
            }
        }
        return accepted
    }

    /// edited から句読点・空白と、大文字小文字・全角半角の違いだけを取り入れ、言葉は original のままにする
    static func mergePunctuation(_ original: String, _ edited: String, fixWords: Bool, _ r: Readings) -> String {
        let (aChars, aTails) = split(original)
        let (bChars, bTails) = split(edited)
        let matcher = SequenceMatcher(aChars.map(fold), bChars.map(fold))
        let opcodes = matcher.opcodes()
        let near = fixWords ? nearFixes(aChars, bChars, opcodes, r) : []
        var out = ""
        for (n, (tag, i1, i2, j1, j2)) in opcodes.enumerated() {
            if tag == .equal || near.contains(n) || (fixWords && tag == .replace && safeFix(aChars, i1, i2, Array(bChars[j1..<j2]), r)) {
                for j in j1..<j2 { out.unicodeScalars.append(bChars[j]); out += bTails[j] }
            } else {
                for i in i1..<i2 { out.unicodeScalars.append(aChars[i]); out += aTails[i] }
                if j2 > j1 && i2 > i1 && aTails[i2 - 1].isEmpty && !bTails[j2 - 1].isEmpty {
                    out += bTails[j2 - 1]
                }
            }
        }
        return out
    }

    // MARK: 声のコマンド

    /// 文章の終わりの「声のコマンド」を切り分ける。(本文, 指示)。コマンドが無ければ指示は nil
    static func splitCommand(_ text: String, _ commands: OrderedDict<String, String>, _ keyword: [String]) -> (String, String?) {
        let stripped = Py.rstrip(text.scalars, punctuation)
        let folded = foldText(stripped)
        // 合言葉の長い順（同じ長さなら書いた順。Python の sorted は安定）
        let ordered = commands.items.enumerated().sorted { x, y in
            x.element.0.pyCount != y.element.0.pyCount ? x.element.0.pyCount > y.element.0.pyCount : x.offset < y.offset
        }.map(\.element)
        for (trigger, instruction) in ordered {
            let t = foldText(trigger.scalars)
            if !t.isEmpty && Py.hasSuffix(folded, t) {
                var body = String(Py.rstrip(Py.prefix(stripped, stripped.count - t.count), punctuation))
                if let called = splitKeyword(body + "。", keyword, allowEmptyBody: true), called.1.isEmpty {
                    body = called.0
                }
                if !body.isEmpty { return (body, instruction) }
            }
        }
        if let parts = splitKeyword(text, keyword), parts.1.pyCount >= 2 { return (parts.0, parts.1) }
        return (text, nil)
    }

    /// 自由な指示の合言葉で文章を分ける。(本文, 合言葉より後ろ)。合言葉か本文が無ければ nil
    static func splitKeyword(_ text: String, _ keyword: [String], allowEmptyBody: Bool = false) -> (String, String)? {
        let stripped = Py.rstrip(text.scalars, punctuation)
        let folded = foldText(stripped)
        var best: (Int, Int)?
        for kw in keyword {
            let k = foldText(kw.scalars)
            if k.isEmpty { continue }
            let found = (Py.rfind(folded, k), k.count)
            if best == nil || found > best! { best = found }
        }
        let (at, length) = best ?? (-1, 0)
        if at < 0 || (at == 0 && !allowEmptyBody) { return nil }
        // 位置は、比べる形（fold）の上の位置。Python も同じく、元の文字列をその位置で切る
        let body = String(Py.rstrip(Array(stripped[..<min(at, stripped.count)]), punctuation))
        let restStart = min(at + length, stripped.count)
        let rest = String(Py.strip(Array(stripped[restStart...]), punctuation))
        return (!body.isEmpty || allowEmptyBody) ? (body, rest) : nil
    }
}
