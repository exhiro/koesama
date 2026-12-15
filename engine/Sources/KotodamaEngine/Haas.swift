// 日本語の音声認識 Haas-ja-v1.0（Apache-2.0、Third Intelligence）を MLX で動かす。
// haas-ja-local（Apache-2.0、Basyauma Technologies LLC）の mlx_model.py・features.py・decode.py を Swift に写したもの。
// 計算の段取り（bf16 と float32 の使い分け、addmm、numpy と同じ精度の前処理）まで同じにして、Python 版と同じトークン列になる
// （録音で確かめた。比べ方は engine/parity/）。
import Accelerate
import CPocketFFT
import Foundation
import MLX
import MLXNN

struct HaasConfig: Decodable {
    let sample_rate, n_fft, win_length, hop_length, n_mels, pad_to: Int
    let d_model, n_layers, n_heads, ff_expansion, conv_kernel_size, subsampling_factor, subsampling_channels: Int
    let pred_hidden, pred_layers, kda_heads, kda_head_dim, kda_conv_size, joint_hidden, vocab_size: Int
    let durations: [Int]
    let max_symbols: Int
    var blank: Int { vocab_size }
    var stages: Int { Int(log2(Double(subsampling_factor))) }
    func encodedLength(_ n: Int) -> Int { var n = n; for _ in 0 ..< stages { n = (n + 1) / 2 }; return n }
}

let encoderFloat32Parts: Set<String> = ["norm_feed_forward1", "norm_self_att", "norm_conv", "norm_feed_forward2", "norm_out", "batch_norm"]

public final class HaasModel: @unchecked Sendable {
    let config: HaasConfig
    let w: [String: MLXArray]
    let window: [Float]
    let fb: [Float]  // [n_mels, n_fft/2+1]
    let compute: DType = .bfloat16

    public init(directory: URL) throws {
        config = try JSONDecoder().decode(HaasConfig.self, from: Data(contentsOf: directory.appendingPathComponent("config.json")))
        let raw = try loadArrays(url: directory.appendingPathComponent("model.safetensors"))
        var weights: [String: MLXArray] = [:]
        for (key, value) in raw {
            let parts = Set(key.split(separator: ".").map(String.init))
            let dtype: DType = key.hasPrefix("encoder.") && parts.isDisjoint(with: encoderFloat32Parts) ? .bfloat16 : .float32
            weights[key] = value.asType(dtype)
        }
        eval(Array(weights.values))
        w = weights
        window = weights["preprocessor.featurizer.window"]!.asType(.float32).asArray(Float.self)
        fb = weights["preprocessor.featurizer.fb"]!.asType(.float32).asArray(Float.self)
        // Metal のバッファのキャッシュの上限（1GiB）。発話ごとに長さが違うと、上限なしではキャッシュが増え続ける
        if Memory.cacheLimit > 1 << 30 { Memory.cacheLimit = 1 << 30 }
    }

    // MARK: 前処理（numpy の features.log_mel と同じ段取り。FFT は numpy と同じ pocketfft の float32）

    func logMel(_ x: [Float]) -> (mel: [Float], frames: Int, padded: Int) {
        let c = config
        let nFFT = c.n_fft, hop = c.hop_length, bins = nFFT / 2 + 1
        let nFrames = x.count <= 0 ? 0 : (x.count + 2 * (nFFT / 2) - nFFT) / hop
        if nFrames == 0 { return ([], 0, 0) }
        // (1) pre-emphasis（float32）
        var y = [Float](repeating: 0, count: x.count)
        y[0] = x[0]
        for i in 1 ..< x.count { y[i] = x[i] - Float(0.97) * x[i - 1] }
        // (2) 両端に n_fft/2 の 0
        let pad = nFFT / 2
        var padded = [Float](repeating: 0, count: x.count + 2 * pad)
        for i in 0 ..< x.count { padded[pad + i] = y[i] }
        // (3) フレーム化し、窓を n_fft 点の真ん中に置いて掛ける
        let stftFrames = nFrames + 1
        let left = (nFFT - c.win_length) / 2
        var fullWindow = [Float](repeating: 0, count: nFFT)
        for i in 0 ..< c.win_length { fullWindow[left + i] = window[i] }
        var frames = [Float](repeating: 0, count: stftFrames * nFFT)
        for f in 0 ..< stftFrames {
            for i in 0 ..< nFFT { frames[f * nFFT + i] = padded[f * hop + i] * fullWindow[i] }
        }
        var spec = [Float](repeating: 0, count: stftFrames * bins * 2)
        _ = kd_rfft_f32(frames, stftFrames, nFFT, &spec)
        // (4) パワー → mel → log（float32）
        var power = [Float](repeating: 0, count: stftFrames * bins)  // [frames, bins]
        for i in 0 ..< power.count {
            let re = spec[2 * i], im = spec[2 * i + 1]
            let r2 = re * re, i2 = im * im
            power[i] = r2 + i2
        }
        var mel = [Float](repeating: 0, count: c.n_mels * stftFrames)
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(c.n_mels), Int32(stftFrames), Int32(bins), 1, fb, Int32(bins), power, Int32(bins), 0, &mel, Int32(stftFrames))
        let guardValue = Float(pow(2.0, -24.0))
        for i in 0 ..< mel.count { mel[i] = logf(mel[i] + guardValue) }
        // (5) mel ごとの正規化（有効なフレームだけ、不偏標準偏差。numpy と同じく倍精度の対ごとの足し算）
        let paddedFrames = (stftFrames + c.pad_to - 1) / c.pad_to * c.pad_to
        var out = [Float](repeating: 0, count: c.n_mels * paddedFrames)
        if nFrames >= 2 {
            var row = [Double](repeating: 0, count: nFrames)
            var dev = [Double](repeating: 0, count: nFrames)
            for m in 0 ..< c.n_mels {
                for t in 0 ..< nFrames { row[t] = Double(mel[m * stftFrames + t]) }
                let mean = npSum64(row[...]) / Double(nFrames)
                for t in 0 ..< nFrames { let d = row[t] - mean; dev[t] = d * d }
                let std = (npSum64(dev[...]) / Double(nFrames - 1)).squareRoot()
                for t in 0 ..< nFrames {
                    out[m * paddedFrames + t] = Float((Double(mel[m * stftFrames + t]) - mean) / (std + 1e-5))
                }
            }
        }
        return (out, nFrames, paddedFrames)
    }

    // MARK: 部品

    func p(_ key: String) -> MLXArray { w[key]! }

    func linear(_ x: MLXArray, _ prefix: String, bias: Bool) -> MLXArray {
        // mlx.nn.Linear と同じく、偏りがあれば addmm（掛けて足すのを1回で。bf16 の丸めが変わる）
        if bias { return addMM(p(prefix + ".bias"), x, p(prefix + ".weight").T) }
        return matmul(x, p(prefix + ".weight").T)
    }

    func layerNorm(_ x: MLXArray, _ prefix: String) -> MLXArray {
        MLXFast.layerNorm(x.asType(.float32), weight: p(prefix + ".weight"), bias: p(prefix + ".bias"), eps: 1e-5).asType(x.dtype)
    }

    func timeMask(_ x: MLXArray, _ length: Int) -> MLXArray {
        (MLXArray(0 ..< x.dim(1)) .< length).asType(x.dtype)[.newAxis, 0..., .newAxis, .newAxis]
    }

    func preEncode(_ mel: MLXArray, _ n: Int) -> MLXArray {
        // mel [1,T,F] → [1,T,F,1]
        var x = mel[0..., 0..., 0..., .newAxis]
        var length = n
        // (種類, 添字, stride, groups)。torch の Sequential と同じ並び
        enum Layer { case conv(Int, Int, Int), relu }
        var layers: [Layer] = [.conv(0, 2, 1), .relu]
        var index = 2
        for _ in 0 ..< (config.stages - 1) {
            layers += [.conv(index, 2, config.subsampling_channels), .conv(index + 1, 1, 1), .relu]
            index += 3
        }
        for layer in layers {
            x = x * timeMask(x, length)
            switch layer {
            case .relu:
                x = relu(x)
            case .conv(let i, let stride, let groups):
                let weight = p("encoder.pre_encode.conv.\(i).weight")
                let k = weight.dim(1)
                let padding = k == 3 ? 1 : 0
                x = conv2d(x, weight, stride: .init(stride), padding: .init(padding), groups: groups) + p("encoder.pre_encode.conv.\(i).bias")
                if stride != 1 { length = (length + 2 * padding - k) / stride + 1 }
            }
        }
        x = x * timeMask(x, length)
        let b = x.dim(0), t = x.dim(1)
        x = x.transposed(0, 1, 3, 2).reshaped(b, t, -1)
        return linear(x, "encoder.pre_encode.out", bias: true)
    }

    func relPositional(_ t: Int, _ d: Int, _ dtype: DType) -> MLXArray {
        var pe = [Float](repeating: 0, count: (2 * t - 1) * d)
        let scale = Float(-(log(10000.0) / Double(d)))
        for row in 0 ..< (2 * t - 1) {
            let pos = Float(t - 1 - row)
            for j in stride(from: 0, to: d, by: 2) {
                let div = expf(Float(j) * scale)
                pe[row * d + j] = npSinCos(pos * div, cosine: false)
                pe[row * d + j + 1] = npSinCos(pos * div, cosine: true)
            }
        }
        return MLXArray(pe, [1, 2 * t - 1, d]).asType(dtype)
    }

    func relShift(_ x: MLXArray) -> MLXArray {
        let b = x.dim(0), h = x.dim(1), q = x.dim(2), pl = x.dim(3)
        var y = padded(x, widths: [.init(0), .init(0), .init(0), .init((1, 0))])
        y = y.reshaped(b, h, -1, q)
        return y[0..., 0..., 1...].reshaped(b, h, q, pl)
    }

    func attention(_ x: MLXArray, _ pos: MLXArray, _ prefix: String) -> MLXArray {
        let b = x.dim(0), t = x.dim(1), d = x.dim(2)
        let h = config.n_heads, dk = d / h
        let q = linear(x, prefix + ".linear_q", bias: false).reshaped(b, t, h, dk).transposed(0, 2, 1, 3)
        let k = linear(x, prefix + ".linear_k", bias: false).reshaped(b, t, h, dk).transposed(0, 2, 1, 3)
        let v = linear(x, prefix + ".linear_v", bias: false).reshaped(b, t, h, dk).transposed(0, 2, 1, 3)
        let pp = linear(pos, prefix + ".linear_pos", bias: false).reshaped(pos.dim(0), -1, h, dk).transposed(0, 2, 1, 3)
        let qu = q + p(prefix + ".pos_bias_u")[.newAxis, 0..., .newAxis, 0...]
        let qv = q + p(prefix + ".pos_bias_v")[.newAxis, 0..., .newAxis, 0...]
        let ac = matmul(qu, k.transposed(0, 1, 3, 2))
        let bd = relShift(matmul(qv, pp.transposed(0, 1, 3, 2)))[.ellipsis, ..<t]
        let scores = (ac + bd) / Float(Double(dk).squareRoot())
        let attn = softmax(scores.asType(.float32), axis: -1).asType(v.dtype)
        let out = matmul(attn, v).transposed(0, 2, 1, 3).reshaped(b, t, d)
        return linear(out, prefix + ".linear_out", bias: false)
    }

    func feedForward(_ x: MLXArray, _ prefix: String) -> MLXArray {
        linear(silu(linear(x, prefix + ".linear1", bias: false)), prefix + ".linear2", bias: false)
    }

    func convModule(_ x: MLXArray, _ prefix: String) -> MLXArray {
        let parts = conv1d(x, p(prefix + ".pointwise_conv1.weight")).split(parts: 2, axis: -1)
        var y = parts[0] * sigmoid(parts[1])
        let k = config.conv_kernel_size
        y = conv1d(y, p(prefix + ".depthwise_conv.weight"), padding: (k - 1) / 2, groups: config.d_model)
        let bn = prefix + ".batch_norm"
        var z = (y.asType(.float32) - p(bn + ".running_mean")) * rsqrt(p(bn + ".running_var") + Float(1e-5))
        z = z * p(bn + ".weight") + p(bn + ".bias")
        y = silu(z.asType(y.dtype))
        return conv1d(y, p(prefix + ".pointwise_conv2.weight"))
    }

    func encode(_ melRows: [Float], frames: Int, padded: Int) -> MLXArray {
        // mel [n_mels, T_pad] → [1, T_pad, n_mels]
        let mel = MLXArray(melRows, [config.n_mels, padded]).asType(compute).T[.newAxis]
        var x = preEncode(mel, frames)
        x = x[0..., ..<config.encodedLength(frames)]
        let pos = relPositional(x.dim(1), config.d_model, x.dtype)
        x = x * Float(Double(config.d_model).squareRoot())
        for i in 0 ..< config.n_layers {
            let l = "encoder.layers.\(i)"
            var r = x + 0.5 * feedForward(layerNorm(x, l + ".norm_feed_forward1"), l + ".feed_forward1")
            r = r + attention(layerNorm(r, l + ".norm_self_att"), pos, l + ".self_attn")
            r = r + convModule(layerNorm(r, l + ".norm_conv"), l + ".conv")
            r = r + 0.5 * feedForward(layerNorm(r, l + ".norm_feed_forward2"), l + ".feed_forward2")
            x = layerNorm(r, l + ".norm_out")
        }
        let enc = x[0]
        eval(enc)
        return enc
    }

    // MARK: 予測ネットワーク（KDA、float32）

    struct LayerState { var s: MLXArray; var q: MLXArray; var k: MLXArray; var v: MLXArray }

    func initState() -> [LayerState] {
        let c = config, d = c.kda_heads * c.kda_head_dim
        return (0 ..< c.pred_layers).map { _ in
            LayerState(
                s: MLXArray.zeros([1, c.kda_heads, c.kda_head_dim, c.kda_head_dim], dtype: .float32),
                q: MLXArray.zeros([1, d, c.kda_conv_size], dtype: .float32),
                k: MLXArray.zeros([1, d, c.kda_conv_size], dtype: .float32),
                v: MLXArray.zeros([1, d, c.kda_conv_size], dtype: .float32))
        }
    }

    func shortConv(_ h: MLXArray, _ weight: MLXArray, _ cache: MLXArray) -> (MLXArray, MLXArray) {
        let seq = concatenated([cache[0..., 0..., 1...], h[0..., 0..., .newAxis]], axis: -1)
        let y = (seq * weight[0..., 0..., 0]).sum(axis: -1)
        return (silu(y), seq)
    }

    func kda(_ x: MLXArray, _ state: LayerState, _ prefix: String) -> (MLXArray, LayerState) {
        let h = config.kda_heads, kd = config.kda_head_dim
        var (q, qc) = shortConv(linear(x, prefix + ".q_proj", bias: false), p(prefix + ".q_conv1d.weight"), state.q)
        var (k, kc) = shortConv(linear(x, prefix + ".k_proj", bias: false), p(prefix + ".k_conv1d.weight"), state.k)
        var (v, vc) = shortConv(linear(x, prefix + ".v_proj", bias: false), p(prefix + ".v_conv1d.weight"), state.v)
        q = q.reshaped(1, h, kd)
        k = k.reshaped(1, h, kd)
        v = v.reshaped(1, h, kd)
        q = q * rsqrt((q * q).sum(axis: -1, keepDims: true) + Float(1e-6)) * Float(pow(Double(kd), -0.5))
        k = k * rsqrt((k * k).sum(axis: -1, keepDims: true) + Float(1e-6))
        let g = linear(linear(x, prefix + ".f_proj.0", bias: false), prefix + ".f_proj.1", bias: false).reshaped(1, h, kd)
        let gk = -exp(p(prefix + ".A_log"))[.newAxis, 0..., .newAxis] * softplus(g + p(prefix + ".dt_bias").reshaped(h, kd))
        let beta = sigmoid(linear(x, prefix + ".b_proj", bias: false))
        var s = state.s * exp(gk)[0..., 0..., .newAxis, 0...]
        let vNew = (v - (s * k[0..., 0..., .newAxis, 0...]).sum(axis: -1)) * beta[.ellipsis, .newAxis]
        s = s + vNew[.ellipsis, .newAxis] * k[0..., 0..., .newAxis, 0...]
        var o = (s * q[0..., 0..., .newAxis, 0...]).sum(axis: -1)
        let gate = linear(linear(x, prefix + ".g_proj.0", bias: false), prefix + ".g_proj.1", bias: true).reshaped(1, h, kd)
        o = o * rsqrt(mean(o * o, axis: -1, keepDims: true) + Float(1e-5)) * p(prefix + ".o_norm.weight")
        o = o * sigmoid(gate)
        let y = linear(o.reshaped(1, h * kd), prefix + ".o_proj", bias: false)
        return (y, LayerState(s: s, q: qc, k: kc, v: vc))
    }

    func step(_ enc: MLXArray, _ t: Int, _ token: Int, _ state: [LayerState]) -> ([Float], [LayerState]) {
        var x = p("decoder.prediction.embed.weight")[MLXArray([Int32(token)])]
        var next: [LayerState] = []
        for i in 0 ..< config.pred_layers {
            let (y, s) = kda(layerNorm(x, "decoder.prediction.dec_rnn.norms.\(i)"), state[i], "decoder.prediction.dec_rnn.layers.\(i)")
            x = x + y
            next.append(s)
        }
        let g = layerNorm(x, "decoder.prediction.dec_rnn.final_norm")
        let f = enc[t][.newAxis].asType(.float32)
        var j = linear(f, "joint.enc", bias: true) + linear(g, "joint.pred", bias: true)
        j = linear(relu(j), "joint.joint_net.2", bias: true)[0]
        eval([j] + next.flatMap { [$0.s, $0.q, $0.k, $0.v] })
        return (j.asArray(Float.self), next)
    }

    func greedy(_ enc: MLXArray) -> [Int] {
        let nVocab = config.vocab_size + 1
        let total = enc.dim(0)
        var state = initState()
        var last = config.blank, symbols = 0, t = 0
        var out: [Int] = []
        while t < total {
            let (logits, newState) = step(enc, t, last, state)
            var k = 0
            for i in 1 ..< nVocab where logits[i] > logits[k] { k = i }
            var di = 0
            for i in 1 ..< config.durations.count where logits[nVocab + i] > logits[nVocab + di] { di = i }
            let d = config.durations[di]
            if k == config.blank {
                t += max(d, 1)
                symbols = 0
                continue
            }
            out.append(k)
            last = k
            state = newState
            t += d
            if d == 0 {
                symbols += 1
                if symbols >= config.max_symbols { t += 1; symbols = 0 }
            } else {
                symbols = 0
            }
        }
        return out
    }

    func greedyIDs(_ samples: [Float]) -> [Int] {
        if samples.count < config.hop_length { return [] }
        let (mel, frames, padded) = logMel(samples)
        if frames == 0 { return [] }
        return greedy(encode(mel, frames: frames, padded: padded))
    }
}


/// numpy の float32 の np.sin / np.cos（numpy 2.5 の loops_trigonometric.dispatch.cpp、FMA のある CPU の SIMD 版）と同じ計算。
/// Cody-Waite で [-π/4, π/4] に寄せ、多項式で近似する。範囲の外は libm（numpy も libc に任せる）
func npSinCos(_ xIn: Float, cosine: Bool) -> Float {
    if xIn.isNaN { return .nan }
    let limit: Float = cosine ? 71476.0625 : 117435.992
    if abs(xIn) > limit { return cosine ? cosf(xIn) : sinf(xIn) }
    let x = xIn
    var q = x * Float(0x1.45f306p-1)  // 2/π
    let magic: Float = 0x1.800000p+23
    q = (q + magic) - magic
    var r = fmaf(q, -0x1.921fb0p+00, x)
    r = fmaf(q, -0x1.5110b4p-22, r)
    r = fmaf(q, -0x1.846988p-48, r)
    let r2 = r * r
    var c = fmaf(0x1.98e616p-16, r2, -0x1.6c06dcp-10)
    c = fmaf(c, r2, 0x1.55553cp-05)
    c = fmaf(c, r2, -0x1.000000p-01)
    c = fmaf(c, r2, 0x1.000000p+00)
    var sn = fmaf(0x1.7d3bbcp-19, r2, -0x1.a06bbap-13)
    sn = fmaf(sn, r2, 0x1.11119ap-07)
    sn = fmaf(sn, r2, -0x1.555556p-03)
    sn = fmaf(sn, r2, 0)
    sn = fmaf(sn, r, r)
    var k = Int32(q.rounded(.toNearestOrEven))
    if cosine { k &+= 1 }
    var v = (k & 1) == 0 ? sn : c
    if (k & 2) == 2 { v = 0 - v }
    return v
}
