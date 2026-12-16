// 語彙（単語帳）: 聞き取りを後押しする言葉と、その書き方。
// Haas-ASR の vocabulary.py（Apache-2.0、Copyright Third Intelligence, Inc.、コミット acc614f）を Swift に写したもの。
// 写した部分のライセンスは、元と同じ Apache-2.0（THIRD_PARTY.md）。
import Foundation

public final class Vocabulary {
    /// 表記 → 読み（足した順）
    public private(set) var words = OrderedDict<String, [String]>()
    public let alpha: Double
    /// 後押しするつづり（足した順、重複なし）
    public private(set) var spellings: [String] = []
    private var forms: [Unicode.Scalar: [Form]] = [:]

    struct Form {
        let chars: Scalars  // 比べる形にした文字（空白なし）
        let gaps: Set<Int>  // 書き起こしに空白が入ってよい所
        let write: String
    }

    public init(_ entries: [(String, [String])], alpha: Double = 2.0) throws {
        self.alpha = alpha
        for (text, readings) in entries {
            let text = Vocabulary.clean(text)
            if text.isEmpty { throw VocabularyError.emptyWrittenForm }
            var kept: [String] = []
            for r in readings.map(Vocabulary.clean) where !r.isEmpty && r != text && !kept.contains(r) { kept.append(r) }
            words[text] = kept
        }
        for (text, readings) in words.items {
            for s in Vocabulary.spellings(text, readings) where !spellings.contains(s) { spellings.append(s) }
        }
        // (chars, write) ごとに1つ。後に出たものが前のものを上書きする（Python の dict 内包と同じ）
        var unique = OrderedDict<String, Form>()
        for (text, readings) in words.items {
            for spelling in readings + [text] {
                let form = Vocabulary.form(spelling, write: text)
                if !form.chars.isEmpty { unique[String(form.chars) + "\u{0}" + form.write] = form }
            }
        }
        // 長いものから（同じ長さなら足した順）
        let sorted = unique.values.enumerated().sorted { x, y in
            x.element.chars.count != y.element.chars.count ? x.element.chars.count > y.element.chars.count : x.offset < y.offset
        }.map(\.element)
        for form in sorted { forms[form.chars[0], default: []].append(form) }
    }

    enum VocabularyError: Error { case emptyWrittenForm }

    /// 「表記=読み,読み」の並びから（Vocabulary.parse）
    public static func parse(_ entries: [String], alpha: Double = 2.0) throws -> Vocabulary {
        var words = OrderedDict<String, [String]>()
        for entry in entries {
            let parts = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let text = Py.strip(String(parts[0]))
            let readings = parts.count > 1 ? parts[1].split(separator: ",", omittingEmptySubsequences: false).map(String.init) : [""]
            words[text] = (words[text] ?? []) + readings
        }
        return try Vocabulary(words.items, alpha: alpha)
    }

    public var isEmpty: Bool { words.isEmpty }

    /// 書き起こしの中の語の位置: (始まり, 終わり, 表記)。位置はコードポイント
    public func find(_ text: String) -> [(Int, Int, String)] {
        let t = text.scalars
        let folded = t.map(Vocabulary.fold)
        var found: [(Int, Int, String)] = []
        var i = 0
        while i < t.count {
            var matched = false
            for form in forms[folded[i]] ?? [] {
                let end = Vocabulary.match(t, folded, i, form)
                if end > i {
                    found.append((i, end, form.write))
                    i = end
                    matched = true
                    break
                }
            }
            if !matched { i += 1 }
        }
        return found
    }

    /// 見つけた語を表記に置き換えた文章
    public func format(_ text: String) -> String {
        let t = text.scalars
        var out = Scalars()
        var last = 0
        for (start, end, write) in find(text) {
            out += t[last..<start]
            out += write.scalars
            last = end
        }
        out += t[last...]
        return String(out)
    }

    static func spellings(_ text: String, _ readings: [String]) -> [String] {
        var out: [String] = []
        for reading in readings {
            let kana = reading.unicodeScalars.allSatisfy { (0x3040...0x30FF).contains($0.value) }
            for variant in [reading, kana ? katakana(reading) : reading] {
                let lower = Py.lower(variant)
                if !out.contains(lower) { out.append(lower) }
            }
        }
        let lower = Py.lower(text)
        if !out.contains(lower) { out.append(lower) }
        return out
    }

    static func clean(_ text: String) -> String {
        Py.strip(text).precomposedStringWithCanonicalMapping
    }

    static func katakana(_ text: String) -> String {
        String(text.unicodeScalars.map { (0x3041...0x3096).contains($0.value) ? Unicode.Scalar($0.value + 0x60)! : $0 })
    }

    /// 比べる形（カタカナ、半角、小文字）。必ず1文字
    static func fold(_ c: Unicode.Scalar) -> Unicode.Scalar {
        let o = c.value
        if (0x3041...0x3096).contains(o) { return Unicode.Scalar(o + 0x60)! }
        var c = c
        if (0xFF01...0xFF5E).contains(o) { c = Unicode.Scalar(o - 0xFEE0)! }
        if c == "\u{3000}" { return " " }
        let lower = Py.lower(c)
        return lower.count == 1 ? lower[0] : c
    }

    enum Script: Equatable { case latin, digit, kana, kanji, other(Unicode.Scalar) }

    static func script(_ c: Unicode.Scalar) -> Script {
        let lower = Py.lower(c)
        if !Py.less(lower, ["a"]) && !Py.less(["z"], lower) { return .latin }
        if Py.isDigit(c) { return .digit }
        if (0x30A0...0x30FF).contains(c.value) || (0x3040...0x309F).contains(c.value) { return .kana }
        if (0x3400...0x9FFF).contains(c.value) || c == "々" { return .kanji }
        return .other(c)
    }

    static func latin(_ c: Unicode.Scalar?) -> Bool { c.map { script($0) == .latin } ?? false }

    static func form(_ spelling: String, write: String) -> Form {
        var chars = Scalars()
        var gaps = Set<Int>()
        for c in spelling.unicodeScalars {
            if Py.isSpace(c) {
                if !chars.isEmpty { gaps.insert(chars.count) }
                continue
            }
            let f = fold(c)
            if let last = chars.last, script(last) != script(f) { gaps.insert(chars.count) }
            chars.append(f)
        }
        return Form(chars: chars, gaps: gaps, write: write)
    }

    static func match(_ text: Scalars, _ folded: Scalars, _ i: Int, _ form: Form) -> Int {
        if latin(form.chars[0]) && i > 0 && latin(folded[i - 1]) { return -1 }
        var j = i
        for (k, c) in form.chars.enumerated() {
            if form.gaps.contains(k) {
                while j < text.count && Py.isSpace(text[j]) { j += 1 }
            }
            if j >= text.count || folded[j] != c { return -1 }
            j += 1
        }
        if latin(form.chars.last) && j < text.count && latin(folded[j]) { return -1 }
        return j
    }
}
