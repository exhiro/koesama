// 別のLLMに指示を実行させる（OpenAI 形式の chat/completions）。Python の remote.py を写したもの。
// 送るのは文字だけで、音声は送らない。URL が自分の Mac（127.0.0.1 / localhost）以外なら、文字は外へ出る。
// 0.8.1 から、整え（polish）にも使える（Polisher(remote:)。勧めない設定。docs/memory.md）
// 0.8.3 から、URL が api.anthropic.com なら Claude API 本来の形式（/v1/messages）で送る（OpenAI 形式の入り口は「試す用」とされているため）
import Foundation

let remoteSystem = """
あなたは音声入力ソフトの一部です。<入力>の中身は、ユーザーが話した言葉を音声認識で文字にしたものです（聞き違いが混ざることがあります）。
<指示>に従って<入力>を処理し、結果だけを出力してください。出力はそのままユーザーのカーソル位置に入力されます。
前置き、あいさつ、「以下が結果です」のような説明、タグは付けません。
"""

let thinkBlock = try! NSRegularExpression(pattern: "<think>.*?</think>", options: [.dotMatchesLineSeparators])

func removeThinking(_ text: String) -> String {
    let ns = text as NSString
    return Py.strip(thinkBlock.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: ""))
}

public struct Polished {
    public let text: String  // 採用した文章（LLM の出力が不適切なら元の文章）
    public let rawOutput: String
    public let accepted: Bool
    public let seconds: Double
}

public struct Remote: Sendable {
    public let name: String
    public let url: String
    public let model: String
    public let keyEnv: String
    /// 頼みに足す項目（JSON の object。models.txt の4つ目。0.8.5）。例: {"chat_template_kwargs": {"thinking": false}}
    public let extra: String

    public init(name: String, url: String, model: String, keyEnv: String = "", extra: String = "") {
        self.name = name
        self.url = url
        self.model = model
        self.keyEnv = keyEnv
        self.extra = extra
    }

    /// 待ち方（0.8.5）。返事の見出しが届くまで first 秒、少しずつ届く間は idle 秒届かなければ、全体で total 秒であきらめる。
    /// 少しずつ送らないサーバーは、全部できてから見出しが届くので、first の中で答えが要る
    struct Wait {
        let first: TimeInterval, idle: TimeInterval, total: TimeInterval
        /// 整え: 話すたびに待たせないため短め。文字が届き続ける間は待つ
        static let polish = Wait(first: 20, idle: 10, total: 60)
        /// 指示（翻訳など）: 長くなるので長めに待つ
        static let instruct = Wait(first: 180, idle: 60, total: 180)
    }
    static let timeout: TimeInterval = Wait.instruct.total

    var host: String? { URLComponents(string: url)?.host }
    var local: Bool { Remote.isLoopback(host ?? "") }
    /// http を許すのは、この Mac の中だけ（意図して、LAN の http も拒否する。0.8.1 で LAN を許したが、0.8.2 で戻した）。
    /// LAN のアドレス（192.168.x.x など）はカフェなどの Wi-Fi でも使われ、http では相手が本物か確かめられない。
    /// 自宅で設定した宛先と同じアドレスを別の機器が名乗れば、話した文章と API キーがそこへ送られる（docs/external-llm.md）
    var plainAllowed: Bool { local }

    static func isLoopback(_ host: String) -> Bool { ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host.lowercased()) }

    /// Claude API（Anthropic）の宛先か。そうなら /v1/messages の形式で送る
    var isClaude: Bool { Remote.isClaudeHost(host ?? "") }
    static func isClaudeHost(_ host: String) -> Bool {
        #if DEBUG
        // 試験用（デバッグ版だけ）: 偽のサーバーを Claude API として扱う
        if let test = ProcessInfo.processInfo.environment["KOTODAMA_TEST_CLAUDE_HOST"], host == test { return true }
        #endif
        return host.lowercased() == "api.anthropic.com"
    }
    /// Claude API の版（anthropic-version）。この版では temperature などを送ると 400 になる
    static let claudeVersion = "2026-10-21"

    enum RemoteError: Error, CustomStringConvertible {
        case insecure(String), http(Int), redirected(String), badReply, timedOut
        var description: String {
            switch self {
            case .insecure(let name): return "\(name): http:// はこの Mac の中（127.0.0.1）だけです。ほかは https:// の URL にしてください"
            case .http(let code): return "HTTP Error \(code)"
            case .redirected(let to): return "転送には従いません（\(to)）"
            case .badReply: return "返事を読めません"
            case .timedOut: return "時間切れ（返事が来ない、または途中で止まった）"
            }
        }
    }

    public func ask(_ text: String, _ instruction: String, key: String?, progress: Progress? = nil) throws -> Polished {
        let began = Date()
        let out = try chat(system: remoteSystem, user: "<指示>\(instruction)</指示>\n<入力>\(text)</入力>", key: key,
                           wait: .instruct, deterministic: false, maxTokens: 4096, progress: progress)
        return Polished(text: out.isEmpty ? text : out, rawOutput: out, accepted: !out.isEmpty, seconds: Date().timeIntervalSince(began))
    }

    /// 届いた途中の答えと、考えた部分の字数（アプリのポップアップに出す）
    public typealias Progress = (_ text: String, _ thinking: Int) -> Void

    /// 1回の問い合わせ。少しずつ受け取る（stream）。
    /// deterministic なら温度 0（Claude は effort low）を頼む。maxTokens で書く量に上限を付ける。models.txt の extra も足す。
    /// これらを受け付けないサーバー（400）には、付けずに頼み直し、以後その LLM には付けない
    func chat(system: String, user: String, key: String?, wait: Wait, deterministic: Bool, maxTokens: Int?, progress: Progress? = nil) throws -> String {
        let key = resolvedKey(key)
        if !RemoteMemory.isPlain(name) {
            do {
                return try send(try request(system, user, key, wait, deterministic: deterministic, maxTokens: maxTokens, extras: true), wait, progress)
            } catch RemoteError.http(400) {
                RemoteMemory.markPlain(name)
                logLine("外部の LLM \(name): 足した項目（温度・上限・extra）を受け付けないので、付けずに頼み直します")
            }
        }
        return try send(try request(system, user, key, wait, deterministic: false, maxTokens: nil, extras: false), wait, progress)
    }

    /// URL の末尾に道を足す（http の決まりもここで確かめる）
    private func endpoint(_ path: String) throws -> URL {
        let scheme = URLComponents(string: url)?.scheme ?? ""
        if scheme != "https" && !(scheme == "http" && plainAllowed) { throw RemoteError.insecure(name) }
        guard let endpoint = URL(string: String(url.reversed().drop(while: { $0 == "/" }).reversed()) + path) else { throw RemoteError.badReply }
        return endpoint
    }

    private func resolvedKey(_ key: String?) -> String {
        var key = key ?? ""
        if key.isEmpty && !keyEnv.isEmpty { key = ProcessInfo.processInfo.environment[keyEnv] ?? "" }
        return key
    }

    /// models.txt の extra（JSON の object）。読めなければ足さない
    var extraFields: [(String, JSON)] {
        guard !extra.isEmpty, let parsed = try? JSON.parse(extra), case .object(let items) = parsed else { return [] }
        return items
    }

    private func request(_ system: String, _ user: String, _ key: String, _ wait: Wait, deterministic: Bool, maxTokens: Int?, extras: Bool) throws -> URLRequest {
        var fields: [(String, JSON)]
        var request: URLRequest
        if isClaude {
            // Claude API の Messages（POST /v1/messages）。温度は送らない。キーは x-api-key
            fields = [
                ("model", .string(model)),
                ("max_tokens", .int(16000)),
                ("system", .string(system)),
                ("messages", .array([.object([("role", "user"), ("content", .string(user))])])),
                ("stream", true),
            ]
            if deterministic { fields.append(("output_config", .object([("effort", "low")]))) }
            request = URLRequest(url: try endpoint("/messages"), timeoutInterval: wait.total)
            request.setValue(Remote.claudeVersion, forHTTPHeaderField: "anthropic-version")
            if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
        } else {
            fields = [
                ("model", .string(model)),
                ("messages", .array([
                    .object([("role", "system"), ("content", .string(system))]),
                    .object([("role", "user"), ("content", .string(user))]),
                ])),
                ("stream", true),
            ]
            if deterministic { fields.append(("temperature", .int(0))) }
            if let maxTokens { fields.append(("max_tokens", .int(maxTokens))) }
            request = URLRequest(url: try endpoint("/chat/completions"), timeoutInterval: wait.total)
            if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        }
        if extras {
            // extra は後から足し、同じ名前があれば置き換える（利用者の指定を優先する）
            for (k, v) in extraFields {
                if let i = fields.firstIndex(where: { $0.0 == k }) { fields[i] = (k, v) } else { fields.append((k, v)) }
            }
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(JSON.object(fields).text.utf8)
        return request
    }

    /// 送って、少しずつ受け取る。少しずつ送らないサーバー（JSON がまとめて届く）にも対応する
    private func send(_ request: URLRequest, _ wait: Wait, _ progress: Progress?) throws -> String {
        let reader = StreamReader(claude: isClaude, progress: progress)
        // 毎回の使い捨ての設定: クッキー・キャッシュ・資格情報を残さない
        let session = URLSession(configuration: .ephemeral, delegate: reader, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: request)
        task.resume()
        let began = Date()
        while reader.done.wait(timeout: .now() + 0.25) == .timedOut {
            let now = Date()
            let (headers, last) = reader.activity()
            let late = now.timeIntervalSince(began) > wait.total
                || (headers == nil && now.timeIntervalSince(began) > wait.first)
                || (headers != nil && reader.streaming && now.timeIntervalSince(last ?? headers!) > wait.idle)
            if late {
                // つなぎを切る（少しずつ送っているサーバーは、これで書くのをやめる）
                task.cancel()
                _ = reader.done.wait(timeout: .now() + 2)
                throw RemoteError.timedOut
            }
        }
        return try reader.result()
    }
}

/// 足した項目を受け付けなかった LLM を覚えておく（毎回 400 で頼み直さないように。エンジンが動いている間だけ）
enum RemoteMemory {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var plain: Set<String> = []
    static func isPlain(_ name: String) -> Bool { lock.lock(); defer { lock.unlock() }; return plain.contains(name) }
    static func markPlain(_ name: String) { lock.lock(); plain.insert(name); lock.unlock() }
    static func forget() { lock.lock(); plain.removeAll(); lock.unlock() }
}

/// 返事を少しずつ受け取る（OpenAI 形式と Claude の SSE）。転送には従わない（転送先が別のサーバーでも、キーを付けたまま送らないように）
private final class StreamReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let claude: Bool
    let progress: Remote.Progress?
    let done = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var headersAt: Date?
    private var lastAt: Date?
    private(set) var streaming = false
    private var status = 0
    private var buffer = Data()
    private var whole = Data()
    private var text = ""
    private var thinking = 0
    private var refused = false
    private var failure: Error?
    private var redirect: String?

    init(claude: Bool, progress: Remote.Progress?) {
        self.claude = claude
        self.progress = progress
    }

    func activity() -> (Date?, Date?) { lock.lock(); defer { lock.unlock() }; return (headersAt, lastAt) }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        lock.lock(); redirect = request.url?.absoluteString ?? "?"; lock.unlock()
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        lock.lock()
        headersAt = Date()
        status = http?.statusCode ?? 0
        streaming = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").contains("text/event-stream")
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        lastAt = Date()
        guard streaming, (200..<300).contains(status) else { whole.append(data); lock.unlock(); return }
        buffer.append(data)
        var lines: [String] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            lines.append(String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self))
            buffer.removeSubrange(buffer.startIndex...nl)
        }
        lock.unlock()
        var changed = false
        for line in lines {
            let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { continue }
            guard let event = try? JSON.parse(payload) else { continue }
            if take(event) { changed = true }
        }
        if changed, let progress {
            let (shown, n) = view()
            progress(shown, n)
        }
    }

    /// 1つの出来事を取り込む。文字が増えたら true
    private func take(_ event: JSON) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claude {
            switch event["type"]?.string {
            case "content_block_delta":
                if let piece = event["delta"]?["text"]?.string { text += piece; return true }
                if let piece = event["delta"]?["thinking"]?.string { thinking += piece.count; return true }
            case "message_delta":
                if event["delta"]?["stop_reason"]?.string == "refusal" { refused = true }
            case "error":
                failure = Remote.RemoteError.badReply
            default: break
            }
            return false
        }
        guard case .array(let choices)? = event["choices"], let delta = choices.first?["delta"] else { return false }
        var grew = false
        if let piece = delta["reasoning_content"]?.string ?? delta["reasoning"]?.string, !piece.isEmpty { thinking += piece.count; grew = true }
        if let piece = delta["content"]?.string, !piece.isEmpty { text += piece; grew = true }
        return grew
    }

    /// 画面に出す途中の答え。本文の中の <think>…</think> は、考えた字数に数える
    private func view() -> (String, Int) {
        lock.lock(); defer { lock.unlock() }
        var shown = text, n = thinking
        if let open = shown.range(of: "<think>") {
            if let close = shown.range(of: "</think>", range: open.upperBound..<shown.endIndex) {
                n += shown.distance(from: open.upperBound, to: close.lowerBound)
                shown = String(shown[close.upperBound...])
            } else {
                n += shown.distance(from: open.upperBound, to: shown.endIndex)
                shown = String(shown[..<open.lowerBound])
            }
        }
        return (Py.strip(shown), n)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        if let error, failure == nil { failure = redirect.map { Remote.RemoteError.redirected($0) } ?? error }
        lock.unlock()
        done.signal()
    }

    func result() throws -> String {
        lock.lock(); defer { lock.unlock() }
        if let redirect { throw Remote.RemoteError.redirected(redirect) }
        if let failure { throw failure }
        guard (200..<300).contains(status) else { throw Remote.RemoteError.http(status) }
        if streaming { return refused ? "" : removeThinking(text) }
        // 少しずつ送らないサーバー: まとめて届いた JSON を読む
        guard let reply = try? JSON.parse(String(decoding: whole, as: UTF8.self)) else { throw Remote.RemoteError.badReply }
        if claude {
            if reply["stop_reason"]?.string == "refusal" { return "" }
            guard case .array(let blocks)? = reply["content"] else { throw Remote.RemoteError.badReply }
            return Py.strip(blocks.filter { $0["type"]?.string == "text" }.compactMap { $0["text"]?.string }.joined())
        }
        guard case .array(let choices)? = reply["choices"], let first = choices.first, let message = first["message"] else {
            throw Remote.RemoteError.badReply
        }
        return removeThinking(message["content"]?.string ?? "")
    }
}
