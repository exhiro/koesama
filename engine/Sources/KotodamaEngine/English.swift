// 英語の音声認識（NVIDIA Parakeet TDT 0.6B v2、CC-BY-4.0）。
// parakeet-mlx 0.8.0（Apache-2.0、Senstella）の audio.py・conformer.py・attention.py・rnnt.py・parakeet.py（貪欲な TDT）を写したもの。
// どれも MLX の命令だけでできているので、同じ命令を同じ順・同じ型で並べ、Python 版と同じ値にする。
// - 句読点と大文字はモデルが付ける。なので英語では整え（LLM）を通さない
// - 単語帳（語彙の後押し）は、まだ無い
import Foundation
import MLX
import MLXNN

struct ParakeetConfig {
    let nFFT = 512, winLength = 400, hopLength = 160, features = 128, sampleRate = 16000
    let layers: Int, dModel: Int, heads: Int, kernel: Int, stages: Int
    let vocabulary: [String]
    let durations: [Int]
    let maxSymbols: Int?
    let predLayers: Int, predHidden: Int

    init(_ j: JSON) throws {
        guard let enc = j["encoder"], let dec = j["decoder"], let joint = j["joint"], let decoding = j["decoding"],
              case .array(let vocab)? = joint["vocabulary"], case .array(let durations)? = decoding["durations"],
              j["preprocessor"]?["normalize"]?.string == "per_feature", j["preprocessor"]?["window"]?.string == "hann",
              enc["self_attention_model"]?.string == "rel_pos", enc["subsampling"]?.string == "dw_striding",
              enc["xscaling"] == .bool(false), enc["use_bias"] == .bool(false),
              decoding["model_type"]?.string == "tdt", dec["blank_as_pad"] == .bool(true)
        else { throw EnglishError.unsupported }
        layers = enc["n_layers"]!.int!
        dModel = enc["d_model"]!.int!
        heads = enc["n_heads"]!.int!
        kernel = enc["conv_kernel_size"]!.int!
        stages = Int(log2(Double(enc["subsampling_factor"]!.int!)))
        vocabulary = vocab.compactMap(\.string)
        self.durations = durations.compactMap(\.int)
        maxSymbols = decoding["greedy"]?["max_symbols"]?.int
        predLayers = dec["prednet"]!["pred_rnn_layers"]!.int!
        predHidden = dec["prednet"]!["pred_hidden"]!.int!
    }
}

enum EnglishError: Error, CustomStringConvertible {
    case missing(String), unsupported
    var description: String {
        switch self {
        case .missing(let path): return "英語のモデルがありません: \(path)"
        case .unsupported: return "英語のモデルの形が想定と違います"
        }
    }
}

/// Slaney の mel のフィルタ（librosa と同じ手順。parakeet-mlx の slaney_mel_filterbank を倍精度で写したもの）。[n_mels, n_fft/2+1]
func slaneyMelFilterbank(sampleRate: Int, nFFT: Int, nMels: Int) -> [Float] {
    let fSp = 200.0 / 3, minLogHz = 1000.0, minLogMel = minLogHz / fSp, logStep = log(6.4) / 27.0
    func hzToMel(_ hz: Double) -> Double { hz >= minLogHz ? minLogMel + log(hz / minLogHz) / logStep : hz / fSp }
    func melToHz(_ m: Double) -> Double { m >= minLogMel ? minLogHz * exp(logStep * (m - minLogMel)) : fSp * m }
    let bins = nFFT / 2 + 1
    let step = 1.0 / (Double(nFFT) * (1.0 / Double(sampleRate)))
    let fftHz = (0..<bins).map { Double($0) * step }
    // np.linspace(start, stop, num): arange * (delta / div) + start、最後は stop そのもの
    let start = hzToMel(0), stop = hzToMel(Double(sampleRate) / 2), num = nMels + 2
    let delta = stop - start, div = Double(num - 1)
    var mels = (0..<num).map { Double($0) * (delta / div) + start }
    mels[num - 1] = stop
    let edges = mels.map(melToHz)
    var out = [Float](repeating: 0, count: nMels * bins)
    for m in 0..<nMels {
        let lower = edges[m + 1] - edges[m], upper = edges[m + 2] - edges[m + 1]
        let scale = 2.0 / (edges[m + 2] - edges[m])
        for k in 0..<bins {
            let rising = -(edges[m] - fftHz[k]) / lower
            let falling = (edges[m + 2] - fftHz[k]) / upper
            let w = Float(max(0, min(rising, falling)))
            out[m * bins + k] = Float(Double(w) * scale)  // float32 に丸めてから、倍精度で掛けて float32 に戻す（numpy の *= と同じ）
        }
    }
    return out
}

/// np.hanning(size + 1)[:-1]（倍精度）
func hanningPeriodic(_ size: Int) -> [Double] {
    let m = size + 1
    return (0..<size).map { i in
        let n = Double(1 - m + 2 * i)
        return 0.5 + 0.5 * cos(Double.pi * n / Double(m - 1))
    }
}

public final class English: Listener, @unchecked Sendable {
    let config: ParakeetConfig
    let w: [String: MLXArray]
    let window: MLXArray  // [n_fft]（後ろを 0 で埋めた hann）
    let filterbank: MLXArray  // [n_mels, n_fft/2+1] float32
    private var pe: MLXArray  // 相対位置の表 [1, 2*maxLen-1, d_model] float32
    private var maxLen = 5000

    public init(modelDirectory: URL) throws {
        let weights = modelDirectory.appendingPathComponent("model.safetensors")
        guard FileManager.default.fileExists(atPath: weights.path) else { throw EnglishError.missing(modelDirectory.path) }
        config = try ParakeetConfig(JSON.parse(String(contentsOf: modelDirectory.appendingPathComponent("config.json"), encoding: .utf8)))
        // from_pretrained と同じく、重みは全部 bf16 にする
        var loaded: [String: MLXArray] = [:]
        for (k, v) in try loadArrays(url: weights) { loaded[k] = v.asType(.bfloat16) }
        eval(Array(loaded.values))
        w = loaded
        let hann = hanningPeriodic(config.winLength).map { Float($0) }
        window = MLXArray(hann + [Float](repeating: 0, count: config.nFFT - config.winLength))
        filterbank = MLXArray(slaneyMelFilterbank(sampleRate: config.sampleRate, nFFT: config.nFFT, nMels: config.features), [config.features, config.nFFT / 2 + 1])
        pe = English.positional(maxLen, config.dModel)
        warmUp()
    }

    func p(_ key: String) -> MLXArray { w[key]! }

    func linear(_ x: MLXArray, _ prefix: String, bias: Bool) -> MLXArray {
        if bias { return addMM(p(prefix + ".bias"), x, p(prefix + ".weight").T) }
        return matmul(x, p(prefix + ".weight").T)
    }

    func layerNorm(_ x: MLXArray, _ prefix: String) -> MLXArray {
        MLXFast.layerNorm(x, weight: p(prefix + ".weight"), bias: p(prefix + ".bias"), eps: 1e-5)
    }

    // MARK: 前処理（audio.get_logmel。float32 のまま MLX で）

    func logMel(_ audio: [Float]) -> MLXArray {
        let n = audio.count
        var x = MLXArray(audio)
        x = concatenated([x[..<1], x[1...] - 0.97 * x[..<(n - 1)]], axis: 0)
        // stft: 両端を鏡のように折り返して n_fft/2 ずつ足す
        let pad = config.nFFT / 2
        let prefix = x[1 ..< (pad + 1)][.stride(by: -1)]
        let suffix = x[(n - pad - 1) ..< (n - 1)][.stride(by: -1)]
        x = concatenated([prefix, x, suffix])
        let size = n + 2 * pad
        let t = (size - config.winLength + config.hopLength) / config.hopLength
        // Python は最後のフレームで配列の外を読む（窓が 0 の所）。ここでは 0 を足して外を読まない（掛けると同じ 0）
        let need = (t - 1) * config.hopLength + config.nFFT
        if need > size { x = concatenated([x, MLXArray.zeros([need - size], dtype: x.dtype)]) }
        let frames = asStrided(x, [t, config.nFFT], strides: [config.hopLength, 1])
        let spec = MLXFFT.rfft(frames * window, axis: -1)
        let mag = abs(spec.view(dtype: .float32))
        var y = mag[.ellipsis, .stride(from: 0, by: 2)] + mag[.ellipsis, .stride(from: 1, by: 2)]
        y = pow(y, 2.0)
        y = matmul(filterbank, y.T)
        y = log(y + 1e-5)
        let mean = y.mean(axis: 1, keepDims: true)
        let sd = std(y, axis: 1, keepDims: true)
        y = (y - mean) / (sd + 1e-5)
        return y.T[.newAxis]
    }

    // MARK: エンコーダ（conformer.Conformer）

    static func positional(_ maxLen: Int, _ d: Int) -> MLXArray {
        let positions = MLXArray(Array(stride(from: Int32(maxLen - 1), to: Int32(-maxLen), by: -1)))[0..., .newAxis].asType(.float32)
        let div = exp(MLXArray(Array(stride(from: Int32(0), to: Int32(d), by: 2))).asType(.float32) * Float(-(log(10000.0) / Double(d))))
        let arg = positions * div
        // pe[:, 0::2] = sin、pe[:, 1::2] = cos
        let pe = stacked([sin(arg), cos(arg)], axis: -1).reshaped(2 * maxLen - 1, d)
        let out = pe[.newAxis].asType(.float32)
        eval(out)
        return out
    }

    func preEncode(_ mel: MLXArray) -> MLXArray {
        var x = expandedDimensions(mel, axis: 1).transposed(0, 2, 3, 1)  // [1,1,T,F] → [1,T,F,1]
        let channels = p("encoder.pre_encode.conv.0.weight").dim(0)
        func conv(_ i: Int, stride: Int, padding: Int, groups: Int) {
            x = conv2d(x, p("encoder.pre_encode.conv.\(i).weight"), stride: .init(stride), padding: .init(padding), groups: groups)
                + p("encoder.pre_encode.conv.\(i).bias")
        }
        conv(0, stride: 2, padding: 1, groups: 1)
        x = relu(x)
        var i = 2
        for _ in 0 ..< (config.stages - 1) {
            conv(i, stride: 2, padding: 1, groups: channels)
            conv(i + 1, stride: 1, padding: 0, groups: 1)
            x = relu(x)
            i += 3
        }
        x = x.transposed(0, 3, 1, 2)  // [1,C,T',F']
        x = x.swappedAxes(1, 2).reshaped(x.dim(0), x.dim(2), -1)
        return linear(x, "encoder.pre_encode.out", bias: true)
    }

    func relShift(_ x: MLXArray) -> MLXArray {
        let b = x.dim(0), h = x.dim(1), tq = x.dim(2), pl = x.dim(3)
        var y = padded(x, widths: [.init(0), .init(0), .init(0), .init((1, 0))])
        y = y.reshaped(b, h, pl + 1, tq)
        return y[0..., 0..., 1...].reshaped(b, h, tq, pl)
    }

    func attention(_ x: MLXArray, _ pos: MLXArray, _ prefix: String) -> MLXArray {
        let h = config.heads, dk = config.dModel / h
        let scale = Float(pow(Double(dk), -0.5))
        let b = x.dim(0), t = x.dim(1)
        var q = linear(x, prefix + ".linear_q", bias: false)
        var k = linear(x, prefix + ".linear_k", bias: false)
        var v = linear(x, prefix + ".linear_v", bias: false)
        var pp = linear(pos, prefix + ".linear_pos", bias: false)
        q = q.reshaped(b, t, h, dk)
        let qu = (q + p(prefix + ".pos_bias_u")).transposed(0, 2, 1, 3)
        let qv = (q + p(prefix + ".pos_bias_v")).transposed(0, 2, 1, 3)
        k = k.reshaped(b, t, h, dk).transposed(0, 2, 1, 3)
        v = v.reshaped(b, t, h, dk).transposed(0, 2, 1, 3)
        pp = pp.reshaped(b, pos.dim(1), h, dk).transposed(0, 2, 1, 3)
        var bd = matmul(qv, pp.swappedAxes(-2, -1))
        bd = relShift(bd)
        bd = bd[0..., 0..., 0..., ..<t] * scale
        let o = MLXFast.scaledDotProductAttention(queries: qu, keys: k, values: v, scale: scale, mask: bd)
        return linear(o.transposed(0, 2, 1, 3).reshaped(b, t, -1), prefix + ".linear_out", bias: false)
    }

    func feedForward(_ x: MLXArray, _ prefix: String) -> MLXArray {
        linear(silu(linear(x, prefix + ".linear1", bias: false)), prefix + ".linear2", bias: false)
    }

    func convModule(_ x: MLXArray, _ prefix: String) -> MLXArray {
        var y = conv1d(x, p(prefix + ".pointwise_conv1.weight"))
        y = glu(y, axis: 2)
        let padding = (config.kernel - 1) / 2
        y = padded(y, widths: [.init(0), .init((padding, padding)), .init(0)])
        y = conv1d(y, p(prefix + ".depthwise_conv.weight"), groups: config.dModel)
        let bn = prefix + ".batch_norm"
        y = (y - p(bn + ".running_mean")) * rsqrt(p(bn + ".running_var") + 1e-5)
        y = p(bn + ".weight") * y + p(bn + ".bias")
        y = silu(y)
        return conv1d(y, p(prefix + ".pointwise_conv2.weight"))
    }

    func encode(_ mel: MLXArray) -> (MLXArray, Int) {
        var length = mel.dim(1)
        for _ in 0 ..< config.stages { length = Int(floor(Double(length + 2 - 3) / 2)) + 1 }
        var x = preEncode(mel)
        let input = x.dim(1)
        if input > maxLen {
            maxLen = input + 1
            pe = English.positional(maxLen, config.dModel)
        }
        let buffer = pe.dim(1)
        let pos = pe[0..., (buffer / 2 - (input - 1)) ..< (buffer / 2 + (input - 1) + 1)].asType(x.dtype)
        for i in 0 ..< config.layers {
            let l = "encoder.layers.\(i)"
            x = x + 0.5 * feedForward(layerNorm(x, l + ".norm_feed_forward1"), l + ".feed_forward1")
            x = x + attention(layerNorm(x, l + ".norm_self_att"), pos, l + ".self_attn")
            x = x + convModule(layerNorm(x, l + ".norm_conv"), l + ".conv")
            x = x + 0.5 * feedForward(layerNorm(x, l + ".norm_feed_forward2"), l + ".feed_forward2")
            x = layerNorm(x, l + ".norm_out")
        }
        eval(x)
        return (x, length)
    }

    // MARK: 予測ネットワーク（rnnt.PredictNetwork、2層の LSTM）と joint

    typealias State = (h: [MLXArray], c: [MLXArray])

    func predict(_ token: Int?, _ state: State?) -> (MLXArray, State) {
        var x: MLXArray
        if let token {
            x = p("decoder.prediction.embed.weight")[MLXArray([Int32(token)]).reshaped(1, 1)]
        } else {
            x = MLXArray.zeros([1, 1, config.predHidden], dtype: .float32)
        }
        x = x.transposed(1, 0, 2)
        var hs: [MLXArray] = [], cs: [MLXArray] = []
        for i in 0 ..< config.predLayers {
            let l = "decoder.prediction.dec_rnn.lstm.\(i)"
            let xs = addMM(p(l + ".bias"), x, p(l + ".Wx").T)
            var ifgo = xs[.ellipsis, 0, 0...]
            if let state { ifgo = addMM(ifgo, state.h[i], p(l + ".Wh").T) }
            let parts = split(ifgo, parts: 4, axis: -1)
            let ig = sigmoid(parts[0]), fg = sigmoid(parts[1]), gg = tanh(parts[2]), og = sigmoid(parts[3])
            let cell = state.map { fg * $0.c[i] + ig * gg } ?? ig * gg
            let hidden = og * tanh(cell)
            x = stacked([hidden], axis: -2)
            hs.append(hidden)
            cs.append(cell)
        }
        return (x.transposed(1, 0, 2), (hs, cs))
    }

    func joint(_ enc: MLXArray, _ pred: MLXArray) -> MLXArray {
        let e = linear(enc, "joint.enc", bias: true)
        let q = linear(pred, "joint.pred", bias: true)
        let x = relu(expandedDimensions(e, axis: 2) + expandedDimensions(q, axis: 1))
        return linear(x, "joint.joint_net.2", bias: true)
    }

    /// parakeet.ParakeetTDT.decode_greedy（1本）
    func decode(_ features: MLXArray, _ length: Int) -> [Int] {
        let blank = config.vocabulary.count
        var tokens: [Int] = []
        var last: Int?
        var state: State?
        var step = 0, newSymbols = 0
        var cached: (MLXArray, State)?  // 状態が変わらない間は、同じ計算になるので使い回す
        while step < length {
            let (out, next) = cached ?? {
                let (o, s) = predict(last, state)
                return (o.asType(features.dtype), (s.h.map { $0.asType(features.dtype) }, s.c.map { $0.asType(features.dtype) }))
            }()
            cached = (out, next)
            let j = joint(features[0..., step ..< (step + 1)], out)
            let logits = j[0, 0, 0..., ..<(blank + 1)]
            let decisions = j[0, 0, 0..., (blank + 1)...]
            let pair = stacked([argMax(logits).asType(.int32), argMax(decisions).asType(.int32)])
            let picked = pair.asArray(Int32.self)
            let token = Int(picked[0]), decision = Int(picked[1])
            if token != blank {
                tokens.append(token)
                last = token
                state = next
                cached = nil
            }
            let d = config.durations[decision]
            step += d
            newSymbols += 1
            if d != 0 {
                newSymbols = 0
            } else if let m = config.maxSymbols, m <= newSymbols {
                step += 1
                newSymbols = 0
            }
        }
        return tokens
    }

    /// 1トークンの文字（tokenizer.decode: ▁ を空白にし、句読点の前の空白を詰める）
    func pieceText(_ id: Int) -> String {
        let s = config.vocabulary[id].replacingOccurrences(of: "▁", with: " ").scalars
        var out: Scalars = []
        var i = 0
        while i < s.count {
            if i + 1 < s.count, Py.isSpace(s[i]), [".", "!", "?"].contains(s[i + 1]) {
                out.append(s[i + 1])
                i += 2
                continue
            }
            out.append(s[i])
            i += 1
        }
        return String(out)
    }

    func transcribe(_ audio: [Float]) -> String {
        guard audio.count >= max(config.hopLength, config.winLength) else { return "" }
        let mel = logMel(audio)
        let (features, length) = encode(mel)
        let tokens = decode(features, length)
        return Py.strip(Py.strip(tokens.map(pieceText).joined()))
    }

    public func warmUp() { _ = transcribe([Float](repeating: 0, count: sampleRate)) }

    public func read(_ audio: [Float], boost: Bool = true, chunkSeconds: Double = 30) -> Reading {
        let began = Date()
        let text = transcribe(audio)
        return Reading(text: text, plain: text, boosted: text, seconds: Date().timeIntervalSince(began))
    }
}
