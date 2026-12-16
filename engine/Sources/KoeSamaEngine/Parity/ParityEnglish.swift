// 英語の認識を、Python のエンジンの答え（engine/parity/english_cases.py が作る）と比べる
import Foundation
import MLX

public func parityEnglish(folder: URL, model: URL) throws -> Bool {
    let began = Date()
    let english = try English(modelDirectory: model)
    print("読み込み \(String(format: "%.2f", Date().timeIntervalSince(began)))秒")
    var ok = true
    for (name, mine) in [("filterbank", slaneyMelFilterbank(sampleRate: 16000, nFFT: 512, nMels: 128)), ("window", hanningPeriodic(400).map { Float($0) })] {
        let want = try loadFloats(folder.appendingPathComponent(name + ".f32"))
        let differ = zip(mine, want).filter { $0 != $1 }.count + abs(mine.count - want.count)
        print("\(name): 違う値 \(differ)/\(want.count)")
        if differ != 0 { ok = false }
    }
    guard case .array(let items) = try JSON.parse(String(contentsOf: folder.appendingPathComponent("english.json"), encoding: .utf8)) else { return false }
    var same = 0
    var times: [Double] = [], pyTimes: [Double] = []
    for c in items {
        let audio = try loadFloats(folder.appendingPathComponent(c["file"]!.string!))
        let r = english.read(audio)
        times.append(r.seconds); pyTimes.append(c["seconds"]!.number!)
        if r.text == c["text"]!.string! { same += 1 } else { print("  違い[\(c["file"]!.string!)]\n    py: \(c["text"]!.string!)\n    sw: \(r.text)") }
    }
    times.sort(); pyTimes.sort()
    print("英語の認識: \(same)/\(items.count)")
    print("中央値 Swift \(String(format: "%.3f", times[times.count / 2]))秒 / Python \(String(format: "%.3f", pyTimes[pyTimes.count / 2]))秒")
    return ok && same == items.count
}

/// 英語の前処理とエンコーダの出力を、Python の値と比べる（調べる時だけ使う）
public func parityEnglishStages(folder: URL, model: URL, names: [String]) throws {
    let english = try English(modelDirectory: model)
    for name in names {
        let audio = try loadFloats(folder.appendingPathComponent(name + ".f32"))
        let mel = english.logMel(audio)
        let (enc, _) = english.encode(mel)
        for (label, got, want) in [("mel", mel.asType(.float32).asArray(Float.self), try loadFloats(folder.appendingPathComponent(name + ".mel"))),
                                   ("enc", enc.asType(.float32).asArray(Float.self), try loadFloats(folder.appendingPathComponent(name + ".enc")))] {
            var differ = 0, maxDiff: Float = 0, nan = 0
            for i in 0..<min(got.count, want.count) where got[i] != want[i] { differ += 1; if got[i].isNaN { nan += 1 } else { maxDiff = max(maxDiff, abs(got[i] - want[i])) } }
            print("\(name) \(label): \(got.count)/\(want.count) 個、違う値 \(differ)、NaN \(nan)、最大の差 \(maxDiff)、dtype \(label == "mel" ? mel.dtype : enc.dtype)")
        }
    }
}

/// 英語の前処理を、段ごとに Python の値と比べる（調べる時だけ使う）
public func parityEnglishMelSteps(folder: URL, model: URL, name: String) throws {
    let e = try English(modelDirectory: model)
    let audio = try loadFloats(folder.appendingPathComponent(name + ".f32"))
    let n = audio.count
    var x = MLXArray(audio)
    x = concatenated([x[..<1], x[1...] - 0.97 * x[..<(n - 1)]], axis: 0)
    func cmp(_ label: String, _ a: MLXArray, _ file: String) throws {
        let got = a.asType(.float32).asArray(Float.self), want = try loadFloats(folder.appendingPathComponent(file))
        var d = 0; var m: Float = 0
        for i in 0..<min(got.count, want.count) where got[i] != want[i] { d += 1; m = max(m, abs(got[i] - want[i])) }
        print("\(label): \(got.count)/\(want.count)、違う値 \(d)、最大の差 \(m)")
    }
    try cmp("pre-emphasis", x, "st_pre.f32")
    let pad = 256
    let prefix = x[1 ..< (pad + 1)][.stride(by: -1)], suffix = x[(n - pad - 1) ..< (n - 1)][.stride(by: -1)]
    x = concatenated([prefix, x, suffix])
    let t = (n + 512 - 400 + 160) / 160
    x = concatenated([x, MLXArray.zeros([512], dtype: .float32)])
    let spec = MLXFFT.rfft(asStrided(x, [t, 512], strides: [160, 1]) * e.window, axis: -1)
    try cmp("FFT", spec.view(dtype: .float32), "st_fft.f32")
    let mag = abs(spec.view(dtype: .float32))
    let y = pow(mag[.ellipsis, .stride(from: 0, by: 2)] + mag[.ellipsis, .stride(from: 1, by: 2)], 2.0)
    try cmp("power", y, "st_pow.f32")
    let sum = mag[.ellipsis, .stride(from: 0, by: 2)] + mag[.ellipsis, .stride(from: 1, by: 2)]
    try cmp("足し算", sum, "st_sum.f32")
    let ys = MLXArray(try loadFloats(folder.appendingPathComponent("st_sum.f32")), [t, 257])
    try cmp("Python の和からの power", pow(ys, 2.0), "st_pow.f32")
    try cmp("Python の和からの power（配列で 2）", pow(ys, MLXArray(Float(2))), "st_pow.f32")
    try cmp("y*y", ys * ys, "st_pow.f32")
    print("既定の装置: \(Device.defaultDevice())")
    try cmp("GPU で power", pow(ys, 2.0, stream: .gpu), "st_pow.f32")
    try cmp("CPU で power", pow(ys, 2.0, stream: .cpu), "st_pow.f32")
    try Data(pow(ys, 2.0).asArray(Float.self).withUnsafeBufferPointer { Data(buffer: $0) }).write(to: folder.appendingPathComponent("sw_pow.f32"))
}
