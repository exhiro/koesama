import AppKit
import Foundation

/// 入力の履歴（0.9.0）。統計はこの履歴から数える（履歴をオフにすると統計も無い）。
///
/// 置き場: `~/Library/Application Support/KoeSama/history/2026-12.jsonl`（月ごと、1行が入力1回）。
/// 開発者向けの録音の保存（data/）とは別。開発の形でも同じ場所に書く。
/// 2.0.0b10: 1行ずつ封じる（`S1:` ＋ ChatVault で封じた JSON の base64）。書き足しはそのまま行を足すだけ。
/// 平文の行（2.0.0b9 まで）も読み、起動の時に封じて書き直す（sealOldLines）。鍵が無い時は書かない（平文に戻さない）
struct HistoryEntry: Identifiable, Equatable {
    var time: Date
    let text: String  // 入力した文章（指示なら書き換えた結果）
    var raw: String  // 整える前（認識のまま。自由な指示なら話した指示）
    var seconds: Double?  // 話した長さ
    var appID: String?  // 入力先のアプリ（取り込んだ記録には無い）
    var appName: String?
    var mode: String  // polish / raw / command
    var instruction: String?  // 使った指示の名前
    var language: String?
    var llm: String?
    var version: String?
    var imported = false  // 開発者向けの記録（sessions.jsonl）から取り込んだもの
    /// 文字数（作る時に1回だけ数える。統計の画面が描くたびに全件を数え直していた、2.0.0b10）
    let chars: Int

    init(time: Date, text: String, raw: String, seconds: Double?, appID: String?, appName: String?, mode: String,
         instruction: String?, language: String?, llm: String?, version: String?, imported: Bool = false) {
        self.time = time
        self.text = text
        self.raw = raw
        self.seconds = seconds
        self.appID = appID
        self.appName = appName
        self.mode = mode
        self.instruction = instruction
        self.language = language
        self.llm = llm
        self.version = version
        self.imported = imported
        chars = History.count(text)
    }

    var id: String { History.stamp(time) + "|" + String(text.hashValue) }
    var appTitle: String { appName ?? (imported ? "（記録なし）" : "不明") }
}

enum History {
    static let enabledKey = "historyEnabled"
    static let daysKey = "historyDays"
    static let importedKey = "historyImported"

    /// 履歴を残すか（既定はオン）。オフの間は、履歴も統計も作らない
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// 何日残すか（0 は消さない）
    static var days: Int {
        get { UserDefaults.standard.object(forKey: daysKey) as? Int ?? 0 }
        set { UserDefaults.standard.set(newValue, forKey: daysKey) }
    }

    /// 置き場。試験のときは差し替える
    static var folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/KoeSama/history", isDirectory: true)

    /// 書き換えを1本にまとめる（入力のたびの書き足しと、削除が重ならないように）
    private static let queue = DispatchQueue(label: "koesama.history")

    /// 文字数: 空白と改行を数えない
    static func count(_ text: String) -> Int { text.filter { !$0.isWhitespace }.count }

    // MARK: 日時の書き方（エンジンの sessions.jsonl と同じ、この Mac の時刻で秒まで）

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    static func stamp(_ date: Date) -> String { formatter.string(from: date) }

    /// 「2026-11-02T10:00:00」をこの Mac の時刻として読む。DateFormatter より速く数字を拾う（1万件の読み込みの大半が日時の読みだった、2.0.0b10）
    static func parse(_ text: String) -> Date? {
        let u = Array(text.utf8.prefix(19))
        guard u.count == 19, u[4] == 45, u[7] == 45, u[10] == 84, u[13] == 58, u[16] == 58 else { return formatter.date(from: String(text.prefix(19))) }
        func num(_ a: Int, _ b: Int) -> Int32? {
            var v: Int32 = 0
            for i in a ..< b { let d = Int32(u[i]) - 48; guard (0 ... 9).contains(d) else { return nil }; v = v * 10 + d }
            return v
        }
        guard let y = num(0, 4), let mo = num(5, 7), let d = num(8, 10), let h = num(11, 13), let mi = num(14, 16), let se = num(17, 19) else { return nil }
        var t = tm()
        t.tm_year = y - 1900; t.tm_mon = mo - 1; t.tm_mday = d; t.tm_hour = h; t.tm_min = mi; t.tm_sec = se; t.tm_isdst = -1
        let seconds = mktime(&t)
        return seconds == -1 ? nil : Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    private static func monthFile(_ date: Date) -> URL {
        folder.appendingPathComponent(String(stamp(date).prefix(7)) + ".jsonl")
    }

    // MARK: 書く

    /// 入力1回を書き足す。オフの間は何もしない
    static func append(_ entry: HistoryEntry) {
        guard enabled, !entry.text.isEmpty else { return }
        queue.async {
            do {
                try ensureFolder()
                let url = monthFile(entry.time)
                guard let sealed = seal(try encode(entry)) else { return }
                let line = sealed + "\n"
                if let handle = try? FileHandle(forWritingTo: url) {
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: Data(line.utf8))
                } else {
                    try Data(line.utf8).write(to: url)
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                }
            } catch {
                FileHandle.standardError.write(Data("履歴を書けません: \(error.localizedDescription)\n".utf8))
            }
            DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) }
        }
    }

    static let changed = Notification.Name("KoeSamaHistoryChanged")

    private static func ensureFolder() throws {
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private static func encode(_ entry: HistoryEntry) throws -> String {
        var object: [String: Any] = [
            "time": stamp(entry.time), "text": entry.text, "raw": entry.raw, "chars": entry.chars, "mode": entry.mode,
        ]
        if let value = entry.seconds { object["seconds"] = (value * 10).rounded() / 10 }
        if let value = entry.appID { object["app_id"] = value }
        if let value = entry.appName { object["app"] = value }
        if let value = entry.instruction { object["instruction"] = value }
        if let value = entry.language { object["language"] = value }
        if let value = entry.llm { object["llm"] = value }
        if let value = entry.version { object["version"] = value }
        if entry.imported { object["imported"] = true }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    /// 行の頭の印（封じた行）
    static let sealedPrefix = "S1:"

    /// JSON の1行を封じる。鍵が無ければ nil（書かない）
    static func seal(_ json: String) -> String? {
        guard let sealed = ChatVault.seal(Data(json.utf8)) else { return nil }
        return sealedPrefix + sealed.base64EncodedString()
    }

    /// 封じた行を開く。平文の行はそのまま。開けない（鍵が違う）時は nil
    static func openLine(_ line: Substring) -> String? {
        guard line.hasPrefix(sealedPrefix) else { return String(line) }
        guard let data = Data(base64Encoded: String(line.dropFirst(sealedPrefix.count))), let plain = ChatVault.open(data) else { return nil }
        return String(decoding: plain, as: UTF8.self)
    }

    private static func decode(_ line: Substring) -> HistoryEntry? {
        guard let opened = openLine(line), let data = opened.data(using: .utf8),
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let time = (object["time"] as? String).flatMap(parse), let text = object["text"] as? String
        else { return nil }
        return HistoryEntry(
            time: time, text: text, raw: object["raw"] as? String ?? "", seconds: object["seconds"] as? Double,
            appID: object["app_id"] as? String, appName: object["app"] as? String,
            mode: object["mode"] as? String ?? "polish", instruction: object["instruction"] as? String,
            language: object["language"] as? String, llm: object["llm"] as? String,
            version: object["version"] as? String, imported: object["imported"] as? Bool ?? false)
    }

    // MARK: 読む

    private static func monthFiles() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".jsonl") }.sorted().map { folder.appendingPathComponent($0) }
    }

    /// 読んだ月のファイルの覚え: 読んだバイト数と、その分の入力。ファイルは書き足すだけなので、増えた分だけ読む（2.0.0b10）。
    /// 書き直す時（消す・封じ直す・取り込む）は捨てる。入力のたびに全部を開き直していた（1万件で約0.4秒、画面の動きを止めていた）
    private static var cache: [String: (bytes: Int, entries: [HistoryEntry])] = [:]

    /// 全部（古い順）
    static func load() -> [HistoryEntry] {
        queue.sync {
            var seen = Set<String>()
            let all = monthFiles().flatMap { url -> [HistoryEntry] in
                seen.insert(url.path)
                guard let data = try? Data(contentsOf: url) else { cache[url.path] = nil; return [] }
                var known = cache[url.path] ?? (0, [])
                if data.count < known.bytes { known = (0, []) }
                if data.count > known.bytes {
                    // 終わりが行の途中なら（書いている途中）、そこまでにする
                    let tail = data[(data.startIndex + known.bytes)...]
                    guard let last = tail.lastIndex(of: 0x0A) else { return known.entries }
                    let text = String(decoding: data[(data.startIndex + known.bytes) ... last], as: UTF8.self)
                    known.entries += text.split(separator: "\n").compactMap(decode)
                    known.bytes = last - data.startIndex + 1
                    cache[url.path] = known
                }
                return known.entries
            }
            for key in cache.keys where !seen.contains(key) { cache[key] = nil }
            return all.sorted { $0.time < $1.time }
        }
    }

    /// ファイルを書き直す仕事（鍵の替え）を、書き足しと読みの間に入れずに行う。覚えは捨てる
    static func withFilesLocked(_ body: () -> Void) {
        queue.sync {
            body()
            cache.removeAll()
        }
    }

    // MARK: 消す

    /// 決めた日数より古いものを落とす（起動のときと、日数を変えたとき）
    static func prune(now: Date = Date()) {
        let days = days
        guard days > 0 else { return }
        let limit = now.addingTimeInterval(-Double(days) * 86400)
        rewrite { $0.time >= limit }
    }

    /// 1件だけ消す
    static func delete(_ entry: HistoryEntry) {
        rewrite { $0 != entry }
    }

    /// 全部消す（フォルダごと）
    static func deleteAll() {
        queue.sync { try? FileManager.default.removeItem(at: folder); cache.removeAll() }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// 平文の行（2.0.0b9 まで）を封じて書き直す。起動の時に呼ぶ。鍵が無ければ何もしない。封じた行の数を返す
    @discardableResult
    static func sealOldLines() -> Int {
        // 平文の行がある時だけ鍵を読む（鍵を読むとキーチェーンの確認が出ることがあるため、要らない時は触らない）
        let plainFiles = queue.sync {
            monthFiles().filter { url in
                ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").contains { !$0.hasPrefix(sealedPrefix) }
            }
        }
        guard !plainFiles.isEmpty, ChatVault.key != nil else { return 0 }
        var count = 0
        queue.sync {
            defer { cache.removeAll() }
            for url in monthFiles() {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let lines = text.split(separator: "\n")
                guard lines.contains(where: { !$0.hasPrefix(sealedPrefix) }) else { continue }
                var out: [String] = []
                for line in lines {
                    if line.hasPrefix(sealedPrefix) { out.append(String(line)); continue }
                    guard let sealed = seal(String(line)) else { return }
                    out.append(sealed)
                    count += 1
                }
                try? Data((out.joined(separator: "\n") + "\n").utf8).write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
        return count
    }

    /// 残すものだけで、月のファイルを書き直す
    private static func rewrite(keep: @escaping (HistoryEntry) -> Bool) {
        queue.sync {
            defer { cache.removeAll() }
            for url in monthFiles() {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let lines = text.split(separator: "\n")
                let kept = lines.filter { line in decode(line).map(keep) ?? true }
                guard kept.count != lines.count else { continue }
                if kept.isEmpty {
                    try? FileManager.default.removeItem(at: url)
                } else {
                    try? Data((kept.joined(separator: "\n") + "\n").utf8).write(to: url, options: .atomic)
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                }
            }
        }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    // MARK: 開発者向けの記録からの取り込み

    /// sessions.jsonl（録音の保存をオンにしていた間の記録）から、履歴を作る。返り値は足した数。
    /// 同じ時刻の記録がもうあれば足さない（2回押しても重ならない）
    @discardableResult
    static func importSessions(from url: URL) -> Int {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return 0 }
        let have = Set(load().map { stamp($0.time) })
        var added: [HistoryEntry] = []
        for line in text.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                let time = (object["time"] as? String).flatMap(parse),
                let output = object["text"] as? String, !output.isEmpty, !have.contains(stamp(time))
            else { continue }
            let audio = object["full_audio"] as? [String: Any]
            let instruction = object["instruction"] as? String
            added.append(HistoryEntry(
                time: time, text: output, raw: object["raw"] as? String ?? "", seconds: audio?["seconds"] as? Double,
                appID: nil, appName: nil, mode: instruction == nil ? (object["mode"] as? String ?? "polish") : "command",
                instruction: instruction, language: object["language"] as? String ?? "ja",
                llm: object["llm"] as? String, version: object["version"] as? String, imported: true))
        }
        guard !added.isEmpty else { return 0 }
        queue.sync {
            defer { cache.removeAll() }
            try? ensureFolder()
            let byMonth = Dictionary(grouping: added) { monthFile($0.time) }
            for (url, entries) in byMonth {
                let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                let lines = old.split(separator: "\n").map(String.init) + entries.compactMap { (try? encode($0)).flatMap(seal) }
                // 時刻の順に並べ直す（行の頭が "{"app..." なので、時刻で比べる）
                let sorted = lines.sorted { (decode(Substring($0))?.time ?? .distantPast) < (decode(Substring($1))?.time ?? .distantPast) }
                try? Data((sorted.joined(separator: "\n") + "\n").utf8).write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
        UserDefaults.standard.set(true, forKey: importedKey)
        NotificationCenter.default.post(name: changed, object: nil)
        return added.count
    }
}

/// 履歴から数えた統計（保存しない。画面を開くたびに数える）。
struct HistoryStats {
    struct Day: Identifiable {
        let start: Date
        let chars: Int
        var id: Date { start }
    }

    struct Share: Identifiable {
        let name: String
        let value: Int
        var id: String { name }
    }

    let entries: [HistoryEntry]
    let calendar = Calendar.current

    func chars(since start: Date) -> Int { entries.filter { $0.time >= start }.reduce(0) { $0 + $1.chars } }
    var totalChars: Int { entries.reduce(0) { $0 + $1.chars } }
    var totalSeconds: Double { entries.reduce(0) { $0 + ($1.seconds ?? 0) } }

    /// 1分あたりの文字数（話した長さが分かっているものだけで数える）
    var charsPerMinute: Int? {
        let timed = entries.filter { ($0.seconds ?? 0) > 0 }
        let seconds = timed.reduce(0) { $0 + ($1.seconds ?? 0) }
        guard seconds >= 10 else { return nil }
        return Int((Double(timed.reduce(0) { $0 + $1.chars }) / seconds * 60).rounded())
    }

    var startOfToday: Date { calendar.startOfDay(for: Date()) }
    var startOfWeek: Date { calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? startOfToday }

    /// 期間ごとの文字数（unit: .day / .weekOfYear / .month）、古い順に count 個
    func series(_ unit: Calendar.Component, count: Int) -> [Day] {
        guard let current = calendar.dateInterval(of: unit, for: Date())?.start else { return [] }
        let starts = (0..<count).reversed().compactMap { calendar.date(byAdding: unit, value: -$0, to: current) }
        var sums = [Date: Int]()
        for entry in entries {
            guard let start = calendar.dateInterval(of: unit, for: entry.time)?.start else { continue }
            sums[start, default: 0] += entry.chars
        }
        return starts.map { Day(start: $0, chars: sums[$0] ?? 0) }
    }

    func top(_ key: (HistoryEntry) -> String?, by value: (HistoryEntry) -> Int, limit: Int = 8) -> [Share] {
        var sums = [String: Int]()
        for entry in entries { if let name = key(entry) { sums[name, default: 0] += value(entry) } }
        return sums.map { Share(name: $0.key, value: $0.value) }.sorted { $0.value != $1.value ? $0.value > $1.value : $0.name < $1.name }.prefix(limit).map { $0 }
    }

    var byApp: [Share] { top({ $0.appTitle }, by: { $0.chars }) }
    var byInstruction: [Share] { top({ $0.instruction }, by: { _ in 1 }) }
    var byLanguage: [Share] { top({ $0.language == "en" ? "英語" : "日本語" }, by: { $0.chars }) }

    var averageChars: Int { entries.isEmpty ? 0 : totalChars / entries.count }
    var averageSeconds: Double? {
        let timed = entries.compactMap(\.seconds).filter { $0 > 0 }
        return timed.isEmpty ? nil : timed.reduce(0, +) / Double(timed.count)
    }
}
