// ファイルの文字起こし（0.12.0）: 長い音声を区間に分けて読み、文のまとまりごとに整える。
// 1回の step で1区間の認識か、1まとまりの整えだけを行う（アプリが音声入力の合間に進める。音声入力が優先）。
import Foundation

/// 16kHz・モノラル・16bit の PCM を読む。WAV（RIFF）なら data の部分、それ以外はそのままの PCM とみなす
public func loadPCM16(_ url: URL) throws -> [Float] {
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    var offset = 0
    if data.count >= 12, data.prefix(4) == Data("RIFF".utf8), data[8..<12] == Data("WAVE".utf8) {
        var at = 12
        offset = -1
        while at + 8 <= data.count {
            let id = String(decoding: data[at..<at + 4], as: UTF8.self)
            let size = Int(data[at + 4]) | Int(data[at + 5]) << 8 | Int(data[at + 6]) << 16 | Int(data[at + 7]) << 24
            if id == "data" { offset = at + 8; break }
            at += 8 + size + (size & 1)
        }
        guard offset >= 0 else { throw FileJobError.badAudio("WAV に data がありません") }
    }
    return pcm16(data, offset: offset)
}

/// 16bit の PCM（リトルエンディアン）を [-1, 1) の数に
public func pcm16(_ data: Data, offset: Int = 0) -> [Float] {
    let count = max(0, (data.count - offset) / 2)
    var audio = [Float](repeating: 0, count: count)
    data.withUnsafeBytes { raw in
        for i in 0 ..< count {
            audio[i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 2 * i, as: Int16.self))) / 32768
        }
    }
    return audio
}

public enum FileJobError: Error, CustomStringConvertible {
    case badAudio(String)
    public var description: String {
        switch self {
        case .badAudio(let why): return "音声を読めません: \(why)"
        }
    }
}

public final class FileJob {
    public struct Paragraph {
        public var start: Double  // 秒
        public var raw: String
        public var text: String
        public var accepted: Bool  // 整えが通ったか（通らなければ認識のまま）
    }

    public enum Stage: String { case read, polish, done }

    let recognizer: Recognizer
    let polisher: Polisher?
    let words: [String]
    let style: String
    let audio: [Float]
    public let spans: [(Int, Int)]
    public private(set) var parts: [String] = []  // 区間ごとの認識結果
    public private(set) var paragraphs: [Paragraph] = []
    private var blocks: [(first: Int, last: Int)] = []  // 整えのまとまり（区間の番号）
    public private(set) var stage = Stage.read
    /// 区間ごとの読みの時間と、まとまりごとの整えの時間（測定用）
    public private(set) var readSeconds: [Double] = []
    public private(set) var polishSeconds: [Double] = []

    /// 整えに渡す1まとまりの目安（認識の文字数）。区間の切れ目でまとめる
    public let blockChars: Int
    /// 区間の長さの目安（秒）。無音に近い所で切る（Recognizer.read と同じ分け方）
    public let chunkSeconds: Double

    public init(audio: [Float], recognizer: Recognizer, polisher: Polisher?, words: [String], style: String = "punct",
                blockChars: Int = 450, chunkSeconds: Double = 30) {
        self.blockChars = blockChars
        self.chunkSeconds = chunkSeconds
        self.audio = audio
        self.recognizer = recognizer
        self.polisher = polisher
        self.words = words
        self.style = style
        spans = audio.isEmpty ? [] : splitAtQuietPoints(audio, chunkSeconds: chunkSeconds)
    }

    public var seconds: Double { Double(audio.count) / Double(sampleRate) }

    /// 進み具合: 済んだ数と全体の数（整えのまとまりの数は、読み終わるまで見込み）
    public var progress: (done: Int, total: Int) {
        let readTotal = spans.count
        let polishTotal: Int
        if stage == .read {
            let chars = parts.reduce(0) { $0 + $1.count }
            let perSpan = parts.isEmpty ? 150 : chars / max(parts.count, 1)
            polishTotal = polisher == nil ? 0 : max(1, (perSpan * readTotal + blockChars - 1) / blockChars)
        } else {
            polishTotal = polisher == nil ? 0 : blocks.count
        }
        let done = parts.count + (polisher == nil ? 0 : paragraphs.filter { !$0.text.isEmpty }.count)
        return (min(done, readTotal + polishTotal), readTotal + polishTotal)
    }

    /// いま一番新しくできた文章（進み具合の表示用）
    public var latest: String {
        if stage == .read { return parts.last ?? "" }
        return paragraphs.last(where: { !$0.text.isEmpty })?.text ?? ""
    }

    /// 1つ進める。終わったら false
    @discardableResult
    public func step() -> Bool {
        switch stage {
        case .read:
            let index = parts.count
            guard index < spans.count else {
                startPolish()
                return stage != .done
            }
            let began = Date()
            let (start, end) = spans[index]
            parts.append(recognizer.readChunk(Array(audio[start ..< end]), boost: true).0)
            readSeconds.append(Date().timeIntervalSince(began))
            if parts.count == spans.count { startPolish() }
            return stage != .done
        case .polish:
            polishNext()
            return stage != .done
        case .done:
            return false
        }
    }

    /// 読み終えた: 区間を、目安の文字数ごとのまとまりに分ける
    private func startPolish() {
        var current: (first: Int, last: Int)?
        var chars = 0
        for (index, part) in parts.enumerated() {
            if current == nil { current = (index, index) }
            current!.last = index
            chars += part.count
            if chars >= blockChars {
                blocks.append(current!)
                current = nil
                chars = 0
            }
        }
        if let current { blocks.append(current) }
        paragraphs = blocks.map { block in
            let raw = parts[block.first ... block.last].joined()
            return Paragraph(start: Double(spans[block.first].0) / Double(sampleRate), raw: raw, text: "", accepted: false)
        }
        // 整えのモデルが無ければ、認識のままで終わり
        if polisher == nil {
            for index in paragraphs.indices { paragraphs[index].text = paragraphs[index].raw }
            stage = .done
        } else {
            stage = paragraphs.isEmpty ? .done : .polish
        }
    }

    private func polishNext() {
        guard let polisher, let index = paragraphs.firstIndex(where: { $0.text.isEmpty }) else {
            stage = .done
            return
        }
        let raw = paragraphs[index].raw
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            paragraphs[index].text = " "
        } else {
            // 前のまとまりの終わりの1〜2文を「直前」として渡す（出力には含めない）。文のつながりと、区切り目の句読点のため
            let context = index > 0 ? Self.tail(paragraphs[index - 1].text, sentences: 2, limit: 120) : ""
            let began = Date()
            do {
                let result = try polisher.polish(raw, style: style, words: words, context: context)
                paragraphs[index].text = result.accepted ? result.text : raw
                paragraphs[index].accepted = result.accepted
            } catch {
                paragraphs[index].text = raw
            }
            polishSeconds.append(Date().timeIntervalSince(began))
        }
        if !paragraphs.contains(where: { $0.text.isEmpty }) { stage = .done }
    }

    /// 文章の終わりの n 文（limit 字まで）。録音の文字起こし（transcribe-stream）も使う
    public static func tailText(_ text: String, sentences: Int, limit: Int) -> String { tail(text, sentences: sentences, limit: limit) }

    static func tail(_ text: String, sentences: Int, limit: Int) -> String {
        let marks: Set<Character> = ["。", "？", "！", "?", "!"]
        var pieces: [String] = []
        var current = ""
        for character in text.trimmingCharacters(in: .whitespacesAndNewlines) {
            current.append(character)
            if marks.contains(character) {
                pieces.append(current)
                current = ""
            }
        }
        if !current.isEmpty { pieces.append(current) }
        let piece = pieces.suffix(sentences).joined()
        return piece.count > limit ? String(piece.suffix(limit)) : piece
    }

    /// できあがった文章（段落は空行で区切る）。
    /// まとまりの終わりが文の途中なら、次のまとまりと続けて1段落にする（60分の測定で、27のうち1つが文の途中で切れていた）
    public var text: String {
        let pieces = paragraphs.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var result = ""
        for piece in pieces {
            if result.isEmpty {
                result = piece
            } else if let last = result.last, Self.sentenceEnds.contains(last) {
                result += "\n\n" + piece
            } else {
                result += piece
            }
        }
        return result
    }

    /// 途中までの文章（止めた時に残す）: 整え終えたまとまりは整えた文、まだのものは認識のまま
    public var partialText: String {
        if stage == .read { return parts.joined() }
        return paragraphs.map { $0.text.isEmpty ? $0.raw : $0.text }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    static let sentenceEnds: Set<Character> = ["。", "？", "！", "?", "!", "」"]

    /// 区切り目で文が崩れていないかの目安: 段落の終わりが文の終わり（。？！）でない数
    public var brokenEnds: Int {
        let marks = Self.sentenceEnds
        return paragraphs.dropLast().filter { paragraph in
            guard let last = paragraph.text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
            return !marks.contains(last)
        }.count
    }
}

extension FileJob {
    /// 整えに渡す「この表記のまま使う」語（単語帳の語）
    public static func words(_ vocabulary: Vocabulary?) -> [String] { vocabulary?.words.keys ?? [] }
}
