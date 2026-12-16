// 声かどうかの判定（0.12.9）: Silero VAD（MIT、snakers4/silero-vad v6.3）の 16kHz の形を、そのまま Swift で計算する。
// 重みは tools/silero-vad-weights.py が ONNX から書き出した silero_vad_16k.bin（約1.2MB）。この Mac の中だけで動き、通信しない。
// 計算は 32ms（512サンプル）ごと: 前の 64 サンプルを足した 576 → 右を 64 反射で埋めて 640 → STFT（窓 256、間 128、4枠）の大きさ
// → 畳み込み4段（ReLU） → 1枠目 → LSTM（128） → ReLU → 1x1 の畳み込み → シグモイド。ONNX の計算と同じ順
import Accelerate
import Foundation

public final class VoiceDetector {
    private let basis: [Float]  // 258 x 256
    private let convs: [(w: [Float], b: [Float], cin: Int, cout: Int, stride: Int)]
    private let wih: [Float], whh: [Float], bias: [Float]  // 512 x 128, 512 x 128, 512（bih + bhh）
    private let wout: [Float], bout: Float

    public static let chunk = 512
    static let context = 64

    public init(weights url: URL) throws {
        let data = try Data(contentsOf: url)
        guard data.count > 8, data.prefix(8) == Data("SVAD16K1".utf8) else { throw VoiceDetectorError.badFile }
        let count = (data.count - 8) / 4
        var floats = [Float](repeating: 0, count: count)
        _ = floats.withUnsafeMutableBytes { data.copyBytes(to: $0, from: 8 ..< 8 + count * 4) }
        guard floats.count == 309_633 else { throw VoiceDetectorError.badFile }
        var at = 0
        func take(_ n: Int) -> [Float] { defer { at += n }; return Array(floats[at ..< at + n]) }
        basis = take(258 * 256)
        var convs: [(w: [Float], b: [Float], cin: Int, cout: Int, stride: Int)] = []
        for (cin, cout, stride) in [(129, 128, 1), (128, 64, 2), (64, 64, 2), (64, 128, 1)] {
            let w = take(cout * cin * 3)
            convs.append((w, take(cout), cin, cout, stride))
        }
        self.convs = convs
        wih = take(512 * 128)
        whh = take(512 * 128)
        let bih = take(512), bhh = take(512)
        bias = zip(bih, bhh).map { $0 + $1 }
        wout = take(128)
        bout = take(1)[0]
    }

    /// 音声の 32ms ごとの「声らしさ」（0〜1）。毎回、状態を空から始める。端の 512 に満たない分は見ない
    public func probabilities(_ audio: [Float]) -> [Float] {
        var h = [Float](repeating: 0, count: 128), c = [Float](repeating: 0, count: 128)
        var context = [Float](repeating: 0, count: Self.context)
        var out: [Float] = []
        var i = 0
        while i + Self.chunk <= audio.count {
            let x = context + audio[i ..< i + Self.chunk]
            out.append(step(x, &h, &c))
            context = Array(audio[i + Self.chunk - Self.context ..< i + Self.chunk])
            i += Self.chunk
        }
        return out
    }

    /// 少しずつ増える音声を、続きから判定する（録音中の途中の表示用。0.13.1）
    public final class Stream {
        let detector: VoiceDetector
        var h = [Float](repeating: 0, count: 128), c = [Float](repeating: 0, count: 128)
        var context = [Float](repeating: 0, count: VoiceDetector.context)
        public private(set) var done = 0  // 判定し終えたサンプル数
        public private(set) var voiced = 0  // 声らしい（0.5 超え）32ms の数
        init(_ detector: VoiceDetector) { self.detector = detector }

        /// audio は、前に渡したものに後ろが足されたもの。新しい 512 ごとに判定する
        public func feed(_ audio: [Float]) {
            while done + VoiceDetector.chunk <= audio.count {
                let x = context + audio[done ..< done + VoiceDetector.chunk]
                if detector.step(x, &h, &c) > 0.5 { voiced += 1 }
                context = Array(audio[done + VoiceDetector.chunk - VoiceDetector.context ..< done + VoiceDetector.chunk])
                done += VoiceDetector.chunk
            }
        }
    }

    public func stream() -> Stream { Stream(self) }

    /// 声らしい（0.5 を超える）32ms の数
    public func voicedChunks(_ audio: [Float], threshold: Float = 0.5) -> Int {
        probabilities(audio).filter { $0 > threshold }.count
    }

    fileprivate func step(_ input: [Float], _ h: inout [Float], _ c: inout [Float]) -> Float {
        // 右を 64 反射で埋める（最後の値は繰り返さない）
        var x = input
        let n = input.count
        for k in 0 ..< 64 { x.append(input[n - 2 - k]) }
        // STFT の大きさ: [129][4]
        let frames = (x.count - 256) / 128 + 1
        var spec = [Float](repeating: 0, count: 258 * frames)
        x.withUnsafeBufferPointer { xp in
            basis.withUnsafeBufferPointer { bp in
                for t in 0 ..< frames {
                    for k in 0 ..< 258 {
                        var s: Float = 0
                        vDSP_dotpr(bp.baseAddress! + k * 256, 1, xp.baseAddress! + t * 128, 1, &s, 256)
                        spec[k * frames + t] = s
                    }
                }
            }
        }
        var feature = [Float](repeating: 0, count: 129 * frames)
        for k in 0 ..< 129 {
            for t in 0 ..< frames {
                let re = spec[k * frames + t], im = spec[(k + 129) * frames + t]
                feature[k * frames + t] = (re * re + im * im).squareRoot()
            }
        }
        // 畳み込み（幅3、端を1ずつ0で埋める）+ ReLU
        var length = frames
        for conv in convs {
            let outLength = (length + 2 - 3) / conv.stride + 1
            var y = [Float](repeating: 0, count: conv.cout * outLength)
            for o in 0 ..< conv.cout {
                for t in 0 ..< outLength {
                    var s = conv.b[o]
                    let start = t * conv.stride - 1
                    for ci in 0 ..< conv.cin {
                        let wbase = (o * conv.cin + ci) * 3
                        let xbase = ci * length
                        for j in 0 ..< 3 {
                            let p = start + j
                            if p >= 0 && p < length { s += conv.w[wbase + j] * feature[xbase + p] }
                        }
                    }
                    y[o * outLength + t] = max(0, s)
                }
            }
            feature = y
            length = outLength
        }
        // 1枠目だけを LSTM へ
        let v = (0 ..< 128).map { feature[$0 * length] }
        var gates = bias
        cblas_sgemv(CblasRowMajor, CblasNoTrans, 512, 128, 1, wih, 128, v, 1, 1, &gates, 1)
        cblas_sgemv(CblasRowMajor, CblasNoTrans, 512, 128, 1, whh, 128, h, 1, 1, &gates, 1)
        func sigmoid(_ z: Float) -> Float { 1 / (1 + exp(-z)) }
        var s = bout
        for k in 0 ..< 128 {
            let ig = sigmoid(gates[k]), fg = sigmoid(gates[128 + k]), gg = tanh(gates[256 + k]), og = sigmoid(gates[384 + k])
            c[k] = fg * c[k] + ig * gg
            h[k] = og * tanh(c[k])
            s += wout[k] * max(0, h[k])
        }
        return sigmoid(s)
    }
}

public enum VoiceDetectorError: Error, CustomStringConvertible {
    case badFile
    public var description: String { "silero_vad_16k.bin の形が違います" }
}
