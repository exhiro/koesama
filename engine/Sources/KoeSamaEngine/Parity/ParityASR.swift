// 日本語の認識を、Python のエンジンの答え（engine/parity/asr_cases.py が作る）と比べる
import Foundation
import MLX

func loadFloats(_ url: URL) throws -> [Float] {
    let d = try Data(contentsOf: url)
    return d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
}

public func parityASR(folder: URL, model: URL) throws -> Bool {
    let all = try JSON.parse(String(contentsOf: folder.appendingPathComponent("asr.json"), encoding: .utf8))
    func items(_ key: String) -> [JSON] { if case .array(let x)? = all[key] { return x }; return [] }
    func ints(_ j: JSON) -> [Int] { if case .array(let x) = j { return x.compactMap(\.int) }; return [] }
    var ok = true
    let vocabulary = try Vocabulary.parse(items("vocab").compactMap(\.string))
    let began = Date()
    let recognizer = try Recognizer(modelDirectory: model, vocabulary: vocabulary)
    recognizer.warmUp()
    print("読み込み \(String(format: "%.2f", Date().timeIntervalSince(began)))秒")

    var same = 0, total = 0
    for c in items("encode") {
        guard case .array(let x) = c else { continue }
        total += 1
        let got = recognizer.tokenizer.encode(x[0].string!)
        if got == ints(x[1]) { same += 1 } else if total - same <= 5 { print("  違い: \(x[0].string!.debugDescription) py=\(ints(x[1])) sw=\(got)") }
    }
    print("トークンへの分け方: \(same)/\(total)")
    if same != total { ok = false }

    same = 0; total = 0
    for c in items("forms") {
        guard case .array(let x) = c, case .array(let want) = x[1] else { continue }
        total += 1
        let got = wordForms(recognizer.tokenizer, x[0].string!)
        if got == want.map(ints) { same += 1 } else { print("  違い: \(x[0].string!) py=\(want.map(ints)) sw=\(got)") }
    }
    print("後押しのトークン列: \(same)/\(total)")
    if same != total { ok = false }

    same = 0; total = 0
    for c in items("split") {
        guard case .array(let x) = c, case .array(let spans) = x[1] else { continue }
        total += 1
        let audio = try loadFloats(folder.appendingPathComponent(x[0].string!))
        let got = splitAtQuietPoints(audio).map { [$0.0, $0.1] }
        if got == spans.map(ints) { same += 1 } else { print("  違い: \(x[0].string!) py=\(spans.map(ints)) sw=\(got)") }
    }
    print("長い音声の分け方: \(same)/\(total)")
    if same != total { ok = false }

    same = 0; total = 0
    var times: [Double] = [], pyTimes: [Double] = []
    var boostedCases = 0, boostedSame = 0
    for c in items("readings") {
        total += 1
        let audio = try loadFloats(folder.appendingPathComponent(c["file"]!.string!))
        let r = recognizer.read(audio)
        times.append(r.seconds)
        pyTimes.append(c["seconds"]!.number!)
        let match = r.text == c["text"]!.string && r.plain == c["plain"]!.string && r.boosted == c["boosted"]!.string
        if c["plain"]!.string != c["boosted"]!.string { boostedCases += 1; if match { boostedSame += 1 } }
        if match { same += 1 } else {
            print("  違い[\(c["file"]!.string!)]\n    py: \(c["text"]!.string!) / \(c["boosted"]!.string!)\n    sw: \(r.text) / \(r.boosted)")
        }
    }
    times.sort(); pyTimes.sort()
    print("認識: \(same)/\(total)（後押しで変わったもの \(boostedSame)/\(boostedCases)）")
    print("中央値 Swift \(String(format: "%.3f", times[times.count / 2]))秒 / Python \(String(format: "%.3f", pyTimes[pyTimes.count / 2]))秒、合計 Swift \(String(format: "%.1f", times.reduce(0, +)))秒 / Python \(String(format: "%.1f", pyTimes.reduce(0, +)))秒")
    if same != total { ok = false }
    return ok
}
