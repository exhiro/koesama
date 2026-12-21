// チャット（2.0）: 整えのために読み込んである手元の LLM を、そのまま会話にも使う（同じモデルを二重に読まない）。
// エンジンは1本の流れで動くので、返事は少しずつ（数語ずつ）作り、合間に届いた行を先に処理する。
// 録音中と整えの間は進めない（音声入力が最優先）。整えは自分の新しいキャッシュを使うので、会話の続きは崩れない
import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXVLM

public final class ChatJob {
    public let id: String
    let context: ModelContext
    let cache: [KVCache]
    let stop: Set<Int>
    let maxTokens: Int
    let began = ProcessInfo.processInfo.systemUptime
    var input: MLXArray
    var tokens: [Int] = []
    /// 送り済みの文字（毎回全部を読み直し、増えた分だけ送る。文字の途中で切れないように）
    var sent = ""
    public private(set) var finished = false
    /// 仕事の種類: 返事、自動の要約、画像を1枚ずつ読んだメモ（要約とメモは途中の文字を送らない）
    public enum Kind { case answer, summary, note, agent }
    public var kind = Kind.answer
    public var isSummary: Bool { kind != .answer }

    /// messages: [["role": "user" | "assistant" | "system", "content": 文]]
    /// images: 最後の利用者のメッセージに付けた画像（2.0。2.0.0b10 からはメモリの中の画像も。平文の一時ファイルを作らないため）。前の番の画像は渡さない（遅く、メモリも使うため）
    init(id: String, polisher: Polisher, messages: [[String: String]], images: [UserInput.Image] = [], maxTokens: Int) throws {
        guard polisher.context != nil else { throw ChatError.noLocalModel }
        self.id = id
        self.maxTokens = maxTokens
        if images.isEmpty {
            context = polisher.context!
        } else {
            guard let seeing = polisher.visionContext else { throw ChatError.noVision }
            context = seeing
        }
        let tokenizer = context.tokenizer
        var stop = Set(Polisher.endMarks.compactMap { tokenizer.convertTokenToId($0) })
        if let eos = tokenizer.eosToken, let t = tokenizer.convertTokenToId(eos) { stop.insert(t) }
        self.stop = stop
        let model = context.model
        cache = try model.newCache(parameters: nil)
        if images.isEmpty {
            let prompt = try tokenizer.applyChatTemplate(
                messages: messages.map { $0 as [String: any Sendable] }, tools: nil, additionalContext: ["enable_thinking": false])
            // 最後の1語を残して通す（Polisher.greedy と同じ段取り）
            let all = MLXArray(prompt.map { Int32($0) })
            var done = 0
            while prompt.count - done > 1 {
                let n = min(2048, prompt.count - done - 1)
                _ = model(LMInput.Text(tokens: all[done ..< done + n][.newAxis]), cache: cache, state: nil)
                eval(cache.flatMap { $0.state })
                done += n
            }
            input = all[done...]
        } else {
            // 画像あり: 画像の処理で入力を作り、画像の実装で一度に通す。最初の1語はその点から選ぶ
            var chat: [Chat.Message] = []
            if !messages.contains(where: { $0["role"] == "system" }) { chat.append(.system(ChatJob.imageHint)) }
            let lastUser = messages.lastIndex { $0["role"] == "user" }
            for (i, m) in messages.enumerated() {
                let text = m["content"] ?? ""
                switch m["role"] {
                case "system": chat.append(.system(text + "\n" + ChatJob.imageHint))
                case "assistant": chat.append(.assistant(text))
                default: chat.append(.user(text, images: i == lastUser ? images : []))
                }
            }
            nonisolated(unsafe) let processor = context.processor
            nonisolated(unsafe) let request = UserInput(chat: chat, additionalContext: ["enable_thinking": false])
            let prepared = try waitFor { try await processor.prepare(input: request) }
            let first: Int
            switch try model.prepare(prepared, cache: cache, state: nil, prefill: PrefillParameters()) {
            case .logits(let output):
                first = argMax(output.logits[0..., -1, 0...], axis: -1).item(Int.self)
            case .tokens(let rest):
                let logits = model(rest[text: .newAxis], cache: cache, state: nil).logits[0..., -1, 0...]
                first = argMax(logits, axis: -1).item(Int.self)
            }
            if stop.contains(first) { finished = true } else { tokens.append(first) }
            input = MLXArray([Int32(first)])
        }
    }

    /// 画像の文字を書き起こす時の頼み方。言わないと、値段の列を全角の空白で揃えようとして止まらなかった（docs/dev/llm-glimmer-2026-12.md）
    static let imageHint = "画像の文字を書き起こす時は、位置や空白を再現せず、1行ずつ、区切りは半角スペース1つで書いてください。"

    /// 最大 count 語だけ進める。増えた文字を返す（無ければ空）
    func step(_ count: Int) -> String {
        guard !finished else { return "" }
        let model = context.model
        for _ in 0 ..< count {
            let logits = model(LMInput.Text(tokens: input[.newAxis]), cache: cache, state: nil).logits[0..., -1, 0...]
            let token = argMax(logits, axis: -1).item(Int.self)
            if stop.contains(token) || tokens.count >= maxTokens {
                finished = true
                break
            }
            tokens.append(token)
            input = MLXArray([Int32(token)])
        }
        let text0 = context.tokenizer.decode(tokenIds: Array(tokens.suffix(24)), skipSpecialTokens: true)
        // 空白だけが続いたら止める（画像の書き起こしで、列を揃えようとして止まらなくなる時の見張り）
        if !finished, text0.count >= 24, text0.suffix(24).allSatisfy({ $0 == " " || $0 == "　" || $0 == "\t" }) { finished = true }
        let text = context.tokenizer.decode(tokenIds: tokens, skipSpecialTokens: true)
        // 文字の途中（壊れた文字）で終わっている時は、次に回す
        if !finished, text.hasSuffix("\u{FFFD}") { return "" }
        guard text.count > sent.count, text.hasPrefix(sent) else { return "" }
        let delta = String(text.dropFirst(sent.count))
        sent = text
        return delta
    }

    var text: String { sent }

    // MARK: 自動の要約（2.0.0b2）

    /// 会話が budget 語（返事の分 reserve を除く）に収まらなければ、古い部分と最近の部分に分ける。収まるなら nil。
    /// 最近の部分は、使える量の半分まで（最後のメッセージは必ず入れる）。古い部分が無ければ（1つが長いだけ）要約しない
    static func splitForSummary(polisher: Polisher, messages: [[String: String]], budget: Int, reserve: Int)
        -> (older: [[String: String]], recent: [[String: String]], tokens: Int)?
    {
        guard let tokenizer = polisher.context?.tokenizer else { return nil }
        let counts = messages.map { tokenizer.encode(text: $0["content"] ?? "", addSpecialTokens: false).count + 8 }
        let total = counts.reduce(0, +)
        let room = max(budget - reserve, 1024)
        guard total > room else { return nil }
        var keep = 0, used = 0
        for count in counts.reversed() {
            if keep > 0, used + count > room / 2 { break }
            used += count
            keep += 1
        }
        // 最近の部分は利用者のメッセージから始める（答えだけが残らないように）
        while keep < messages.count, messages[messages.count - keep]["role"] == "assistant" { keep += 1 }
        let olderCount = messages.count - keep
        guard olderCount > 0 else { return nil }
        return (Array(messages[..<olderCount]), Array(messages[olderCount...]), total)
    }

    static let summaryMark = "これまでの会話の要約:"

    /// 古い部分を要約させる頼み
    static func summaryRequest(_ older: [[String: String]]) -> [[String: String]] {
        let transcript = older.map { m -> String in
            let text = m["content"] ?? ""
            switch m["role"] {
            case "assistant": return "AI: " + text
            case "system": return text.hasPrefix(summaryMark) ? "（前の要約）" + text.dropFirst(summaryMark.count) : "（指示）" + text
            default: return "利用者: " + text
            }
        }.joined(separator: "\n\n")
        return [
            ["role": "system", "content": "あなたは会話の記録係です。会話を、あとで続きを話すためのメモに要約します。"],
            ["role": "user", "content": """
                次の会話を、日本語で、箇条書きで要約してください。
                - 利用者の目的、決まったこと、数字・名前・日付などの事実、まだ終わっていない頼みを残す
                - あいさつや言い回しは省く。600語以内

                \(transcript)
                """],
        ]
    }

    // MARK: 画像を順番に読む（2.0.0b3）

    /// 2枚以上の画像は、1枚ずつ読んでメモにし、そのメモで答える（一度に全部を通すと、メモリと時間が枚数の分だけ増える）
    static func noteRequest(question: String, index: Int, total: Int) -> [[String: String]] {
        [
            ["role": "system", "content": imageHint],
            ["role": "user", "content": """
                利用者は\(total)枚の画像を付けて、次のように頼んでいます。
                「\(question)」
                これは\(index)枚目です。あとでこの頼みに答えられるよう、この画像の内容をメモにしてください。
                - 文字はすべて書き起こす。数字・名前・日付はそのまま
                - 図・写真・画面は、何が写っているかを具体的に
                - 頼みへの答えはまだ書かない
                """],
        ]
    }

    /// 最後の利用者のメッセージに、画像のメモを足す
    static func withNotes(_ messages: [[String: String]], _ notes: [String]) -> [[String: String]] {
        guard let last = messages.lastIndex(where: { $0["role"] == "user" }) else { return messages }
        var result = messages
        let body = notes.enumerated().map { "【\($0.offset + 1)枚目】\n\($0.element)" }.joined(separator: "\n\n")
        result[last]["content"] = (messages[last]["content"] ?? "") + "\n\n（付けた画像\(notes.count)枚の内容。画像は1枚ずつ読んでメモにしてある）\n" + body
        return result
    }

    /// 要約を system に入れて、最近のやりとりの前に置く
    static func withSummary(_ summary: String, _ recent: [[String: String]]) -> [[String: String]] {
        [["role": "system", "content": summaryMark + "\n" + summary]] + recent.filter { $0["role"] != "system" }
    }
    var seconds: Double { ProcessInfo.processInfo.systemUptime - began }
}

public enum ChatError: Error, CustomStringConvertible {
    case noLocalModel
    case noVision
    public var description: String {
        switch self {
        case .noLocalModel: return "チャットには手元の LLM が必要です（外部の LLM や「使わない」では使えません）"
        case .noVision: return "今のモデルは画像を読めません（Gemma 4 など、画像を読めるモデルが必要です）"
        }
    }
}

/// 1回の頼みの段取り（2.0.0b3）: 要約 → 画像を1枚ずつ → 返事。Server が1段ずつ ChatJob を作って進める
final class ChatPlan {
    let id: String
    var messages: [[String: String]]
    /// 1枚ずつ読む画像（2枚以上の時）。1枚だけなら answerImages でそのまま見せる
    var queue: [UserInput.Image]
    let total: Int
    var answerImages: [UserInput.Image]
    var notes: [String] = []
    let limit: Int
    var summaryCount = 0
    /// 頼みを受けた時刻（chat_done の seconds は、要約と画像を読んだ時間も含める）
    let started: Double? = ProcessInfo.processInfo.systemUptime

    init(id: String, messages: [[String: String]], images: [UserInput.Image], limit: Int) {
        self.id = id
        self.messages = messages
        self.limit = limit
        total = images.count
        queue = images.count >= 2 ? images : []
        answerImages = images.count >= 2 ? [] : images
    }

    var question: String { messages.last(where: { $0["role"] == "user" })?["content"] ?? "" }
}
