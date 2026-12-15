// 日本語の認識: 語彙のデコード時の後押しと、語彙つきの1回読み。Python の boost.py と engine.Engine を写したもの。
// 後押しの規則は、公式（Haas-ASR の boosting.py、Apache-2.0）が使う NeMo の実装に合わせてある:
// - 語の i 番目のトークンの加点は i=0 で 1.0、i>0 で 1.0 + ln(i+1)
// - 語の途中で外れたら、それまでの加点を取り消す。語を言い切った後は取り消さない
// - 加点は alpha 倍して、ブランク以外のトークンの生のロジットに足す。素のロジットでブランクが最大のときはブランクのまま
import Foundation
import MLX

/// 登録語のトークン列の木（Aho-Corasick）。状態0が根
final class BoostTree {
    let vocabSize: Int
    private(set) var children: [[Int: Int]] = [[:]]
    private var order: [[Int]] = [[]]  // 子を足した順（Python の dict の順）
    private var nodeScore: [Double] = [0]  // Python の float（倍精度）
    private var isEnd: [Bool] = [false]
    private var fail: [Int] = []
    private var backoff: [Double] = []
    private var cache: [Int: [Float]] = [:]

    init(_ sequences: [[Int]], vocabSize: Int) throws {
        self.vocabSize = vocabSize
        for seq in sequences where !seq.isEmpty {
            if seq.contains(where: { $0 < 0 || $0 >= vocabSize }) { throw BoostError.outOfRange(seq) }
            var node = 0
            for (i, token) in seq.enumerated() {
                if let next = children[node][token] {
                    node = next
                    continue
                }
                let score = i == 0 ? 1.0 : 1.0 + log(Double(i + 1))
                let next = children.count
                children[node][token] = next
                order[node].append(token)
                children.append([:])
                order.append([])
                nodeScore.append(nodeScore[node] + score)
                isEnd.append(false)
                node = next
            }
            isEnd[node] = true
        }
        // 失敗時の戻り先（その状態までの列の、木に載っている最長の真の接尾辞）
        fail = [Int](repeating: 0, count: children.count)
        var queue = order[0].map { children[0][$0]! }
        var head = 0
        while head < queue.count {
            let node = queue[head]
            head += 1
            for token in order[node] {
                let child = children[node][token]!
                var f = fail[node]
                while f != 0 && children[f][token] == nil { f = fail[f] }
                let target = children[f][token] ?? 0
                fail[child] = target != child ? target : 0
                queue.append(child)
            }
        }
        backoff = (0..<children.count).map { s in isEnd[s] ? 0 : nodeScore[fail[s]] - nodeScore[s] }
    }

    enum BoostError: Error { case outOfRange([Int]) }

    var isEmpty: Bool { children.count <= 1 }

    /// state で token を出したときの次の状態
    func advance(_ state: Int, _ token: Int) -> Int {
        var s = state
        while true {
            if let child = children[s][token] { return child }
            if s == 0 { return 0 }
            s = fail[s]
        }
    }

    /// state での全トークンの加点（alpha を掛ける前、float32）
    func scores(_ state: Int) -> [Float] {
        if let cached = cache[state] { return cached }
        var chain: [(Int, Double)] = []
        var acc = 0.0, s = state
        while true {
            chain.append((s, acc))
            if s == 0 { break }
            acc += backoff[s]
            s = fail[s]
        }
        var out = [Float](repeating: Float(acc), count: vocabSize)
        for (s, base) in chain.reversed() {  // 手前の状態（長い一致）が後から上書きする
            for token in order[s] { out[token] = Float(base + nodeScore[children[s][token]!] - nodeScore[s]) }
        }
        cache[state] = out
        return out
    }
}

/// word を後押しするトークン列: 発話の途中（語頭記号なし）と発話の先頭（あり）。公式 boosting.word_forms と同じ
func wordForms(_ sp: SentencePiece, _ word: String) -> [[Int]] {
    let ids = sp.encode(word)
    let first = ids.first.map(sp.idToPiece) ?? ""
    guard first.hasPrefix("▁") else { return [ids] }
    let rest = String(first.dropFirst())
    func pieces(_ list: [String]) -> [Int]? {
        let ids = list.map(sp.pieceToID)
        return ids.map(sp.idToPiece) == list ? ids : nil
    }
    // Python の `(_pieces([rest]) or _pieces(list(rest)))`: 空のリストも「偽」なので、次を試す
    var inside: [Int]? = []
    if !rest.isEmpty {
        let whole = pieces([rest])
        inside = (whole?.isEmpty == false) ? whole : pieces(rest.unicodeScalars.map(\.str))
    }
    guard let inside, !(inside + ids.dropFirst()).isEmpty else { return [ids] }
    return [inside + Array(ids.dropFirst()), ids]
}

struct TimedToken: Equatable {
    let id: Int
    let frame: Int
    let duration: Int
}

/// 日本語の認識（Python の engine.Engine）
public final class Recognizer: @unchecked Sendable {
    let model: HaasModel
    let tokenizer: SentencePiece
    public private(set) var vocabulary: Vocabulary?
    var tree: BoostTree?

    public init(modelDirectory: URL, vocabulary: Vocabulary? = nil) throws {
        model = try HaasModel(directory: modelDirectory)
        tokenizer = try SentencePiece(url: modelDirectory.appendingPathComponent("tokenizer.model"))
        try setVocabulary(vocabulary)
    }

    public func setVocabulary(_ vocabulary: Vocabulary?) throws {
        let v = vocabulary.flatMap { $0.isEmpty ? nil : $0 }
        self.vocabulary = v
        tree = try v.map { v in try BoostTree(v.spellings.flatMap { wordForms(tokenizer, $0) }, vocabSize: tokenizer.vocabSize) }
    }

    /// 最初の1回は遅いので、無音を1秒読んでおく
    public func warmUp() {
        _ = readChunk([Float](repeating: 0, count: sampleRate), boost: false)
    }

    func text(_ tokens: [TimedToken]) -> String { Py.strip(tokenizer.decode(tokens.map(\.id))) }

    // MARK: 後押しあり・なしの両方での読み取り（boost.decode_dual）

    private struct Cursor { var t: Int; var last: Int; var state: [HaasModel.LayerState]; var symbols: Int }

    /// cur から greedy TDT を最後まで進める。素の選択と最初に食い違った位置を返す
    private func run(_ enc: MLXArray, _ cur: inout Cursor, _ out: inout [TimedToken], _ tree: BoostTree?, _ alpha: Float) -> (Cursor, Int)? {
        let cfg = model.config
        let nVocab = cfg.vocab_size + 1, blank = cfg.blank
        let total = enc.dim(0)
        var bstate = 0
        var fork: (Cursor, Int)?
        while cur.t < total {
            let (logits, newState) = model.step(enc, cur.t, cur.last, cur.state)
            var k = 0
            for i in 1..<nVocab where logits[i] > logits[k] { k = i }
            var di = 0
            for i in 1..<cfg.durations.count where logits[nVocab + i] > logits[nVocab + di] { di = i }
            let d = cfg.durations[di]
            if k == blank {
                cur.t += max(d, 1)
                cur.symbols = 0
                continue
            }
            if let tree {
                let s = tree.scores(bstate)
                var kb = 0
                var best = logits[0] + alpha * s[0]
                for i in 1..<blank {
                    let v = logits[i] + alpha * s[i]
                    if v > best { best = v; kb = i }
                }
                if kb != k && fork == nil { fork = (cur, out.count) }
                k = kb
                bstate = tree.advance(bstate, k)
            }
            out.append(TimedToken(id: k, frame: cur.t, duration: d))
            cur.last = k
            cur.state = newState
            cur.t += d
            if d == 0 {
                cur.symbols += 1
                if cur.symbols >= cfg.max_symbols { cur.t += 1; cur.symbols = 0 }
            } else {
                cur.symbols = 0
            }
        }
        return fork
    }

    func decodeDual(_ enc: MLXArray, _ tree: BoostTree?, _ alpha: Float) -> (plain: [TimedToken], boosted: [TimedToken]) {
        let tree = (tree?.isEmpty ?? true) ? nil : tree
        var start = Cursor(t: 0, last: model.config.blank, state: model.initState(), symbols: 0)
        var boosted: [TimedToken] = []
        guard let (cursor, n) = run(enc, &start, &boosted, tree, alpha) else { return (boosted, boosted) }
        var plain = Array(boosted[..<n])
        var c = cursor
        _ = run(enc, &c, &plain, nil, alpha)
        return (plain, boosted)
    }

    // MARK: 1回読み

    func readChunk(_ audio: [Float], boost: Bool) -> (String, String, String) {
        if audio.count < model.config.hop_length { return ("", "", "") }
        let (mel, frames, padded) = model.logMel(audio)
        if frames == 0 { return ("", "", "") }
        let enc = model.encode(mel, frames: frames, padded: padded)
        let use = boost && vocabulary != nil && hasSpeech(audio)
        let (plainTokens, boostedTokens) = decodeDual(enc, use ? tree : nil, use ? Float(vocabulary!.alpha) : 0)
        let plain = text(plainTokens)
        guard use, let vocabulary else {
            let t = (vocabulary != nil && boost) ? vocabulary!.format(plain) : plain
            return (t, plain, plain)
        }
        let boosted = text(boostedTokens)
        let t = boosted == plain ? plain : guarded(plain, boosted, vocabulary)
        return (vocabulary.format(t), plain, boosted)
    }

    /// 16kHz モノラルを読む。chunkSeconds を超える音声は静かな所で分けて読む
    public func read(_ audio: [Float], boost: Bool = true, chunkSeconds: Double = 30) -> Reading {
        let began = Date()
        let spans = Double(audio.count) <= chunkSeconds * Double(sampleRate)
            ? [(0, audio.count)] : splitAtQuietPoints(audio, chunkSeconds: chunkSeconds)
        let parts = spans.map { readChunk(Array(audio[$0.0..<$0.1]), boost: boost) }
        return Reading(text: parts.map(\.0).joined(), plain: parts.map(\.1).joined(), boosted: parts.map(\.2).joined(),
                       seconds: Date().timeIntervalSince(began))
    }
}

/// 長い音声を、無音に近い位置で断片に分ける（haas-ja-local の longform.split_at_quiet_points）
func splitAtQuietPoints(_ audio: [Float], sampleRate: Int = sampleRate, chunkSeconds: Double = 30, searchSeconds: Double = 2, windowSeconds: Double = 0.1) -> [(Int, Int)] {
    let n = audio.count
    let chunk = Int((chunkSeconds * Double(sampleRate)).rounded(.toNearestOrEven))
    let search = Int((searchSeconds * Double(sampleRate)).rounded(.toNearestOrEven))
    let window = Int((windowSeconds * Double(sampleRate)).rounded(.toNearestOrEven))
    var chunks: [(Int, Int)] = []
    var start = 0
    while start < n {
        if n - start <= chunk {
            chunks.append((start, n))
            break
        }
        let target = start + chunk
        let low = max(start + chunk / 2, target - search)
        let high = min(n - window, target + search)
        var cut = target
        if low <= high {
            // 窓の中の二乗和を累積和で求める（倍精度）
            var cumsum = [Double](repeating: 0, count: high + window - low + 1)
            for i in low..<(high + window) { cumsum[i - low + 1] = cumsum[i - low] + Double(audio[i]) * Double(audio[i]) }
            var best = 0
            var bestEnergy = Double.infinity
            for w in 0...(high - low) {
                let e = cumsum[w + window] - cumsum[w]
                if e < bestEnergy { bestEnergy = e; best = w }
            }
            cut = low + best + window / 2
        }
        chunks.append((start, cut))
        start = cut
    }
    return chunks
}
