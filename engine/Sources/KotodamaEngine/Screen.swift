// 画面の語: 入力先の画面に出ている固有名詞で、聞き違えられたカタカナ語を直す。Python の screen.py を写したもの。
// 画面の文字そのものは持たない・保存しない。ファイルに残すのは、実際に話して置き換えが起きた語だけ。
import Foundation

let screenLimit = 40
let screenMemory = 2000
// Python の re の「.」は改行（\n）以外のすべて、MULTILINE の ^ $ は \n の前後だけ。ICU（NSRegularExpression）は
// \r なども行の区切りと見なすので、Python と同じになるように書き直してある
private let joined = #"A-Za-z0-9@_\-=:/\\"#
private let latinWord = Regex(#"(?<![\#(joined).])[A-Za-z]+(?: [A-Z][A-Za-z]+){0,2}(?![\#(joined)]|\.[A-Za-z0-9])"#)
let katakanaWord = Regex("[ァ-ヺ][ァ-ヺー]{2,}")
private let termWord = Regex("[A-Za-z]+(?: [A-Za-z]+){0,2}")
private let japaneseWord = Regex("[ぁ-ゖァ-ヺー一-鿿々〆]+")
private let context = 8
private let edge = "[\\n\\r\\t 　]"
private let nounish: Set<String> = ["名詞", "接頭辞", "接尾辞"]

let readingPrompt = """
あなたは読み仮名を付ける係です。<語>は、製品名・会社名・技術用語などの英字の言葉です。
日本語で普通に発音するときの読みを、カタカナだけで答えてください。説明や記号は付けません。
"""

enum ScreenRules {
    /// 言葉らしい並びか（でたらめな文字の並びやキーの類を外す）。word は英字だけ
    static func wordlike(_ word: String) -> Bool {
        let n = word.pyCount
        if !(3...24).contains(n) { return false }
        let letters = word.unicodeScalars
        if letters.allSatisfy(Py.isASCIIUpper) { return n <= 6 }
        let vowels = Set("aeiouyAEIOUY".unicodeScalars)
        return letters.contains(where: vowels.contains) && letters.filter(Py.isASCIIUpper).count <= max(2, n / 3)
    }

    /// 画面の文字から、聞き違えられやすい語を多い順に抜く
    static func screenTerms(_ text: String, _ r: Readings, limit: Int = screenLimit) -> [String] {
        var count = OrderedDict<String, Int>()
        for m in latinWord.finditer(text) {
            let word = m.text
            if word.unicodeScalars.contains(where: Py.isASCIIUpper) && word.split(separator: " ").allSatisfy({ wordlike(String($0)) }) {
                count[word] = (count[word] ?? 0) + 1
            }
        }
        if r.available {
            for m in katakanaWord.finditer(text) {
                let tokens = r.tokenize(m.text)
                if tokens.count == 1 && tokens[0].oov { count[m.text] = (count[m.text] ?? 0) + 1 }
            }
        }
        // Counter.most_common: 多い順、同じ数なら先に出た順
        let sorted = count.items.enumerated().sorted { x, y in
            x.element.1 != y.element.1 ? x.element.1 > y.element.1 : x.offset < y.offset
        }
        return sorted.prefix(limit).map(\.element.0)
    }

    static func katakana(_ text: String) -> String {
        String(text.unicodeScalars.filter { (0x30A1...0x30FA).contains($0.value) || $0 == "ー" })
    }

    /// 読みの欄を、読みと「聞こえた形」に分ける（「/」区切り。カタカナ以外は落とす）
    static func alternates(_ reading: String) -> [String] {
        reading.components(separatedBy: "/").map(katakana).filter { !$0.isEmpty }
    }

    /// typed[a..<b] が、画面では別の言葉に替わっていれば、その言葉（の候補）を順に返す
    static func replaced(_ typed: Scalars, _ a: Int, _ b: Int, _ screen: String, _ limit: Int) -> [String] {
        let pre = Array(typed[max(0, a - context)..<a])
        let post = Array(typed[b..<min(typed.count, b + context)])
        let ok = (pre.count >= 2 && post.count >= 2 && pre.count + post.count >= 6) || (pre.isEmpty && post.count >= 5) || (post.isEmpty && pre.count >= 5)
        if !ok { return [] }
        let target = Array(typed[a..<b])
        if Py.contains(screen.scalars, pre + target + post) { return [] }
        let head = pre.isEmpty ? "(?:\\A|(?<=\(edge)))" : Regex.escape(String(pre))
        let tail = post.isEmpty ? "(?=\\z|\(edge))" : Regex.escape(String(post))
        // (.{1,limit}?) の「.」は、Python と同じく \n 以外
        let re = Regex(head + "([^\\n]{1,\(limit)}?)" + tail)
        var out: [String] = []
        for found in re.finditer(screen) {
            let inner = Py.strip(found.group(1)!)
            if inner.scalars != target { out.append(inner) }
        }
        return out
    }

    /// 入力した文章のカタカナ語のうち、画面では別の言葉に替わっているもの（聞こえた形, 直した形）
    static func corrections(_ typed: String, _ screen: String) -> [(String, String)] {
        let t = typed.scalars
        var out: [(String, String)] = []
        for m in katakanaWord.finditer(typed) {
            for term in replaced(t, m.range.lowerBound, m.range.upperBound, screen, 30) {
                let latin = termWord.fullmatch(term) && term.split(separator: " ", omittingEmptySubsequences: false).allSatisfy { wordlike(String($0)) }
                if latin || katakanaWord.fullmatch(term) {
                    out.append((m.text, term))
                    break
                }
            }
        }
        return out
    }

    /// 同じ読みの、漢字を含む別の書き方に直された言葉（意思に連絡 → 医師に連絡 なら「医師」）
    static func kanjiCorrections(_ typed: String, _ screen: String, _ r: Readings) -> [String] {
        guard let whole = r.reading(typed) else { return [] }
        let t = typed.scalars
        let tokens = r.words(typed)
        var out: [String] = []
        var done = -1
        for (n, (a, _, _)) in tokens.enumerated() {
            if a < done { continue }
            for k in 1...3 {
                if n + k > tokens.count { break }
                let b = tokens[n + k - 1].1
                if b - a > 6 || !japaneseWord.fullmatch(String(t[a..<b])) { break }
                var term: String?
                for new in replaced(t, a, b, screen, 6) {
                    let fixed = String(Array(t[..<a]) + new.scalars + Array(t[b...]))
                    if !(japaneseWord.fullmatch(new) && new.unicodeScalars.contains(where: PolishRules.isKanji)) || r.reading(fixed) != whole {
                        continue
                    }
                    let cover = r.words(fixed).filter { $0.0 < a + new.pyCount && $0.1 > a }
                    let word = String(fixed.scalars[cover[0].0..<cover[cover.count - 1].1])
                    if cover.allSatisfy({ nounish.contains($0.2.pos.first ?? "") }) && (2...8).contains(word.pyCount) {
                        term = word
                        break
                    }
                }
                if let term {
                    if !out.contains(term) { out.append(term) }
                    done = b
                    break
                }
            }
        }
        return out
    }

    /// カタカナ語（3字以上）を、読みが近い画面の語に置き換える。readings は 表記→読み
    static func replaceHeard(_ text: String, _ readings: OrderedDict<String, String>, _ r: Readings, used: inout Set<String>) -> String {
        if readings.isEmpty || !r.available { return text }
        return katakanaWord.sub(text) { m in
            let heard = m.text
            if readings.contains(heard) { return heard }
            let tokens = r.tokenize(heard)
            let known = tokens.count == 1 && !tokens[0].oov
            if known && tokens[0].pos.count > 1 && tokens[0].pos[1] == "普通名詞" { return heard }
            var best: (Int, String)?
            for (term, joined) in readings.items {
                for reading in joined.components(separatedBy: "/") where !reading.isEmpty {
                    let d = PolishRules.distance(heard, reading)
                    if d <= (known ? 0 : min(2, reading.pyCount / 3)) && (best == nil || d < best!.0) { best = (d, term) }
                }
            }
            guard let best else { return heard }
            used.insert(best.1)
            return best.1
        }
    }

    static func replaceHeard(_ text: String, _ readings: OrderedDict<String, String>, _ r: Readings) -> String {
        var used = Set<String>()
        return replaceHeard(text, readings, r, used: &used)
    }
}

/// 読みを聞くのに使う LLM（Polisher）
public protocol ReadingAsker {
    func generate(system: String, user: String, maxTokens: Int) throws -> String
}

/// 画面の語。読みはメモリに持ち、実際に話して置き換えに使った語だけをファイルに残す（screen.ScreenWords）
public final class ScreenWords {
    let path: URL?
    let today: () -> String  // "2026-12-01"
    let r: Readings
    var readings = OrderedDict<String, String>()  // メモリの中だけ: 表記 → 読み
    var kept = OrderedDict<String, (String, String)>()  // ファイルに残す語: 表記 → (読み, 最後に使った日)
    var blocked = Set<String>()
    var days = 0
    var current: [String] = []
    var pending: [String] = []
    var fixes: [(String, String)] = []

    public init(path: URL?, readings: Readings, today: @escaping () -> String = ScreenWords.isoToday) {
        self.path = path
        self.r = readings
        self.today = today
        load()
    }

    public static func isoToday() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    public func load() {
        kept = OrderedDict()
        blocked = []
        days = 0
        var stale = false
        if let path, let text = try? String(contentsOf: path, encoding: .utf8) {
            for raw in Py.splitlines(text) {
                let line = Py.strip(String(raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""))
                if line.hasPrefix("!") {
                    blocked.insert(Py.strip(String(line.dropFirst())))
                } else if line.contains("=") {
                    let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map { Py.strip(String($0)) }
                    let term = parts[0], rest = parts[1]
                    if term == "保持" {
                        days = !rest.isEmpty && rest.unicodeScalars.allSatisfy(Py.isDigit) ? Int(rest) ?? 0 : 0
                    } else if !term.isEmpty {
                        let rd = rest.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                        let reading = rd[0], day = Py.strip(rd.count > 1 ? rd[1] : "")
                        if !ScreenRules.alternates(reading).isEmpty && !day.isEmpty {
                            kept[term] = (ScreenRules.alternates(reading).joined(separator: "/"), day)
                        } else {
                            stale = true
                        }
                    }
                }
            }
        }
        if expire() || stale { save() }
        for (term, (reading, _)) in kept.items { readings[term] = reading }
        for term in blocked { readings[term] = nil }
        current = current.filter { !blocked.contains($0) }
        pending = pending.filter { !readings.contains($0) && !blocked.contains($0) }
        fixes = fixes.filter { !blocked.contains($0.1) }
    }

    /// 最後に使ってから保持の日数を過ぎた語を消す
    func expire() -> Bool {
        if days <= 0 { return false }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard let now = f.date(from: today()) else { return false }
        let limit = f.string(from: now.addingTimeInterval(-Double(days) * 86400))
        let old = kept.items.filter { Py.less($0.1.1.scalars, limit.scalars) }.map(\.0)
        for term in old {
            kept[term] = nil
            readings[term] = nil
        }
        return !old.isEmpty
    }

    func save() {
        guard let path else { return }
        var lines = ["# 画面の語: 画面に出ていて、実際に話した言葉と、その読み・最後に使った日。設定画面から見て消せる。"]
        lines.append("# 「!」は消した語（もう使わない）。「保持」は、最後に使ってから消すまでの日数（0 は消さない）。")
        lines.append("保持=\(days)")
        lines += kept.items.map { "\($0.0)=\($0.1.0),\($0.1.1)" }
        lines += blocked.sorted { Py.less($0.scalars, $1.scalars) }.map { "!\($0)" }
        try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (lines.joined(separator: "\n") + "\n").write(to: path, atomically: false, encoding: .utf8)
    }

    public func forget() {
        readings = OrderedDict(); kept = OrderedDict(); blocked = []
        current = []; pending = []; fixes = []
        if let path { try? FileManager.default.removeItem(at: path) }
    }

    public func see(_ text: String) {
        current = ScreenRules.screenTerms(text, r).filter { !blocked.contains($0) }
        var waiting = Set(pending)
        for term in current where !readings.contains(term) && !waiting.contains(term) {
            pending.append(term)
            waiting.insert(term)
        }
    }

    public func clear() { current = [] }

    public var waiting: Bool { !pending.isEmpty || !fixes.isEmpty }

    /// 前に入力した文章と画面の文字を見比べ、利用者が直した言葉を拾う
    public func notice(_ typed: [String], _ text: String) {
        var found = false
        for sentence in typed {
            for fix in ScreenRules.corrections(sentence, text) where !blocked.contains(fix.1) && !fixes.contains(where: { $0 == fix }) {
                fixes.append(fix)
            }
            for term in ScreenRules.kanjiCorrections(sentence, text, r) where !blocked.contains(term) && !kept.contains(term) {
                kept[term] = (r.reading(term) ?? "", today())
                found = true
            }
        }
        if found { save() }
    }

    /// 整えのモデルに渡す、覚えた漢字の言葉（最近使った順）
    public func hints(limit: Int = 20) -> [String] {
        let terms = kept.keys.filter { !blocked.contains($0) && $0.unicodeScalars.contains(where: PolishRules.isKanji) }
        // sorted(key=日, reverse=True) は安定: 同じ日なら元の順のまま
        let sorted = terms.enumerated().sorted { x, y in
            let dx = kept[x.element]!.1.scalars, dy = kept[y.element]!.1.scalars
            return dx != dy ? Py.less(dy, dx) : x.offset < y.offset
        }.map(\.element)
        return Array(sorted.prefix(limit))
    }

    func adopt(_ heard: String, _ term: String, _ asker: ReadingAsker) throws {
        if blocked.contains(term) { return }
        var known = kept[term]?.0 ?? readings[term] ?? ""
        if known.isEmpty && katakanaWord.fullmatch(term) { known = term }
        if known.isEmpty {
            let answer = try asker.generate(system: readingPrompt, user: "<語>\(term)</語>", maxTokens: 32)
            let first = answer.isEmpty ? "" : (Py.splitlines(answer).first ?? "")
            known = ScreenRules.katakana(first)
            if !(2...(3 * term.pyCount)).contains(known.pyCount) { known = "" }
        }
        var forms = ScreenRules.alternates(known)
        if forms.isEmpty { return }
        var single = OrderedDict<String, String>()
        single[term] = forms.joined(separator: "/")
        if ScreenRules.replaceHeard(heard, single, r) != term {
            if PolishRules.distance(heard, forms[0]) > max(3, forms[0].pyCount / 2) { return }
            forms = [forms[0]] + Array(forms.dropFirst().suffix(2)) + [heard]
            single[term] = forms.joined(separator: "/")
            if ScreenRules.replaceHeard(heard, single, r) != term { return }
        }
        let reading = forms.joined(separator: "/")
        readings[term] = reading
        kept[term] = (reading, today())
        save()
    }

    /// 直すのに使う語
    public func usable() -> OrderedDict<String, String> {
        var out = OrderedDict<String, String>()
        for (term, (reading, _)) in kept.items where !blocked.contains(term) { out[term] = reading }
        for term in current {
            let reading = (readings[term].flatMap { $0.isEmpty ? nil : $0 }) ?? (katakanaWord.fullmatch(term) ? term : "")
            if !reading.isEmpty { out[term] = reading }
        }
        return out
    }

    public func fix(_ text: String) -> String {
        let readings = usable()
        if readings.isEmpty { return text }
        var used = Set<String>()
        let out = ScreenRules.replaceHeard(text, readings, r, used: &used)
        let day = today()
        var changed = false
        for t in hints(limit: kept.count) where Py.contains(out.scalars, t.scalars) { used.insert(t) }
        // Python の set の順は決まっていないが、結果（kept の中身）は順によらない。kept に無い語は足した順に並ぶので、表記の順にそろえる
        for term in used.sorted(by: { Py.less($0.scalars, $1.scalars) }) {
            if let k = kept[term], k == (readings[term]!, day) { continue }
            kept[term] = (readings[term]!, day)
            changed = true
        }
        if changed {
            _ = expire()
            save()
        }
        return out
    }

    /// 読みをまだ聞いていない語を1つだけ LLM に聞いて覚える。聞いたら true
    public func learnOne(_ asker: ReadingAsker) throws -> Bool {
        if !fixes.isEmpty {
            let (heard, term) = fixes.removeFirst()
            try adopt(heard, term, asker)
            return true
        }
        while !pending.isEmpty {
            let term = pending.removeFirst()
            if readings.contains(term) || blocked.contains(term) { continue }
            if katakanaWord.fullmatch(term) {
                readings[term] = term
                continue
            }
            let answer = try asker.generate(system: readingPrompt, user: "<語>\(term)</語>", maxTokens: 32)
            let reading = ScreenRules.katakana(answer.isEmpty ? "" : (Py.splitlines(answer).first ?? ""))
            readings[term] = (2...(3 * term.pyCount)).contains(reading.pyCount) ? reading : ""
            while readings.count > screenMemory {
                guard let oldest = readings.keys.first(where: { !kept.contains($0) }) else { break }
                readings[oldest] = nil
            }
            return true
        }
        return false
    }

    public func clearWork() {
        pending.removeAll()
        fixes.removeAll()
    }
}
