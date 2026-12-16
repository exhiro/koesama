// 前処理（log-mel）を、Python の値と比べる（調べる時だけ使う）
import CPocketFFT
import MLX
import Foundation

public func parityMel(audio: URL, mel: URL, model: URL) throws {
    let m = try HaasModel(directory: model)
    let samples = try loadFloats(audio)
    let want = try loadFloats(mel)
    let (got, _, _) = m.logMel(samples)
    var maxDiff: Float = 0, differ = 0
    for i in 0..<min(got.count, want.count) where got[i] != want[i] {
        differ += 1
        maxDiff = max(maxDiff, abs(got[i] - want[i]))
    }
    print("mel: \(got.count)/\(want.count) 個、違う値 \(differ)、最大の差 \(maxDiff)")
}

/// FFT だけを比べる（in: rows×n の float32、want: rows×(n/2+1) の complex64）
public func parityFFT(input: URL, want: URL, n: Int) throws {
    let x = try loadFloats(input)
    let w = try loadFloats(want)
    let rows = x.count / n
    var out = [Float](repeating: 0, count: rows * (n / 2 + 1) * 2)
    _ = kd_rfft_f32(x, rows, n, &out)
    var differ = 0, maxDiff: Float = 0
    for i in 0..<out.count where out[i] != w[i] { differ += 1; maxDiff = max(maxDiff, abs(out[i] - w[i])) }
    print("FFT: 行 \(rows)、違う値 \(differ)/\(out.count)、最大の差 \(maxDiff)")
}

/// sin / cos を比べる（in: float32、want: sin と cos を交互に）
public func paritySinCos(input: URL, want: URL) throws {
    let x = try loadFloats(input), w = try loadFloats(want)
    var differ = 0
    for i in 0..<x.count {
        if npSinCos(x[i], cosine: false) != w[2 * i] { differ += 1 }
        if npSinCos(x[i], cosine: true) != w[2 * i + 1] { differ += 1 }
    }
    print("sin/cos: 違う値 \(differ)/\(2 * x.count)")
}

/// 前処理・エンコーダ・デコードの時間を測る（調べる時だけ使う）
public func profileASR(folder: URL, model: URL) throws {
    let r = try Recognizer(modelDirectory: model)
    r.warmUp()
    var tm = 0.0, te = 0.0, td = 0.0
    for i in 0..<150 {
        let url = folder.appendingPathComponent("p\(i).f32")
        guard let audio = try? loadFloats(url) else { continue }
        var t0 = Date()
        let (mel, frames, padded) = r.model.logMel(audio)
        tm += Date().timeIntervalSince(t0); t0 = Date()
        let enc = r.model.encode(mel, frames: frames, padded: padded)
        te += Date().timeIntervalSince(t0); t0 = Date()
        _ = r.decodeDual(enc, nil, 0)
        td += Date().timeIntervalSince(t0)
    }
    print(String(format: "前処理 %.2f秒、エンコーダ %.2f秒、デコード %.2f秒", tm, te, td))
}

/// デコードの1歩の時間と、重みを名前で引く時間を測る
public func profileStep(model: URL) throws {
    let m = try HaasModel(directory: model)
    let enc = MLXArray.zeros([10, m.config.d_model], dtype: .bfloat16)
    var state = m.initState()
    for _ in 0..<20 { state = m.step(enc, 0, 5, state).1 }
    var t0 = Date()
    for i in 0..<500 { state = m.step(enc, i % 10, 5, state).1 }
    let step = Date().timeIntervalSince(t0) / 500
    t0 = Date()
    var n = 0
    for _ in 0..<500 {
        for i in 0..<m.config.pred_layers {
            let prefix = "decoder.prediction.dec_rnn.layers.\(i)"
            for s in [".q_proj", ".k_proj", ".v_proj", ".f_proj.0", ".f_proj.1", ".b_proj", ".g_proj.0", ".g_proj.1", ".o_proj"] { n += m.p(prefix + s + ".weight").ndim }
        }
    }
    print(String(format: "1歩 %.3fms、名前で引く %.4fms（%d）", step * 1000, Date().timeIntervalSince(t0) / 500 * 1000, n))
}
