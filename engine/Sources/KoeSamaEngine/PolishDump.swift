// 2.0 の試し: 整えの結果を書き出す（読み込み方を替える前後で比べる）
import Foundation
import MLX

public func polishDump(llm: URL, dictionary: URL, input: URL, output: URL) throws {
    let polisher = try Polisher(modelDirectory: llm, readings: Readings(Sudachi(dictionary: dictionary)))
    try polisher.warmUp()
    print("画像も読める形: \(polisher.canSeeImages)、使用中 \(String(format: "%.2f", Double(GPU.activeMemory) / 1e9))GB、プロセス \(String(format: "%.2f", footprint()))GB")
    let cases = try JSONSerialization.jsonObject(with: Data(contentsOf: input)) as! [[String: String]]
    var out: [[String: Any]] = []
    let t0 = Date()
    for c in cases {
        let r = c["kind"] == "instruct"
            ? try polisher.instruct(c["text"]!, c["instruction"]!)
            : try polisher.polish(c["text"]!, style: c["style"]!)
        out.append(["text": r.text, "raw": r.rawOutput, "accepted": r.accepted])
    }
    print("\(cases.count)件 \(String(format: "%.1f", Date().timeIntervalSince(t0)))秒")
    try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]).write(to: output)
}
