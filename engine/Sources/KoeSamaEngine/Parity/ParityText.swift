// 文字の処理を、Python のエンジンの答え（engine/parity/text_cases.py が作る）と比べる
import Foundation
import MLX

public func parityText(cases url: URL, dictionary: URL) throws -> Bool {
    guard let sudachi = Sudachi(dictionary: dictionary) else { print("辞書を開けません: \(dictionary.path)"); return false }
    let r = Readings(sudachi)
    let all = try JSON.parse(String(contentsOf: url, encoding: .utf8))
    func list(_ key: String) -> [[JSON]] {
        guard case .array(let items)? = all[key] else { return [] }
        return items.map { if case .array(let x) = $0 { return x }; return [] }
    }
    func strings(_ j: JSON) -> [String] {
        if case .array(let x) = j { return x.compactMap(\.string) }
        return []
    }
    var ok = true
    func report(_ name: String, _ same: Int, _ total: Int, _ firstDiffs: [String]) {
        print("\(name): \(same)/\(total)")
        for d in firstDiffs.prefix(5) { print("  " + d) }
        if same != total { ok = false }
    }
    func clip(_ s: String) -> String { s.pyCount > 60 ? String(s.scalars.prefix(60)) + "…" : s }

    // 読み
    var same = 0, diffs: [String] = []
    let reading = list("reading")
    for c in reading {
        let got = r.reading(c[0].string!)
        if got == c[1].string { same += 1 } else { diffs.append("\(clip(c[0].string!)) py=\(c[1].string ?? "nil") sw=\(got ?? "nil")") }
    }
    report("読み", same, reading.count, diffs)

    // 語の区切り・品詞・未知語
    same = 0; diffs = []
    let tokens = list("tokens")
    for c in tokens {
        let got = r.tokenize(c[0].string!)
        guard case .array(let want) = c[1] else { continue }
        let match = got.count == want.count && zip(got, want).allSatisfy { m, w in
            guard case .array(let f) = w else { return false }
            return m.surface == f[0].string && m.reading == f[1].string && m.pos == strings(f[2]) && m.oov == f[3].bool
        }
        if match { same += 1 } else { diffs.append(clip(c[0].string!)) }
    }
    report("語の区切り", same, tokens.count, diffs)

    // 数字の直し
    same = 0; diffs = []
    let digits = list("digits")
    for c in digits {
        let got = PolishRules.fixDigitWords(c[0].string!, r)
        if got == c[1].string { same += 1 } else { diffs.append("\(clip(c[0].string!)) py=\(clip(c[1].string!)) sw=\(clip(got))") }
    }
    report("数字の直し", same, digits.count, diffs)

    // 語彙
    var entries: [String] = []
    if case .array(let e)? = all["vocab_entries"] { entries = e.compactMap(\.string) }
    let vocabulary = try Vocabulary.parse(entries)
    same = 0; diffs = []
    let vf = list("vocab_format")
    for c in vf {
        let got = vocabulary.format(c[0].string!)
        let found = vocabulary.find(c[0].string!).map { JSON.array([.int($0.0), .int($0.1), .string($0.2)]) }
        if got == c[1].string && JSON.array(found) == c[2] { same += 1 } else { diffs.append("\(clip(c[0].string!)) py=\(clip(c[1].string!)) sw=\(clip(got))") }
    }
    report("語彙の置き換え", same, vf.count, diffs)

    same = 0; diffs = []
    let sp = list("spellings")
    for c in sp {
        let got = Vocabulary.spellings(Vocabulary.clean(c[0].string!), strings(c[1]).map(Vocabulary.clean))
        if got == strings(c[2]) { same += 1 } else { diffs.append("\(c[0].string!) py=\(strings(c[2])) sw=\(got)") }
    }
    report("後押しのつづり", same, sp.count, diffs)

    // 句読点の取り入れ
    same = 0; diffs = []
    let merge = list("merge")
    for c in merge {
        let a = c[0].string!, b = c[1].string!
        let fixed = PolishRules.mergePunctuation(a, b, fixWords: true, r)
        let plain = PolishRules.mergePunctuation(a, b, fixWords: false, r)
        if fixed == c[2].string && plain == c[3].string { same += 1 } else {
            diffs.append("\(clip(a))\n    py=\(clip(c[2].string!))\n    sw=\(clip(fixed))")
        }
    }
    report("句読点の取り入れ", same, merge.count, diffs)

    same = 0; diffs = []
    let g = list("guarded")
    for c in g {
        let got = guarded(c[0].string!, c[1].string!, vocabulary)
        if got == c[2].string { same += 1 } else { diffs.append("\(clip(c[0].string!)) py=\(clip(c[2].string!)) sw=\(clip(got))") }
    }
    report("後押しの仕上げ", same, g.count, diffs)

    // 声のコマンド
    var set = CommandSet()
    if case .array(let cs)? = all["commands"], case .array(let pairs) = cs[0] {
        for p in pairs { if case .array(let kv) = p { set.commands[kv[0].string!] = kv[1].string! } }
        set.keyword = strings(cs[1])
    }
    same = 0; diffs = []
    let split = list("split")
    for c in split {
        let (body, instruction) = PolishRules.splitCommand(c[0].string!, set.commands, set.keyword)
        let parts = PolishRules.splitKeyword(c[0].string!, set.keyword)
        let wantParts: (String, String)? = c[3].isNull ? nil : (strings(c[3])[0], strings(c[3])[1])
        if body == c[1].string && instruction == c[2].string && parts?.0 == wantParts?.0 && parts?.1 == wantParts?.1 { same += 1 } else {
            diffs.append("\(clip(c[0].string!)) py=(\(clip(c[1].string!)), \(c[2].string ?? "nil")) sw=(\(clip(body)), \(instruction ?? "nil"))")
        }
    }
    report("声のコマンド", same, split.count, diffs)

    // 画面の語
    same = 0; diffs = []
    let terms = list("screen_terms")
    for c in terms {
        let got = ScreenRules.screenTerms(c[0].string!, r)
        if got == strings(c[1]) { same += 1 } else { diffs.append("\(clip(c[0].string!)) py=\(strings(c[1])) sw=\(got)") }
    }
    report("画面から抜く語", same, terms.count, diffs)

    same = 0; diffs = []
    let corr = list("corrections")
    for c in corr {
        let got = ScreenRules.corrections(c[0].string!, c[1].string!).map { JSON.array([.string($0.0), .string($0.1)]) }
        if JSON.array(got) == c[2] { same += 1 } else { diffs.append("\(clip(c[0].string!)) py=\(c[2].text) sw=\(JSON.array(got).text)") }
    }
    report("利用者の直し（カタカナ）", same, corr.count, diffs)

    same = 0; diffs = []
    let kanji = list("kanji")
    for c in kanji {
        let got = ScreenRules.kanjiCorrections(c[0].string!, c[1].string!, r)
        if got == strings(c[2]) { same += 1 } else { diffs.append("\(clip(c[0].string!)) py=\(strings(c[2])) sw=\(got)") }
    }
    report("利用者の直し（漢字）", same, kanji.count, diffs)

    var readings = OrderedDict<String, String>()
    if case .array(let rs)? = all["readings"] { for p in rs { let kv = strings(p); readings[kv[0]] = kv[1] } }
    same = 0; diffs = []
    let rep = list("replace")
    for c in rep {
        var used = Set<String>()
        let got = ScreenRules.replaceHeard(c[0].string!, readings, r, used: &used)
        if got == c[1].string && used.sorted() == strings(c[2]).sorted() { same += 1 } else { diffs.append("\(clip(c[0].string!)) py=\(clip(c[1].string!)) sw=\(clip(got))") }
    }
    report("カタカナ語の置き換え", same, rep.count, diffs)
    return ok
}
