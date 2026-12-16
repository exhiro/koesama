import Foundation
import Security

/// 設定ファイル（vocab.txt / commands.txt / models.txt）の読み書き。
/// ファイルが正本で、エンジンはこれを読む。設定画面はここを通して読み書きする。
/// 画面から保存すると、ファイルに手で書いたコメントは消える（先頭の説明だけ書き直す）。
struct VocabEntry: Identifiable, Equatable {
    let id = UUID()
    var text = ""
    var readings = ""  // 読み。複数はカンマ区切り
}

/// 画面の語（screen_words.txt の1行）: 画面に出ていて、実際に話した言葉。読みは、エンジンがLLMに聞いて付けたカタカナ
struct ScreenWordEntry: Identifiable, Equatable {
    var id: String { text }
    var text: String
    var reading: String
    var day: String  // 最後に使った日（2026-12-01）
}

struct CommandEntry: Identifiable, Equatable {
    let id = UUID()
    var trigger = ""
    var instruction = ""
    var model = ""  // 空 = このMacの中の小さいLLM
}

struct ModelEntry: Identifiable, Equatable {
    let id = UUID()
    var name = ""
    var url = ""
    var model = ""
    var keyEnv = ""  // APIキーを環境変数で渡す場合の変数名（手で書いた分を保つだけ。画面には出さない）
    var extra = ""  // 頼みに足す項目（JSON の object。0.8.5。上級者向け）
    var key = ""  // APIキー。ファイルには書かず、キーチェーンに入れる
}

struct ConfigFiles {
    let root: URL

    /// 初めての起動で、単語帳・指示・別のLLMのファイルが無ければ、.app に入れたひな形を置く（配る形のときだけある）
    func installTemplates() {
        guard let templates = Bundle.main.resourceURL?.appendingPathComponent("templates", isDirectory: true) else { return }
        let fm = FileManager.default
        for name in ["vocab.txt", "commands.txt", "models.txt"] {
            let target = root.appendingPathComponent(name)
            let source = templates.appendingPathComponent(name)
            if !fm.fileExists(atPath: target.path), fm.fileExists(atPath: source.path) {
                try? fm.copyItem(at: source, to: target)
            }
        }
    }

    private static func lines(_ url: URL) -> [(String, String)] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let body = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            guard let equal = body.firstIndex(of: "=") else { return nil }
            let left = body[..<equal].trimmingCharacters(in: .whitespaces)
            let right = body[body.index(after: equal)...].trimmingCharacters(in: .whitespaces)
            return left.isEmpty ? nil : (left, right)
        }
    }

    /// ファイルの1行に収まる形にする（改行と # は使えない）。
    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "#", with: "＃")
            .trimmingCharacters(in: .whitespaces)
    }

    func loadVocab() -> [VocabEntry] {
        Self.lines(root.appendingPathComponent("vocab.txt")).map { VocabEntry(text: $0.0, readings: $0.1) }
    }

    private var screenWordsURL: URL { root.appendingPathComponent("screen_words.txt") }

    /// 画面の語、利用者が消した語（「!表記」の行。もう使わない・覚え直さない）、保持の日数（0 は消さない）
    func loadScreenWords() -> (words: [ScreenWordEntry], blocked: [String], days: Int) {
        var words: [ScreenWordEntry] = []
        var days = 0
        for (left, right) in Self.lines(screenWordsURL) where !left.hasPrefix("!") {
            if left == "保持" {
                days = Int(right) ?? 0
                continue
            }
            let parts = right.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            words.append(ScreenWordEntry(text: left, reading: parts.first ?? "", day: parts.count > 1 ? parts[1] : ""))
        }
        let text = (try? String(contentsOf: screenWordsURL, encoding: .utf8)) ?? ""
        let blocked = text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let body = line.trimmingCharacters(in: .whitespaces)
            return body.hasPrefix("!") ? String(body.dropFirst()).trimmingCharacters(in: .whitespaces) : nil
        }
        return (words, blocked, days)
    }

    func saveScreenWords(_ words: [ScreenWordEntry], blocked: [String], days: Int) throws {
        var text = "# 画面の語: 画面に出ていて、実際に話した言葉と、その読み・最後に使った日。設定画面から見て消せる。\n"
        text += "# 「!」は消した語（もう使わない）。「保持」は、最後に使ってから消すまでの日数（0 は消さない）。\n"
        text += "保持=\(days)\n"
        for entry in words { text += "\(entry.text)=\(entry.reading),\(entry.day)\n" }
        for term in blocked.sorted() { text += "!\(term)\n" }
        try text.write(to: screenWordsURL, atomically: true, encoding: .utf8)
    }

    /// 画面の語のファイルを消す。
    func deleteScreenWords() {
        try? FileManager.default.removeItem(at: screenWordsURL)
    }

    /// .app に入れたひな形の指示（おすすめ）。配る形のときだけある（0.8.7）
    static func recommendedCommands() -> [CommandEntry] {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("templates/commands.txt") else { return [] }
        return lines(url).compactMap { left, right in
            guard !right.isEmpty, left != "自由指示" else { return nil }
            return CommandEntry(trigger: left, instruction: right)
        }
    }

    func loadCommands() -> (commands: [CommandEntry], keywords: String) {
        var commands: [CommandEntry] = []
        var keywords: [String] = []
        for (left, right) in Self.lines(root.appendingPathComponent("commands.txt")) where !right.isEmpty {
            if left == "自由指示" {
                keywords += right.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                continue
            }
            let parts = left.split(separator: "@", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            commands.append(CommandEntry(trigger: parts[0], instruction: right, model: parts.count > 1 ? parts[1] : ""))
        }
        return (commands, keywords.filter { !$0.isEmpty }.joined(separator: ","))
    }

    /// 頼みに足す項目を1行の JSON にする。JSON の object でなければ空（書かない）
    static func compactExtra(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data), object is [String: Any],
              let line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return "" }
        return String(decoding: line, as: UTF8.self)
    }

    /// 足す項目の欄が、空か、JSON の object として読めるか
    static func extraIsValid(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !compactExtra(text).isEmpty
    }

    func loadModels() -> [ModelEntry] {
        Self.lines(root.appendingPathComponent("models.txt")).compactMap { name, rest in
            // 4つ目（0.8.5）は JSON。中に「,」があるので、最初の3つの「,」でだけ分ける
            let parts = rest.split(separator: ",", maxSplits: 3, omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard parts.count >= 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
            return ModelEntry(
                name: name, url: parts[0], model: parts[1], keyEnv: parts.count > 2 ? parts[2] : "",
                extra: parts.count > 3 ? parts[3] : "", key: Keychain.get(name) ?? "")
        }
    }

    func save(vocab: [VocabEntry], commands: [CommandEntry], keywords: String, models: [ModelEntry]) throws {
        var text = "# 語彙登録: 1行に「表記=読み,読み」。読みは省略可。#以降はコメント。\n"
        text += "# アプリの設定画面から保存すると、このファイルは書き直される。\n"
        for entry in vocab where !Self.clean(entry.text).isEmpty {
            let readings = Self.clean(entry.readings).replacingOccurrences(of: "、", with: ",")
            text += readings.isEmpty ? "\(Self.clean(entry.text))\n" : "\(Self.clean(entry.text))=\(readings)\n"
        }
        try text.write(to: root.appendingPathComponent("vocab.txt"), atomically: true, encoding: .utf8)

        text = "# 指示。1行に「合言葉=指示」。上から順に、録音中の数字キー 1, 2, 3 … に割り当たる。\n"
        text += "# 「合言葉@名前=指示」は、models.txt の「名前」のLLMで実行する。\n"
        text += "# アプリの設定画面から保存すると、このファイルは書き直される。\n"
        for entry in commands where !Self.clean(entry.trigger).isEmpty && !Self.clean(entry.instruction).isEmpty {
            let trigger = Self.clean(entry.trigger).replacingOccurrences(of: "@", with: "＠")
                .replacingOccurrences(of: "=", with: "＝")
            text += entry.model.isEmpty ? trigger : "\(trigger)@\(entry.model)"
            text += "=\(Self.clean(entry.instruction))\n"
        }
        let words = Self.clean(keywords).replacingOccurrences(of: "、", with: ",")
        if !words.isEmpty {
            text += "\n# 自由な指示: この言葉の後ろに言ったことを、そのまま指示として使う。\n自由指示=\(words)\n"
        }
        try text.write(to: root.appendingPathComponent("commands.txt"), atomically: true, encoding: .utf8)

        text = "# 指示を実行させる別のLLM（OpenAI形式）。1行に「名前=URL,モデル名」。\n"
        text += "# 4つ目に、頼みに足す項目を JSON で書ける（例: 名前=URL,モデル名,,{\"chat_template_kwargs\": {\"thinking\": false}}）。\n"
        text += "# APIキーはここには書かない（アプリの設定画面で入れると、キーチェーンに保存される）。\n"
        text += "# アプリの設定画面から保存すると、このファイルは書き直される。\n"
        for entry in models where !Self.clean(entry.name).isEmpty {
            let fields = [entry.url, entry.model].map { Self.clean($0).replacingOccurrences(of: ",", with: "") }
            guard !fields[0].isEmpty, !fields[1].isEmpty else { continue }
            let name = Self.modelName(entry.name)
            let extra = Self.compactExtra(entry.extra)
            text += "\(name)=\(fields[0]),\(fields[1])"
                + (entry.keyEnv.isEmpty && extra.isEmpty ? "" : ",\(Self.clean(entry.keyEnv).replacingOccurrences(of: ",", with: ""))")
                + (extra.isEmpty ? "" : ",\(extra)") + "\n"
            Keychain.set(name, entry.key.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        try text.write(to: root.appendingPathComponent("models.txt"), atomically: true, encoding: .utf8)
    }

    /// 名前に使えない文字（区切りに使う文字）を除く。
    static func modelName(_ name: String) -> String {
        clean(name).filter { !"=@, ".contains($0) }
    }

    /// エンジンへ渡すAPIキー（名前 → キー）。
    func keys() -> [String: String] {
        var out: [String: String] = [:]
        for entry in loadModels() where !entry.key.isEmpty { out[entry.name] = entry.key }
        return out
    }
}

/// APIキーの置き場所（macOS のキーチェーン）。
enum Keychain {
    /// 開発の形（識別子 haas2me-app）は前からの名前のまま。配る形は識別子ごとに分ける（取り除く時に、開発の形のキーまで消さないように）
    private static let service: String = {
        let id = Bundle.main.bundleIdentifier ?? "haas2me-app"
        return id == "haas2me-app" ? "haas2me.llm-key" : "\(id).llm-key"
    }()

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static var serviceName: String { service }

    /// キーは全部まとめて1つの項目（account "keys"、中身は {名前: キー} の JSON）に置く（0.12.9）。
    /// 自作の証明書で署名した版は、更新のたびにキーチェーンが項目ごとに「使用を許可しますか」と聞き直す。
    /// 0.12.7 で同じ項目を何度も読むのはやめたが、LLM が2つあると2回聞かれた → 1つにまとめ、更新後は1回だけに。
    /// 前の版の、名前ごとの項目は、初めて読む時に移して消す（その時だけ、項目ごとに聞かれる）
    private static let bundleAccount = "keys"
    private static var bundle: [String: String]?
    private static var tried: Set<String> = []  // 名前ごとの古い項目を見に行ったもの（拒まれても何度も聞かない）
    private static let lock = NSLock()

    /// このアプリが入れたキーを全部消す（取り除く時）
    static func deleteAll() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        while SecItemDelete(q as CFDictionary) == errSecSuccess {}
        lock.lock(); bundle = [:]; tried.removeAll(); lock.unlock()
    }

    static func get(_ account: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        var keys = loadBundle()
        if let key = keys[account] { return key }
        guard !tried.contains(account) else { return nil }
        tried.insert(account)
        // 前の版の名前ごとの項目があれば、まとめの方へ移す
        guard let legacy = read(account), !legacy.isEmpty else { return nil }
        keys[account] = legacy
        if writeBundle(keys) { SecItemDelete(query(account) as CFDictionary) }
        return legacy
    }

    static func set(_ account: String, _ value: String) {
        lock.lock(); defer { lock.unlock() }
        var keys = loadBundle()
        if !tried.contains(account) {
            tried.insert(account)
            SecItemDelete(query(account) as CFDictionary)  // 前の版の項目は使わない
        }
        if (keys[account] ?? "") == value { return }
        if value.isEmpty { keys[account] = nil } else { keys[account] = value }
        _ = writeBundle(keys)
    }

    /// 改名の前のアプリ（Kotodama）のキーを、こちらへ写す（0.16.0）。こちらに同じ名前のキーがあれば、こちらを残す。
    /// 前のアプリの項目は消す（同じ証明書の別のアプリなので、読む時と消す時にキーチェーンの確認が出ることがある）
    @discardableResult
    static func importLegacy(service legacy: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        let old: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: legacy, kSecAttrAccount as String: bundleAccount]
        var q = old
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
            let found = try? JSONDecoder().decode([String: String].self, from: data), !found.isEmpty
        else { return 0 }
        var keys = loadBundle()
        var added = 0
        for (name, key) in found where keys[name] == nil && !key.isEmpty {
            keys[name] = key
            added += 1
        }
        if added == 0 || writeBundle(keys) { SecItemDelete(old as CFDictionary) }
        return added
    }

    /// まとめの項目を読む（起動して最初の1回だけキーチェーンへ行く）。呼ぶ時は lock 済み
    private static func loadBundle() -> [String: String] {
        if let bundle { return bundle }
        var keys: [String: String] = [:]
        if let text = read(bundleAccount), let data = text.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            keys = decoded
        }
        bundle = keys
        return keys
    }

    @discardableResult
    private static func writeBundle(_ keys: [String: String]) -> Bool {
        bundle = keys
        guard let json = try? JSONEncoder().encode(keys) else { return false }
        let status = SecItemUpdate(query(bundleAccount) as CFDictionary, [kSecValueData as String: json] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(bundleAccount)
            q[kSecValueData as String] = json
            return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    private static func read(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// OpenAI形式のサーバーに、使えるモデルの一覧を聞く（接続の確認を兼ねる）。
struct ServerError: Error { let message: String }

enum ModelServer {
    /// 宛先が、この Mac の中か外か。http を許すのは、この Mac の中だけ（エンジンの Remote.plainAllowed と同じ決まり）。
    /// LAN の http は意図して拒否する（0.8.2。アドレスでは自宅の LAN かどうかを見分けられず、http では相手が本物か確かめられない）
    enum Reach { case mac, outside }

    static func reach(_ url: String) -> Reach {
        let host = (URL(string: url.trimmingCharacters(in: .whitespaces))?.host ?? "").lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return ["127.0.0.1", "localhost", "::1"].contains(host) ? .mac : .outside
    }

    /// Claude API（Anthropic）の宛先か。エンジンの Remote.isClaude と同じ決まり。そうなら Claude 本来の形式で送る
    static func isClaude(_ url: String) -> Bool {
        (URL(string: url.trimmingCharacters(in: .whitespaces))?.host ?? "").lowercased() == "api.anthropic.com"
    }

    static var plainRefused: String { "http:// はこの Mac の中（127.0.0.1）だけです。LAN の中でも、意図して拒否しています。https:// か、SSH のトンネルを使ってください（説明書の「外部の LLM」）" }

    static func listModels(url: String, key: String) async -> Result<[String], ServerError> {
        let base = url.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let endpoint = URL(string: base + "/models"), endpoint.scheme?.hasPrefix("http") == true else {
            return .failure(ServerError(message: "URL の形が正しくありません（例: http://127.0.0.1:1234/v1）"))
        }
        // APIキーと文章が暗号化されずに流れないよう、また相手が本物か確かめられるよう、この Mac の中以外は https に限る
        guard endpoint.scheme == "https" || reach(url) == .mac else {
            return .failure(ServerError(message: plainRefused))
        }
        let claude = isClaude(url)
        // Claude API（0.8.3）: 一覧は既定で20個ずつなので多めに頼む。キーは x-api-key と版の見出しで送る
        var request = URLRequest(url: claude ? URL(string: base + "/models?limit=1000") ?? endpoint : endpoint, timeoutInterval: 8)
        if claude {
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
        } else if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { return .failure(ServerError(message: "サーバーの返事: \(status)")) }
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                let list = object["data"] as? [[String: Any]]
            else { return .failure(ServerError(message: "つながりましたが、モデルの一覧の形が違います")) }
            return .success(list.compactMap { $0["id"] as? String }.sorted())
        } catch {
            return .failure(ServerError(message: "つながりません: \(error.localizedDescription)"))
        }
    }
}
