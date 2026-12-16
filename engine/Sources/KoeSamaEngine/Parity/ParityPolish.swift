// 整え（Gemma）を、Python のエンジンの答え（engine/parity/polish_cases.py が作る）と比べる
import Foundation

public func parityPolish(folder: URL, llm: URL, dictionary: URL) throws -> Bool {
    let all = try JSON.parse(String(contentsOf: folder.appendingPathComponent("polish.json"), encoding: .utf8))
    guard case .array(let cases)? = all["cases"] else { return false }
    let began = Date()
    let polisher = try Polisher(modelDirectory: llm, readings: Readings(Sudachi(dictionary: dictionary)))
    try polisher.warmUp()
    print("読み込み \(String(format: "%.2f", Date().timeIntervalSince(began)))秒（\(polisher.name)）")
    var same: [String: (Int, Int)] = [:]
    var times: [Double] = [], pyTimes: [Double] = []
    for c in cases {
        let kind = c["kind"]!.string!, text = c["text"]!.string!
        let t0 = Date()
        var got: String, gotRaw = "", gotAccepted = true
        switch kind {
        case "polish":
            var words: [String] = []
            if case .array(let w)? = c["words"] { words = w.compactMap(\.string) }
            let r = try polisher.polish(text, style: c["style"]!.string!, words: words, context: c["context"]!.string!)
            got = r.text; gotRaw = r.rawOutput; gotAccepted = r.accepted
        case "instruct":
            let r = try polisher.instruct(text, c["instruction"]!.string!)
            got = r.text; gotRaw = r.rawOutput; gotAccepted = r.accepted
        default:
            got = try polisher.generate(system: readingPrompt, user: "<語>\(text)</語>", maxTokens: 32)
        }
        times.append(Date().timeIntervalSince(t0))
        pyTimes.append(c["seconds"]!.number!)
        var ok = got == c["out"]!.string!
        if kind != "reading" { ok = ok && gotRaw == c["raw"]!.string! && gotAccepted == (c["accepted"] == .bool(true)) }
        var s = same[kind] ?? (0, 0)
        s.1 += 1
        if ok { s.0 += 1 } else { print("  違い[\(kind)] \(text)\n    py: \(c["out"]!.string!)\n    sw: \(got)") }
        same[kind] = s
    }
    for (k, v) in same.sorted(by: { $0.key < $1.key }) { print("\(k): \(v.0)/\(v.1)") }
    times.sort(); pyTimes.sort()
    print("中央値 Swift \(String(format: "%.3f", times[times.count / 2]))秒 / Python \(String(format: "%.3f", pyTimes[pyTimes.count / 2]))秒、合計 Swift \(String(format: "%.1f", times.reduce(0, +)))秒 / Python \(String(format: "%.1f", pyTimes.reduce(0, +)))秒")
    return same.values.allSatisfy { $0.0 == $0.1 }
}

/// Gemma の点を、Python の値（最初の1語と、prefix を与えた後）と比べる（調べる時だけ使う）
public func parityGemmaLogits(llm: URL, prompt: URL, prefix: URL, first: URL, later: URL) throws {
    let polisher = try Polisher(modelDirectory: llm, readings: Readings(nil))
    func ints(_ u: URL) throws -> [Int] { if case .array(let a) = try JSON.parse(String(contentsOf: u, encoding: .utf8)) { return a.compactMap(\.int) }; return [] }
    let ids = try ints(prompt), pre = try ints(prefix)
    let (l0, l38) = try polisher.logitsAt(ids, prefix: pre)
    for (name, got, want) in [("最初", l0, try loadFloats(first)), ("prefix の後", l38, try loadFloats(later))] {
        var differ = 0, maxDiff: Float = 0
        for i in 0..<min(got.count, want.count) where got[i] != want[i] { differ += 1; maxDiff = max(maxDiff, abs(got[i] - want[i])) }
        print("\(name): 違う値 \(differ)/\(want.count)、最大の差 \(maxDiff)")
    }
    print("チャ \(l38[20599]) チャー \(l38[73754])")
}
