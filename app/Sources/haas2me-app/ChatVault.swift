import CryptoKit
import Foundation
import Security

/// チャットの保存を暗号化する（2.0.0b6）。
/// - AES-GCM（256ビット、CryptoKit。部品の追加なし）。会話の JSON と付けた画像を、ファイルごとに封じる
/// - 鍵はアプリが初めて使う時に作り、この Mac のキーチェーンにだけ置く（iCloud に同期しない、この Mac だけ、ロックを解いた後だけ読める）
/// - 封じたファイルの頭は "KSV1"。頭が違う（2.0.0b5 までの平文）は読み、次に書く時に封じる
/// - 鍵を失うと会話は読めない（キーチェーンを作り直した時など）。その時は読めない会話を消さずに残し、新しい鍵で続ける
/// - 2.0.0b7: 鍵が無い時は保存しない（平文に戻さない）。回復キーで鍵を写せる。会話の書き出しは同じ鍵で封じる
enum ChatVault {
    static let magic = Data("KSV1".utf8)
    /// KOESAMA_CHAT_KEY_SERVICE は確かめ用（本物の鍵の項目に触らずに、キーチェーンでの作成と読み出しを試す）
    private static let service = ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY_SERVICE"] ?? "com.exhiro.koesama.chat"
    private static let account = "chat-key-v1"
    private static var cached: SymmetricKey?
    private static let lock = NSLock()

    /// 確かめ用: KOESAMA_CHAT_KEY=test で、キーチェーンを使わず決まった鍵（--maincheck などで実際のキーチェーンに触らないため）
    static var key: SymmetricKey? {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        if ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY"] == "test" {
            cached = SymmetricKey(data: SHA256.hash(data: Data("koesama-test-key".utf8)))
            return cached
        }
        if let data = readKey() {
            cached = SymmetricKey(data: data)
        } else {
            let fresh = SymmetricKey(size: .bits256)
            let data = fresh.withUnsafeBytes { Data($0) }
            if storeKey(data) { cached = fresh }
        }
        return cached
    }

    /// 封じる。鍵が無い（キーチェーンに書けない）時は nil。平文では保存しない（2.0.0b7）
    static func seal(_ plain: Data) -> Data? {
        guard let key else {
            log("チャット: 鍵が無いので保存しませんでした")
            return nil
        }
        return seal(plain, with: key)
    }

    static func seal(_ plain: Data, with key: SymmetricKey) -> Data? {
        guard let box = try? AES.GCM.seal(plain, using: key), let combined = box.combined else { return nil }
        return magic + combined
    }

    /// 開く。頭が "KSV1" で無ければ平文として返す（2.0.0b5 までのファイル）。開けない（鍵が違う）時は nil
    static func open(_ data: Data) -> Data? {
        guard isSealed(data) else { return data }
        guard let key else { return nil }
        return open(data, with: key)
    }

    static func open(_ data: Data, with key: SymmetricKey) -> Data? {
        guard isSealed(data), let box = try? AES.GCM.SealedBox(combined: data.dropFirst(magic.count)) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }

    static func isSealed(_ data: Data) -> Bool { data.prefix(magic.count) == magic }

    private static func readKey() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data, data.count == 32 else { return nil }
        return data
    }

    private static func storeKey(_ data: Data) -> Bool {
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecAttrLabel as String: "KoeSama チャットの暗号鍵", kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, kSecAttrSynchronizable as String: false,
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess { log("チャット: 鍵をキーチェーンに置けませんでした（\(status)）") }
        return status == errSecSuccess
    }

    /// 鍵をキーチェーンから消す（KoeSama を Mac から取り除く時だけ。試験の鍵では何もしない）
    static func deleteKey() {
        lock.lock()
        defer { lock.unlock() }
        cached = nil
        guard ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY"] == nil else { return }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        while SecItemDelete(query as CFDictionary) == errSecSuccess {}
    }

    /// 鍵を入れ替える（回復キーを入力した時）。項目は消さずに書き換える（消した後に書けないと鍵を失うため）
    static func replaceKey(_ key: SymmetricKey) -> Bool {
        let data = key.withUnsafeBytes { Data($0) }
        lock.lock()
        defer { lock.unlock() }
        if ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY"] == "test" {
            cached = key
            return true
        }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound { status = storeKey(data) ? errSecSuccess : errSecIO }
        guard status == errSecSuccess else {
            log("チャット: 鍵を入れ替えられませんでした（\(status)）")
            return false
        }
        cached = key
        return true
    }

    // MARK: 回復キー（2.0.0b7）

    /// 32バイトの鍵＋確かめの2バイトを、読み間違えにくい32種の文字（Crockford の Base32、I L O U を使わない）で。5文字ずつ「-」で区切る（55文字）
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func recoveryCode(for key: SymmetricKey) -> String {
        let raw = key.withUnsafeBytes { Data($0) }
        let bytes = [UInt8](raw + Data(SHA256.hash(data: raw)).prefix(2))
        var chars: [Character] = []
        var buffer = 0
        var bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                chars.append(alphabet[(buffer >> (bits - 5)) & 31])
                bits -= 5
            }
            buffer &= (1 << bits) - 1
        }
        if bits > 0 { chars.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return stride(from: 0, to: chars.count, by: 5).map { String(chars[$0 ..< min($0 + 5, chars.count)]) }.joined(separator: "-")
    }

    /// 回復キーを読む。区切り・空白・小文字は問わず、O→0、I/L→1 と読み替える。確かめの2バイトが合わなければ nil（打ち間違い）
    static func key(fromRecovery text: String) -> SymmetricKey? {
        var values: [Int] = []
        for c in text.uppercased() {
            let c: Character = c == "O" ? "0" : (c == "I" || c == "L") ? "1" : c
            if let v = alphabet.firstIndex(of: c) { values.append(v) } else if c.isLetter || c.isNumber { return nil }
        }
        guard values.count == 55 else { return nil }
        var bytes: [UInt8] = []
        var buffer = 0
        var bits = 0
        for v in values {
            buffer = (buffer << 5) | v
            bits += 5
            if bits >= 8 {
                bytes.append(UInt8((buffer >> (bits - 8)) & 0xFF))
                bits -= 8
                buffer &= (1 << bits) - 1
            }
        }
        guard bytes.count >= 34 else { return nil }
        let raw = Data(bytes[0 ..< 32])
        guard Data(SHA256.hash(data: raw)).prefix(2) == Data(bytes[32 ..< 34]) else { return nil }
        return SymmetricKey(data: raw)
    }

    static func sameKey(_ a: SymmetricKey, _ b: SymmetricKey) -> Bool {
        a.withUnsafeBytes { Data($0) } == b.withUnsafeBytes { Data($0) }
    }

    // MARK: 開く（メモリの中だけ）

    /// 封じたファイルを開いて、中身をメモリで返す。平文のファイルは作らない（2.0.0b10。前は一時フォルダに写しを置いていた）
    static func openFile(_ url: URL) -> Data? { (try? Data(contentsOf: url)).flatMap { open($0) } }

    /// 2.0.0b9 までの平文の写しの置き場。残っていれば消す（起動の時と会話を読む時）
    static var tempFolder: URL { URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("koesama-chat-open", isDirectory: true) }
    static func clearTemp() { try? FileManager.default.removeItem(at: tempFolder) }
}

/// 鍵を替えた時（回復キーを入れた時）に、チャット以外の封じたものも新しい鍵で封じ直す（2.0.0b10）。
/// 履歴・ファイルの書き起こし・エージェントの記録・開発者向けの録音（data/）。1つずつ「前の鍵で開く → 新しい鍵で封じる」ので、
/// 大きな録音もまとめてメモリに載せない。前の鍵で開けないもの（すでに別の鍵のもの）は触らない。封じ直した数を返す
enum VaultRekey {
    static let changed = Notification.Name("KoeSamaVaultKeyChanged")

    /// 確かめ用に差し替えられる
    static var supportOverride: URL?
    static var support: URL { supportOverride ?? Places.support }

    @discardableResult
    static func rekeyStores(from old: SymmetricKey, to new: SymmetricKey) -> Int {
        var count = 0
        let manager = FileManager.default
        func rekeyFile(_ url: URL) {
            guard let data = try? Data(contentsOf: url), ChatVault.isSealed(data), let plain = ChatVault.open(data, with: old),
                  let sealed = ChatVault.seal(plain, with: new), (try? sealed.write(to: url, options: .atomic)) != nil else { return }
            count += 1
        }
        func rekeyLines(_ url: URL) {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
            var changedAny = false
            let out = text.split(separator: "\n").map { line -> String in
                guard line.hasPrefix(History.sealedPrefix), let data = Data(base64Encoded: String(line.dropFirst(History.sealedPrefix.count))),
                      let plain = ChatVault.open(data, with: old), let sealed = ChatVault.seal(plain, with: new) else { return String(line) }
                changedAny = true
                count += 1
                return History.sealedPrefix + sealed.base64EncodedString()
            }
            if changedAny { try? (out.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8) }
        }
        func files(_ folder: URL) -> [URL] { (manager.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? [] }
        History.withFilesLocked {
            for url in files(History.folder) where url.pathExtension == "jsonl" { rekeyLines(url) }
        }
        for url in files(support.appendingPathComponent("transcripts")) where url.pathExtension == Transcript.ext { rekeyFile(url) }
        for url in files(AgentModel.recordFolder) where url.pathExtension == "json" { rekeyFile(url) }
        let data = support.appendingPathComponent("data")
        for name in ["sessions.jsonl", "log.jsonl"] { rekeyLines(data.appendingPathComponent(name)) }
        for url in files(data.appendingPathComponent("audio")) where url.lastPathComponent.hasSuffix(".ksv") { rekeyFile(url) }
        NotificationCenter.default.post(name: History.changed, object: nil)
        NotificationCenter.default.post(name: changed, object: nil)
        return count
    }
}
