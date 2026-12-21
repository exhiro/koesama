import AppKit
import CryptoKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// チャット（2.0 で作業中）: 整えのために読み込んである手元の LLM と、そのまま会話する。
/// 会話は `~/Library/Application Support/KoeSama/chat.json` にだけ残す（Mac の外へは送らない）。
struct ChatMessage: Identifiable, Codable, Equatable {
    var id = UUID()
    var role: String  // "user" / "assistant"
    var text: String
    var time = Date()
    var seconds: Double?  // 返事にかかった時間
    var cancelled = false
    var images: [String] = []  // 付けた画像（chat-images/ の中のファイル名）
    var model: String?  // 返事を書いたモデル（2.0.0b6、表示用の名前）
    var references: [ChatRef]?  // 参照した過去の会話（2.0.0b6）
    var files: [ChatFile] = []  // 付けた書類（2.0.0b8）

    init(role: String, text: String, seconds: Double? = nil, images: [String] = [], files: [ChatFile] = []) {
        self.role = role
        self.text = text
        self.seconds = seconds
        self.images = images
        self.files = files
    }

    /// chat-images/ に置いた、このメッセージの物（画像、書類の文字と元のファイル）
    var storedNames: [String] { images + files.flatMap { [$0.textFile, $0.original] } }

    enum CodingKeys: String, CodingKey { case id, role, text, time, seconds, cancelled, images, model, references, files }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        role = try c.decode(String.self, forKey: .role)
        text = try c.decode(String.self, forKey: .text)
        time = try c.decode(Date.self, forKey: .time)
        seconds = try c.decodeIfPresent(Double.self, forKey: .seconds)
        cancelled = try c.decodeIfPresent(Bool.self, forKey: .cancelled) ?? false
        images = try c.decodeIfPresent([String].self, forKey: .images) ?? []
        model = try c.decodeIfPresent(String.self, forKey: .model)
        references = try c.decodeIfPresent([ChatRef].self, forKey: .references)
        files = try c.decodeIfPresent([ChatFile].self, forKey: .files) ?? []
    }
}

/// 付けた書類（2.0.0b8）。取り出した文字は "<id>.txt"、元のファイルは "<id>.<ext>"。どちらも封じて chat-images/ に置く
struct ChatFile: Codable, Equatable, Hashable, Identifiable {
    var id: String
    var name: String  // 元のファイル名（表示用）
    var ext: String
    var chars: Int
    var textFile: String { id + ".txt" }
    var original: String { id + "." + ext }
}

/// 参照した過去の会話（返事の下に出し、押すと開く）
struct ChatRef: Codable, Equatable, Hashable {
    var id: UUID
    var title: String
}

/// 会話1つ（2.0.0b2 から一覧）。`~/Library/Application Support/KoeSama/chats/<id>.json` に1つずつ
struct ChatConversation: Identifiable, Codable, Equatable {
    var id = UUID()
    var created = Date()
    var updated = Date()
    var messages: [ChatMessage] = []
    /// 自動の要約（2.0.0b2）: 先頭から summarized 件を要約したもの。以後はこの要約と、それより後のメッセージだけをモデルに渡す
    var summary: String?
    var summarized = 0
    /// 過去の会話の参照を許す（2.0.0b6）
    var recall = false

    enum CodingKeys: String, CodingKey { case id, created, updated, messages, summary, summarized, recall }

    init(id: UUID = UUID(), created: Date = Date(), updated: Date = Date(), messages: [ChatMessage] = []) {
        self.id = id
        self.created = created
        self.updated = updated
        self.messages = messages
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        created = try c.decode(Date.self, forKey: .created)
        updated = try c.decode(Date.self, forKey: .updated)
        messages = try c.decode([ChatMessage].self, forKey: .messages)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        summarized = try c.decodeIfPresent(Int.self, forKey: .summarized) ?? 0
        recall = try c.decodeIfPresent(Bool.self, forKey: .recall) ?? false
    }

    /// 一覧に出す名前: 最初に書いたこと
    var title: String {
        guard let first = messages.first(where: { $0.role == "user" }) else { return "新しい会話" }
        let line = first.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? first.text
        return line.isEmpty ? "画像" : String(line.prefix(40))
    }
}

final class ChatModel: ObservableObject {
    static let shared = ChatModel()

    /// 会話の一覧（新しく書いた順）。メッセージがまだ無い会話は入れない
    @Published private(set) var conversations: [ChatConversation] = []
    /// 開いている会話
    @Published private(set) var currentID = UUID()
    @Published var messages: [ChatMessage] = []
    /// 開いている会話の要約（自動の要約）と、要約した件数
    @Published private(set) var summary: String?
    @Published private(set) var summarized = 0
    /// 開いている会話で、過去の会話の参照を許すか（チェック。会話ごとに覚える）
    @Published var recall = false {
        didSet { if recall != oldValue, !messages.isEmpty, !quiet { save() } }
    }
    /// 会話を開く・読み込む間は、recall の変化で保存しない（保存すると updated が進み、iCloud の他の Mac で「新しい方」と取り違える）
    private var quiet = false
    /// 長い会話を要約している途中
    @Published private(set) var compactingNow = false
    /// 画像を1枚ずつ読んでいる途中（何枚目／全部で何枚）
    @Published private(set) var readingNow: (index: Int, total: Int)?
    /// 1回に付けられる画像（2.0.0b3 から10枚。2枚以上はエンジンが1枚ずつ読むので、メモリは1枚の時と同じ）
    static let maxImages = 10
    /// 送った時の要約の件数（要約ができた時に、どこまでを要約したか数え直すため）
    private var sentBase = 0
    private var sentWithSummary = false
    @Published var draft = ""
    /// 返事を作っている途中のメッセージの id（エンジンに渡す id と同じ）
    @Published private(set) var streamingID: UUID?
    @Published var error: String?
    /// 次に送るメッセージに付ける画像（chat-images/ に写したファイル名）
    @Published var attachments: [String] = []
    /// 次に送るメッセージに付ける書類（2.0.0b8）
    @Published var fileAttachments: [ChatFile] = []
    static let maxFiles = 5
    /// エンジンへ送る（AppDelegate が設定する）。nil の間は送れない
    var sendToEngine: ((_ id: String, _ messages: [[String: Any]]) -> Void)?
    var cancelInEngine: ((_ id: String) -> Void)?

    /// 2.0.0b1 の1つだけの会話（あれば一覧に移す）
    static var file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/KoeSama/chat.json")
    /// 会話を iCloud Drive に置く（2.0.0b8）。
    /// 置くのは封じたファイルだけで、鍵は送らない（ほかの Mac では回復キーを入れる）。KOESAMA_ICLOUD_ROOT は確かめ用
    static var iCloudOn = UserDefaults.standard.bool(forKey: "chatICloud")
    static var iCloudRoot = ProcessInfo.processInfo.environment["KOESAMA_ICLOUD_ROOT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/KoeSama", isDirectory: true)
    static var iCloudAvailable: Bool { FileManager.default.fileExists(atPath: iCloudRoot.deletingLastPathComponent().path) }
    static var base: URL { iCloudOn ? iCloudRoot : file.deletingLastPathComponent() }
    static var folder: URL { base.appendingPathComponent("chats", isDirectory: true) }
    /// 付けた画像・書類の写し（その会話を消すと一緒に消す）
    static var imageFolder: URL { base.appendingPathComponent("chat-images", isDirectory: true) }
    static func imageURL(_ name: String) -> URL { imageFolder.appendingPathComponent(name) }

    init() {
        iCloud = Self.iCloudOn
        load()
        // iCloud に置いている時は、アプリに戻るたびに読み直す（ほかの Mac で書いた会話）
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshFromDisk()
        }
    }

    @Published private(set) var iCloud = false
    /// iCloud からまだ降りてきていない会話の数
    @Published private(set) var pendingDownloads = 0

    /// iCloud Drive に置く・この Mac に戻す。結果の文
    func setICloud(_ on: Bool) -> String {
        guard on != Self.iCloudOn else { return "" }
        guard !on || Self.iCloudAvailable else { return "iCloud Drive が見つかりません。システム設定で iCloud Drive をオンにしてください" }
        finishStreamingHere()
        let local = Self.file.deletingLastPathComponent()
        let (from, to) = on ? (local, Self.iCloudRoot) : (Self.iCloudRoot, local)
        var waiting = 0
        for sub in ["chats", "chat-images"] {
            waiting += Self.merge(from: from.appendingPathComponent(sub), to: to.appendingPathComponent(sub), removeSource: on)
        }
        Self.iCloudOn = on
        iCloud = on
        if ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY"] != "test" { UserDefaults.standard.set(on, forKey: "chatICloud") }
        load()
        if on {
            return "会話を iCloud Drive の「KoeSama」フォルダに移しました（暗号化したまま。鍵は送っていません）。ほかの Mac でもオンにして、この Mac の回復キーを入れると開けます"
        }
        return "会話をこの Mac に戻しました。iCloud Drive の写しは、ほかの Mac のために残しています（要らなければ Finder で消せます）"
            + (waiting > 0 ? "。\(waiting)件はまだ iCloud から降りてきていないので写せませんでした。しばらくしてからオンとオフをやり直してください" : "")
    }

    /// フォルダの中身を写す。同じ名前があれば新しい方を残す。iCloud の置き換え（まだ降りてきていない）物は降ろし始めて数える
    static func merge(from: URL, to: URL, removeSource: Bool) -> Int {
        let manager = FileManager.default
        try? manager.createDirectory(at: to, withIntermediateDirectories: true)
        var waiting = 0
        for url in (try? manager.contentsOfDirectory(at: from, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let name = url.lastPathComponent
            if name.hasPrefix("."), url.pathExtension == "icloud" {
                try? manager.startDownloadingUbiquitousItem(at: from.appendingPathComponent(String(name.dropFirst().dropLast(7))))
                waiting += 1
                continue
            }
            let target = to.appendingPathComponent(name)
            let newer = { (u: URL) in (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
            if manager.fileExists(atPath: target.path) {
                if newer(url) > newer(target) {
                    try? manager.removeItem(at: target)
                    try? manager.copyItem(at: url, to: target)
                }
            } else {
                try? manager.copyItem(at: url, to: target)
            }
            if removeSource, manager.fileExists(atPath: target.path) { try? manager.removeItem(at: url) }
        }
        return waiting
    }

    /// 読み直す（iCloud の時、アプリに戻った時）。開いている会話はそのまま開いておく
    func refreshFromDisk() {
        guard Self.iCloudOn, !busy else { return }
        load(keepOpen: true)
    }

    /// 会話をモデルに渡す量の上限（語）。Mac のメモリに合わせる。超えたらエンジンが古い部分を自動で要約する。
    /// 整えのモデル（約7GB）と音声認識の分を残し、会話の記憶（KV キャッシュ）と読み込みの時間が重くなりすぎない量
    static var contextTokens: Int {
        let gb = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        switch gb {
        case ..<17: return 6_000
        case ..<25: return 12_000
        case ..<37: return 24_000
        default: return 32_000
        }
    }

    var busy: Bool { streamingID != nil }

    func send() {
        var text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty || !fileAttachments.isEmpty, !busy else { return }
        if text.isEmpty { text = fileAttachments.isEmpty ? "この画像について教えてください。" : "このファイルの内容をまとめてください。" }
        guard let sendToEngine else {
            error = "エンジンが動いていません"
            return
        }
        error = nil
        draft = ""
        messages.append(ChatMessage(role: "user", text: text, images: attachments, files: fileAttachments))
        attachments = []
        fileAttachments = []
        let reply = ChatMessage(role: "assistant", text: "")
        messages.append(reply)
        streamingID = reply.id
        // 要約があれば、要約と、それより後のメッセージを渡す（長すぎればエンジンが自動で要約する）
        // 画像は最後のメッセージの分だけ渡す（エンジンも前の番の画像は使わない）
        let base = min(summarized, messages.count - 1)
        let recent = Array(messages.dropLast()[base...])
        var history: [[String: Any]] = recent.enumerated().map { i, m in
            // 書類の文字は、要約より後の番なら毎回渡す（続けて質問できるように。長すぎればエンジンが要約する）
            let content = Self.documentText(m.files) + (m.images.isEmpty || i == recent.count - 1 ? m.text : "（画像を付けた）" + m.text)
            var item: [String: Any] = ["role": m.role, "content": content]
            if i == recent.count - 1, !m.images.isEmpty {
                // 画像は暗号化して置いてある。エンジンには、開いた中身を base64 で渡す（平文の一時ファイルを作らない。2.0.0b10）
                item["image_data"] = m.images.compactMap { name in
                    ChatVault.openFile(Self.imageURL(name))?.base64EncodedString()
                }
            }
            return item
        }
        // 要約と、参照を許した過去の会話は、1つの system にまとめて先頭に（Gemma の型は system を先頭に1つ）
        var notes: [String] = []
        if let summary { notes.append("これまでの会話の要約:\n" + summary) }
        if recall {
            let hits = ChatRecall.find(question: text, in: conversations, excluding: currentID)
            if !hits.isEmpty {
                notes.append(ChatRecall.systemNote(hits))
                messages[messages.count - 1].references = hits.map { ChatRef(id: $0.conversation.id, title: $0.conversation.title) }
            }
        }
        if !notes.isEmpty { history.insert(["role": "system", "content": notes.joined(separator: "\n\n")], at: 0) }
        sentBase = base
        sentWithSummary = summary != nil
        sendToEngine(reply.id.uuidString, history)
        save()
    }

    /// 書類の文字をモデルに渡す形に。会話の長さの上限に合わせて、1件あたりの字数を削る
    static func documentText(_ files: [ChatFile]) -> String {
        guard !files.isEmpty else { return "" }
        let budget = max(1500, contextTokens / 2 / files.count)
        return files.map { file in
            let text = (try? Data(contentsOf: imageURL(file.textFile))).flatMap(ChatVault.open).map { String(decoding: $0, as: UTF8.self) } ?? "（読めませんでした）"
            let cut = text.count > budget ? String(text.prefix(budget)) + "\n（長いので、ここまで。全体は \(text.count)字）" : text
            return "【付けたファイル「\(file.name)」の中身】\n\(cut)\n【ここまで】"
        }.joined(separator: "\n\n") + "\n\n"
    }

    func stop() {
        guard let id = streamingID else { return }
        cancelInEngine?(id.uuidString)
    }

    // MARK: 一覧

    /// 新しい会話を開く（今の会話は一覧に残る）
    func newConversation() {
        finishStreamingHere()
        currentID = UUID()
        messages = []
        summary = nil
        summarized = 0
        recall = false
        error = nil
    }

    func open(_ id: UUID) {
        guard id != currentID, let conversation = conversations.first(where: { $0.id == id }) else { return }
        finishStreamingHere()
        currentID = id
        messages = conversation.messages
        summary = conversation.summary
        summarized = conversation.summarized
        quiet = true
        recall = conversation.recall
        quiet = false
        error = nil
    }

    /// 会話を消す（付けた画像も消す）
    func delete(_ id: UUID) {
        if id == currentID { finishStreamingHere() }
        if let conversation = conversations.first(where: { $0.id == id }) {
            for name in conversation.messages.flatMap(\.storedNames) { try? FileManager.default.removeItem(at: Self.imageURL(name)) }
        }
        conversations.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(id.uuidString + ".json"))
        if id == currentID {
            currentID = UUID()
            messages = []
            summary = nil
            summarized = 0
        }
    }

    /// 会話をすべて消す（付けた画像も）
    func deleteAll() {
        finishStreamingHere()
        conversations = []
        attachments = []
        fileAttachments = []
        try? FileManager.default.removeItem(at: Self.folder)
        try? FileManager.default.removeItem(at: Self.imageFolder)
        currentID = UUID()
        messages = []
        summary = nil
        summarized = 0
        error = nil
    }

    /// 会話を替える時: 作りかけの返事はそこで止めて、途中までを残す
    private func finishStreamingHere() {
        guard let id = streamingID else { return }
        cancelInEngine?(id.uuidString)
        done(id: id.uuidString, text: "", seconds: nil, cancelled: true)
    }

    // MARK: エンジンからの知らせ（メインスレッド）

    func delta(id: String, text: String) {
        if streamingID?.uuidString == id { readingNow = nil }
        guard let index = index(id) else { return }
        messages[index].text += text
    }

    func compacting(id: String) {
        if streamingID?.uuidString == id { compactingNow = true }
    }

    func reading(id: String, index: Int, total: Int) {
        guard streamingID?.uuidString == id else { return }
        compactingNow = false
        readingNow = (index, total)
    }

    /// 古い部分の要約ができた。count は送った会話の先頭からの件数（要約を入れて送った時は、その1件を含む）
    func compacted(id: String, summary text: String, count: Int) {
        compactingNow = false
        guard streamingID?.uuidString == id, !text.isEmpty else { return }
        summary = text
        summarized = min(sentBase + count - (sentWithSummary ? 1 : 0), messages.count)
        save()
    }

    func done(id: String, text: String, seconds: Double?, cancelled: Bool, model: String = "") {
        if streamingID?.uuidString == id {
            compactingNow = false
            readingNow = nil
        }
        guard let index = index(id) else { return }
        if !text.isEmpty { messages[index].text = text }
        messages[index].seconds = seconds
        messages[index].cancelled = cancelled
        if !model.isEmpty { messages[index].model = LLMName.pretty(model) }
        if streamingID?.uuidString == id { ChatVault.clearTemp() }
        if messages[index].text.isEmpty { messages.remove(at: index) }
        if streamingID?.uuidString == id { streamingID = nil }
        save()
    }

    func failed(id: String, message: String) {
        ChatVault.clearTemp()
        readingNow = nil
        compactingNow = false
        if let index = index(id), messages[index].text.isEmpty { messages.remove(at: index) }
        if streamingID?.uuidString == id || id.isEmpty { streamingID = nil }
        error = message
        save()
    }

    /// エンジンが止まった・起動し直した時: 作りかけの返事はそこで終わり
    func engineRestarted() {
        guard let id = streamingID else { return }
        done(id: id.uuidString, text: "", seconds: nil, cancelled: true)
    }

    // MARK: 画像

    /// 画像を付ける（ファイル・貼り付け・ドロップ）。PNG にして chat-images/ に写す（元のファイルが消えても会話に残る）
    func attach(_ image: NSImage) {
        guard attachments.count < Self.maxImages,
            let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
            let png = bitmap.representation(using: .png, properties: [:])
        else { return }
        let name = UUID().uuidString + ".png"
        try? FileManager.default.createDirectory(at: Self.imageFolder, withIntermediateDirectories: true)
        guard let sealed = ChatVault.seal(png) else {
            error = Self.noKeyMessage
            return
        }
        guard (try? sealed.write(to: Self.imageURL(name), options: .atomic)) != nil else { return }
        attachments.append(name)
    }

    /// ファイルを付ける: 画像は画像として、書類（PDF・Word・Excel・PowerPoint・テキスト）は文字を取り出して（2.0.0b8）
    func attach(file url: URL) {
        let ext = url.pathExtension.lowercased()
        if AgentModel.imageTypes.contains(ext) || (UTType(filenameExtension: ext)?.conforms(to: .image) ?? false) {
            if let image = NSImage(contentsOf: url) { attach(image) }
            return
        }
        guard fileAttachments.count < Self.maxFiles else {
            error = "書類は1回に\(Self.maxFiles)件まで付けられます"
            return
        }
        switch DocText.read(url) {
        case .success(let text):
            let file = ChatFile(id: UUID().uuidString, name: url.lastPathComponent, ext: ext, chars: text.count)
            guard let sealedText = ChatVault.seal(Data(text.utf8)), let original = try? Data(contentsOf: url), let sealedOriginal = ChatVault.seal(original) else {
                error = Self.noKeyMessage
                return
            }
            try? FileManager.default.createDirectory(at: Self.imageFolder, withIntermediateDirectories: true)
            guard (try? sealedText.write(to: Self.imageURL(file.textFile), options: .atomic)) != nil,
                (try? sealedOriginal.write(to: Self.imageURL(file.original), options: .atomic)) != nil
            else { return }
            fileAttachments.append(file)
            error = nil
        case .failure(.empty):
            if ext == "pdf" { attachPDFPages(url) } else { error = "「\(url.lastPathComponent)」に文字が見つかりませんでした" }
        case .failure(.tooLarge): error = "100MB より大きいファイルは付けられません"
        case .failure(.unsupported(let message)): error = message
        }
    }

    /// 文字の無い PDF（スキャン）は、ページを画像にして付ける（空いている枚数まで）
    private func attachPDFPages(_ url: URL) {
        guard let document = PDFDocument(url: url), document.pageCount > 0 else {
            error = "PDF を開けませんでした"
            return
        }
        let room = Self.maxImages - attachments.count
        let count = min(document.pageCount, room)
        for i in 0 ..< count {
            guard let page = document.page(at: i) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            let scale = 1600 / max(bounds.width, bounds.height, 1)
            attach(page.thumbnail(of: NSSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox))
        }
        error = count < document.pageCount
            ? "文字の無い PDF なので、ページを画像にして付けました（\(document.pageCount)ページのうち最初の\(count)ページ）"
            : nil
    }

    func removeFileAttachment(_ file: ChatFile) {
        fileAttachments.removeAll { $0 == file }
        try? FileManager.default.removeItem(at: Self.imageURL(file.textFile))
        try? FileManager.default.removeItem(at: Self.imageURL(file.original))
    }

    func removeAttachment(_ name: String) {
        attachments.removeAll { $0 == name }
        try? FileManager.default.removeItem(at: Self.imageURL(name))
    }

    /// クリップボードの画像を付ける。付けたら true（⌘V とメニューから）。
    /// 画像のファイル（Finder でコピー）を先に見る。画像のデータ（スクリーンショット、ブラウザの「画像をコピー」）は、文字が一緒に無い時だけ（文章の貼り付けを邪魔しない）
    @discardableResult
    func attachFromPasteboard(_ board: NSPasteboard = .general) -> Bool {
        let before = attachments.count
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
        ]
        let readable = AgentModel.imageTypes.union(DocText.allTypes)
        if let urls = (board.readObjects(forClasses: [NSURL.self], options: options) as? [URL])?.filter({ readable.contains($0.pathExtension.lowercased()) }), !urls.isEmpty {
            urls.forEach { attach(file: $0) }
            return attachments.count > before || !fileAttachments.isEmpty
        } else if board.string(forType: .string) == nil, let image = NSImage(pasteboard: board) {
            attach(image)
        }
        return attachments.count > before
    }

    private func index(_ id: String) -> Int? { messages.firstIndex { $0.id.uuidString == id } }

    // MARK: 保存

    private func load(keepOpen: Bool = false) {
        let manager = FileManager.default
        // 2.0.0b1 の chat.json は、会話1つとして一覧に移す
        if let data = try? Data(contentsOf: Self.file), let old = try? JSONDecoder().decode([ChatMessage].self, from: data) {
            let kept = old.filter { !$0.text.isEmpty }
            if !kept.isEmpty {
                let moved = ChatConversation(created: kept.first!.time, updated: kept.last!.time, messages: kept)
                write(moved)
            }
            try? manager.removeItem(at: Self.file)
        }
        ChatVault.clearTemp()
        let files = (try? manager.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        // iCloud の置き換え（まだこの Mac に降りてきていない）物は、降ろし始めて数える。画像・書類も
        var pending = 0
        for folder in [Self.folder, Self.imageFolder] {
            for url in (folder == Self.folder ? files : (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            where url.lastPathComponent.hasPrefix(".") && url.pathExtension == "icloud" {
                try? manager.startDownloadingUbiquitousItem(at: folder.appendingPathComponent(String(url.lastPathComponent.dropFirst().dropLast(7))))
                if folder == Self.folder { pending += 1 }
            }
        }
        pendingDownloads = pending
        var plain: [ChatConversation] = []
        var unread = 0
        var found: [(url: URL, conversation: ChatConversation)] = []
        for url in files where url.pathExtension == "json" && !url.lastPathComponent.hasPrefix(".") {
            guard let raw = try? Data(contentsOf: url) else { continue }
            guard let data = ChatVault.open(raw), let conversation = try? JSONDecoder().decode(ChatConversation.self, from: data) else {
                unread += 1  // 鍵が違う（キーチェーンを作り直した、ほかの Mac の鍵）。消さずに残す
                continue
            }
            if !ChatVault.isSealed(raw) { plain.append(conversation) }
            found.append((url, conversation))
        }
        unreadable = unread
        // 同じ会話が2つ（iCloud が2台の書き込みをぶつけた時の「… 2.json」）: 新しい方を残し、正しい名前で書き、ほかは消す
        var newest: [UUID: ChatConversation] = [:]
        for item in found where (newest[item.conversation.id]?.updated ?? .distantPast) < item.conversation.updated { newest[item.conversation.id] = item.conversation }
        for item in found where item.url.lastPathComponent != item.conversation.id.uuidString + ".json" {
            let keep = newest[item.conversation.id]!
            let canonical = Self.folder.appendingPathComponent(keep.id.uuidString + ".json")
            let canonicalIsOlder = found.first { $0.url == canonical }.map { $0.conversation.updated < keep.updated } ?? true
            if keep.updated == item.conversation.updated, canonicalIsOlder { Self.writeNow(keep) }
            try? manager.removeItem(at: item.url)
        }
        conversations = newest.values.sorted { $0.updated > $1.updated }
        // 2.0.0b5 までの平文は、封じて書き直す（画像も）
        plain.forEach(write)
        Self.sealPlainImages()
        // 開くのは、最後に書いた会話（読み直しの時は、開いている会話のまま）
        if keepOpen, let open = conversations.first(where: { $0.id == currentID }) {
            if open.messages != messages {
                messages = open.messages
                summary = open.summary
                summarized = open.summarized
            }
            return
        }
        if keepOpen, !messages.isEmpty { return }  // まだ保存していない新しい会話
        if let last = conversations.first {
            currentID = last.id
            messages = last.messages
            summary = last.summary
            summarized = last.summarized
            quiet = true
            recall = last.recall
            quiet = false
        }
    }

    private func save() {
        let kept = messages.filter { !$0.text.isEmpty }
        guard !kept.isEmpty else { return }
        var conversation = conversations.first { $0.id == currentID } ?? ChatConversation(id: currentID, created: kept.first!.time)
        conversation.messages = kept
        conversation.summary = summary
        conversation.summarized = min(summarized, kept.count)
        conversation.recall = recall
        conversation.updated = Date()
        conversations.removeAll { $0.id == currentID }
        conversations.insert(conversation, at: 0)
        write(conversation)
    }

    private func write(_ conversation: ChatConversation) {
        DispatchQueue.global(qos: .utility).async {
            let good = Self.writeNow(conversation)
            DispatchQueue.main.async { if self.saveFailed == good { self.saveFailed = !good } }
        }
    }

    /// 封じて書く。鍵が無い時は書かない（平文では保存しない。2.0.0b7）。書けたか
    @discardableResult
    static func writeNow(_ conversation: ChatConversation) -> Bool {
        guard let data = try? JSONEncoder().encode(conversation), let sealed = ChatVault.seal(data) else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try? sealed.write(to: folder.appendingPathComponent(conversation.id.uuidString + ".json"), options: .atomic)) != nil
    }

    /// 鍵が無くて保存できなかった（画面で知らせる。会話は開いている間は残る）
    @Published private(set) var saveFailed = false
    static let noKeyMessage = "キーチェーンに暗号の鍵を置けないため、保存できませんでした。平文では保存しません"

    /// 鍵が合わずに読めなかった会話の数（画面で知らせる）
    @Published private(set) var unreadable = 0

    /// 平文の画像（2.0.0b5 まで）を封じる
    static func sealPlainImages() {
        let folder = imageFolder
        DispatchQueue.global(qos: .utility).async {
            for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                guard let data = try? Data(contentsOf: url), !ChatVault.isSealed(data) else { continue }
                if let sealed = ChatVault.seal(data) { try? sealed.write(to: url, options: .atomic) }
            }
        }
    }

    // MARK: 書き出しと読み込み、回復キー（2.0.0b7）

    /// 書き出したファイルの頭。中身は会話と画像の JSON を、今の鍵で封じたもの（開くには、この Mac の回復キーが要る）
    static let archiveMagic = Data("KSX1".utf8)

    struct Archive: Codable {
        var version = 1
        var exported = Date()
        var conversations: [ChatConversation]
        var images: [String: Data]
    }

    enum ImportOutcome: Equatable {
        case needKey  // 今の鍵では開けない（ほかの Mac で書き出した）。回復キーを聞く
        case failed(String)
        case done(added: Int, updated: Int, same: Int)
    }

    /// すべての会話と画像を1つのファイルへ。書いた会話の数
    func exportArchive(to url: URL) throws -> Int {
        var images: [String: Data] = [:]
        for name in Set(conversations.flatMap { $0.messages.flatMap(\.storedNames) }) {
            if let raw = try? Data(contentsOf: Self.imageURL(name)), let plain = ChatVault.open(raw) { images[name] = plain }
        }
        let json = try JSONEncoder().encode(Archive(conversations: conversations, images: images))
        guard let sealed = ChatVault.seal(json) else { throw NSError(domain: "KoeSama", code: 1, userInfo: [NSLocalizedDescriptionKey: Self.noKeyMessage]) }
        try (Self.archiveMagic + sealed).write(to: url, options: .atomic)
        return conversations.count
    }

    /// 書き出したファイルを読む。同じ会話（同じ id）は新しい方を残す。key は回復キーから読んだ鍵（ほかの Mac の書き出し）
    func importArchive(from url: URL, key: SymmetricKey? = nil) -> ImportOutcome {
        guard let raw = try? Data(contentsOf: url), raw.prefix(4) == Self.archiveMagic else { return .failed("KoeSama で書き出した会話のファイルではありません") }
        let body = raw.dropFirst(4)
        let opened = key.flatMap { ChatVault.open(Data(body), with: $0) } ?? (key == nil ? ChatVault.open(Data(body)) : nil)
        guard let json = opened else { return key == nil ? .needKey : .failed("回復キーが合いません。書き出した Mac の回復キーを入れてください") }
        guard let archive = try? JSONDecoder().decode(Archive.self, from: json) else { return .failed("ファイルが壊れています") }
        try? FileManager.default.createDirectory(at: Self.imageFolder, withIntermediateDirectories: true)
        for (name, plain) in archive.images where !FileManager.default.fileExists(atPath: Self.imageURL(name).path) {
            guard let sealed = ChatVault.seal(plain) else { return .failed(Self.noKeyMessage) }
            try? sealed.write(to: Self.imageURL(name), options: .atomic)
        }
        var added = 0, updated = 0, same = 0
        for item in archive.conversations {
            if let existing = conversations.first(where: { $0.id == item.id }) {
                guard item.updated > existing.updated else {
                    same += 1
                    continue
                }
                updated += 1
            } else {
                added += 1
            }
            guard Self.writeNow(item) else { return .failed(Self.noKeyMessage) }
            conversations.removeAll { $0.id == item.id }
            conversations.append(item)
        }
        conversations.sort { $0.updated > $1.updated }
        if let open = conversations.first(where: { $0.id == currentID }) { messages = open.messages }
        return .done(added: added, updated: updated, same: same)
    }

    /// 回復キーの鍵に切り替える（ほかの Mac から写す時）。今読める会話と画像は新しい鍵で封じ直し、読めなかった会話が開けるようになれば数える。
    /// 戻り値: 新しく開けた会話の数。nil は鍵を入れ替えられなかった
    func adoptKey(_ key: SymmetricKey) -> Int? {
        if let current = ChatVault.key, ChatVault.sameKey(current, key) { return 0 }
        var images: [URL: Data] = [:]
        for url in (try? FileManager.default.contentsOfDirectory(at: Self.imageFolder, includingPropertiesForKeys: nil)) ?? [] {
            if let raw = try? Data(contentsOf: url), let plain = ChatVault.open(raw) { images[url] = plain }
        }
        let readable = conversations
        let previous = ChatVault.key
        guard ChatVault.replaceKey(key) else { return nil }
        // 履歴・書き起こし・記録・録音も新しい鍵で封じ直す（2.0.0b10。チャットだけだと、ほかが読めなくなる）
        if let previous { VaultRekey.rekeyStores(from: previous, to: key) }
        for (url, plain) in images { if let sealed = ChatVault.seal(plain) { try? sealed.write(to: url, options: .atomic) } }
        readable.forEach { Self.writeNow($0) }
        load()
        return max(0, conversations.count - readable.count)
    }

    /// 見た目の確かめ用（--maincheck）
    func preview(conversations items: [ChatConversation]) {
        conversations = items
        if let first = items.first {
            currentID = first.id
            messages = first.messages
            summary = first.summary
            summarized = first.summarized
            recall = first.recall
        }
    }
}

// MARK: - 画面

/// ⌘V で画像を受ける見張り。文字の欄は文字しか貼れないので、画像がある時だけ先に取る
final class ChatPasteWatcher: ObservableObject {
    private var monitor: Any?

    func start(_ chat: ChatModel) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak chat] event in
            guard let chat,
                event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                event.charactersIgnoringModifiers?.lowercased() == "v",
                event.window?.isKeyWindow == true
            else { return event }
            return chat.attachFromPasteboard() ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    deinit { stop() }
}

struct ChatPage: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var model: MainModel
    @StateObject private var paste = ChatPasteWatcher()
    @StateObject private var confirm = ChatDeleteConfirm()
    @ObservedObject private var llm = LLMName.shared

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ChatList(chat: chat, confirm: confirm)
                .frame(width: 230)
                .padding(.leading, 24).padding(.bottom, 20)
            Divider().padding(.leading, 12)
            conversation
        }
        .onAppear { paste.start(chat) }
        .onDisappear { paste.stop() }
        .alert("この会話を消しますか？", isPresented: Binding(
            get: { confirm.target != nil }, set: { if !$0 { confirm.target = nil } })
        ) {
            Button("消す", role: .destructive) {
                if let id = confirm.target { chat.delete(id) }
                confirm.target = nil
            }
            Button("やめる", role: .cancel) { confirm.target = nil }
        } message: {
            Text("付けた画像も一緒に消えます。元に戻せません。" + (chat.iCloud ? "iCloud に置いているので、ほかの Mac からも消えます。" : ""))
        }
        .alert("会話をすべて消しますか？", isPresented: $confirm.all) {
            Button("すべて消す", role: .destructive) { chat.deleteAll() }
            Button("やめる", role: .cancel) {}
        } message: {
            Text("\(chat.conversations.count)件の会話と、付けた画像がすべて消えます。元に戻せません。" + (chat.iCloud ? "iCloud に置いているので、ほかの Mac からも消えます。" : ""))
        }
        .sheet(item: $confirm.sheet) { sheet in ChatVaultSheetView(sheet: sheet, chat: chat, confirm: confirm) }
        .alert("会話を iCloud Drive に置きますか？", isPresented: $confirm.askICloud) {
            Button("iCloud に置く") { confirm.notice = chat.setICloud(true) }
            Button("やめる", role: .cancel) {}
        } message: {
            Text("会話と付けた画像・書類を、この Mac の鍵で暗号化したまま iCloud Drive の「KoeSama」フォルダに移します。鍵は送らないので、Apple にも中身は読めません。\n\nほかの Mac では、同じくオンにして、この Mac の回復キー（「…」→「回復キーを表示」）を入れると開けます。回復キーを無くすと、どの Mac でも開けなくなります。")
        }
        .alert(confirm.notice ?? "", isPresented: Binding(get: { confirm.notice != nil }, set: { if !$0 { confirm.notice = nil } })) {
            Button("OK") { confirm.notice = nil }
        }
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            if chat.messages.isEmpty {
                empty
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(chat.messages.enumerated()), id: \.element.id) { index, message in
                                if index == chat.summarized, let summary = chat.summary { SummaryDivider(summary: summary) }
                                ChatBubble(message: message, streaming: chat.streamingID == message.id,
                                           compacting: chat.compactingNow && chat.streamingID == message.id,
                                           reading: chat.streamingID == message.id ? chat.readingNow : nil).id(message.id)
                            }
                        }
                        .padding(.horizontal, 24).padding(.vertical, 12)
                    }
                    .onChange(of: chat.messages.last?.text) { _ in
                        if let last = chat.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
            if let error = chat.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(.orange)
                    .padding(.horizontal, 24).padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            composer
        }
        // 画像をドロップして付ける（Finder・スクリーンショットのサムネイルなど）
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            for provider in providers { load(provider) }
            return true
        }
    }

    private func load(_ provider: NSItemProvider) {
        if provider.canLoadObject(ofClass: URL.self) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { chat.attach(file: url) } }
            }
        } else if provider.canLoadObject(ofClass: NSImage.self) {
            _ = provider.loadObject(ofClass: NSImage.self) { image, _ in
                if let image = image as? NSImage { DispatchQueue.main.async { chat.attach(image) } }
            }
        }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image] + DocText.allTypes.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.message = "画像（\(ChatModel.maxImages)枚まで）や書類（\(ChatModel.maxFiles)件まで。PDF・Word・Excel・PowerPoint・テキスト）を選んでください"
        if panel.runModal() == .OK { panel.urls.forEach { chat.attach(file: $0) } }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("この Mac の中だけで動く AI と話す", systemImage: "lock.shield").font(.headline)
            Text("整えに使っているモデルと、そのまま会話できます。書いたことも返事も、画像も、Mac の外へは送りません。下の欄には、いつものキーで声でも入力できます。レシートや表、画面の画像を貼り付け（⌘V）やドロップで付けると、読んで答えます。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let tier = model.settings.library.map({ $0.hasAnyLLM }), !tier {
                Text("整えのモデルがまだありません。「音声とモデル」で取得してください。")
                    .foregroundStyle(.orange)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        .padding(.horizontal, 24)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !chat.attachments.isEmpty || !chat.fileAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(chat.fileAttachments) { file in
                        ChatFileChip(file: file)
                            .overlay(alignment: .topTrailing) {
                                Button { chat.removeFileAttachment(file) } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black.opacity(0.6))
                                }
                                .buttonStyle(.plain).offset(x: 6, y: -6).help("外す")
                            }
                    }
                    ForEach(chat.attachments, id: \.self) { name in
                        ChatThumbnail(name: name, size: 56)
                            .overlay(alignment: .topTrailing) {
                                Button { chat.removeAttachment(name) } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black.opacity(0.6))
                                }
                                .buttonStyle(.plain).offset(x: 6, y: -6).help("外す")
                            }
                    }
                    if !chat.attachments.isEmpty {
                        Text("\(chat.attachments.count)／\(ChatModel.maxImages)枚").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 8).padding(.trailing, 8)
                }
            }
            inputRow
            HStack(spacing: 10) {
                Toggle(isOn: $chat.recall) { Text("過去の会話を参照する") }
                    .toggleStyle(.checkbox)
                    .help("オンにすると、送るたびに、ほかの会話から関係のありそうな所を探して AI に見せます。どの会話を見たかは返事の下に出ます。会話ごとに覚えます")
                Spacer()
                if chat.saveFailed {
                    Text("保存できません（鍵が無い）").foregroundStyle(.red)
                        .help(ChatModel.noKeyMessage + "。キーチェーンアクセスで「ログイン」キーチェーンを確かめてください")
                }
                if chat.unreadable > 0 {
                    Text("鍵が合わず読めない会話 \(chat.unreadable)件").foregroundStyle(.orange)
                        .help("キーチェーンの鍵が変わったため開けない会話があります。ファイルは消さずに残しています。前の回復キーがあれば、一覧の「…」の「回復キーを入力」で開けます")
                }
                if chat.pendingDownloads > 0 {
                    Text("iCloud から降ろしている会話 \(chat.pendingDownloads)件").foregroundStyle(.secondary)
                }
                Label((llm.display.isEmpty ? "" : llm.display + "・") + (chat.iCloud ? "AI はこの Mac の中・暗号化して iCloud に保存" : "この Mac の中・暗号化して保存"),
                      systemImage: chat.iCloud ? "lock.icloud" : "lock")
                    .foregroundStyle(.tertiary).lineLimit(1).fixedSize()
                    .help(chat.iCloud
                          ? "AI はこの Mac の中で動きます。保存する会話と画像・書類は、この Mac のキーチェーンの鍵で暗号化してから iCloud Drive に置きます（鍵は送りません）"
                          : "会話は Mac の外へ送りません。保存する会話と画像・書類は、この Mac のキーチェーンの鍵で暗号化しています")
            }
            .font(.caption)
        }
        .padding(.horizontal, 24).padding(.vertical, 14)
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Button { chooseImage() } label: { Image(systemName: "paperclip").frame(width: 28, height: 28) }
                .buttonStyle(.borderless)
                .disabled(chat.attachments.count >= ChatModel.maxImages && chat.fileAttachments.count >= ChatModel.maxFiles)
                .help("画像や書類（PDF・Word・Excel・PowerPoint・テキスト）を付ける。⌘V で貼る・ドロップでも付けられます")
            TextField("メッセージ（Enter で送る）", text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1 ... 6)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.3)))
                .onSubmit { chat.send() }
            if chat.busy {
                Button { chat.stop() } label: { Image(systemName: "stop.fill").frame(width: 28, height: 28) }
                    .help("返事を止める")
            } else {
                Button { chat.send() } label: { Image(systemName: "arrow.up").frame(width: 28, height: 28) }
                    .disabled(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && chat.attachments.isEmpty && chat.fileAttachments.isEmpty)
                    .help("送る")
            }
        }
    }
}

/// 消す前の確認（@State が使えない環境なので、小さなモデルで持つ）
final class ChatDeleteConfirm: ObservableObject {
    @Published var target: UUID?
    @Published var all = false
    /// 回復キーの表示・入力（2.0.0b7）
    @Published var sheet: ChatVaultSheet?
    /// 書き出し・読み込みの結果
    @Published var notice: String?
    /// iCloud に置く前の確かめ
    @Published var askICloud = false
}

/// 左の会話の一覧（新しく書いた順）
struct ChatList: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var confirm: ChatDeleteConfirm

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button { chat.newConversation() } label: {
                    Label("新しい会話", systemImage: "square.and.pencil").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .keyboardShortcut("n", modifiers: .command)
                .help("新しい会話（⌘N）。今の会話は一覧に残ります")
                Menu {
                    Button("会話を書き出す…") { ChatVaultFlow.export(chat, confirm) }
                        .disabled(chat.conversations.isEmpty)
                    Button("会話を読み込む…") { ChatVaultFlow.chooseImport(chat, confirm) }
                    Divider()
                    Toggle("iCloud Drive に置く（暗号化したまま）", isOn: Binding(get: { chat.iCloud }, set: { on in
                        if on { confirm.askICloud = true } else { confirm.notice = chat.setICloud(false) }
                    }))
                    Divider()
                    Button("回復キーを表示…") { ChatVaultFlow.showKey(confirm) }
                    Button("回復キーを入力…") { confirm.sheet = .enterKey(importing: nil) }
                    Divider()
                    Button("会話をすべて消す…", role: .destructive) { confirm.all = true }
                        .disabled(chat.conversations.isEmpty)
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("書き出し・読み込み、回復キー、すべて消す")
            }
            ListBox {
                List(selection: Binding(get: { chat.currentID }, set: { if let id = $0 { chat.open(id) } })) {
                    if chat.messages.isEmpty, !chat.conversations.contains(where: { $0.id == chat.currentID }) {
                        row(title: "新しい会話", time: Date()).tag(chat.currentID)
                    }
                    ForEach(chat.conversations) { item in
                        row(title: item.title, time: item.updated)
                            .tag(item.id)
                            .contextMenu {
                                Button("消す…", role: .destructive) { confirm.target = item.id }
                            }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func row(title: String, time: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).lineLimit(1)
            Text(Calendar.current.isDateInToday(time) ? Show.time(time) : Show.day(time))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.vertical, 2)
    }
}

/// 自動の要約の区切り。ここより上は、要約だけをモデルに渡している
struct SummaryDivider: View {
    let summary: String

    var body: some View {
        DisclosureGroup {
            Text(summary).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
        } label: {
            Label("会話が長くなったので、ここより前は要約して覚えています", systemImage: "rectangle.compress.vertical")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4])))
    }
}

struct ChatBubble: View {
    let message: ChatMessage
    let streaming: Bool
    var compacting = false
    var reading: (index: Int, total: Int)? = nil

    var body: some View {
        let mine = message.role == "user"
        HStack {
            if mine { Spacer(minLength: 80) }
            VStack(alignment: .leading, spacing: 4) {
                if !message.files.isEmpty {
                    HStack(spacing: 6) { ForEach(message.files) { ChatFileChip(file: $0) } }
                }
                if !message.images.isEmpty {
                    let size: CGFloat = message.images.count > 3 ? 84 : 120
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(size), spacing: 6), count: min(message.images.count, 5)),
                              alignment: .leading, spacing: 6) {
                        ForEach(message.images, id: \.self) { ChatThumbnail(name: $0, size: size) }
                    }
                    .fixedSize()
                }
                if message.text.isEmpty && streaming {
                    if let reading {
                        Label { Text("画像を1枚ずつ読んでいます（\(reading.index)／\(reading.total)枚）").font(.callout).foregroundStyle(.secondary) } icon: { ProgressView().controlSize(.small) }
                    } else if compacting {
                        Label { Text("会話が長いので、前の部分を要約しています…").font(.callout).foregroundStyle(.secondary) } icon: { ProgressView().controlSize(.small) }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                } else {
                    if mine {
                        Text(message.text)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ChatMarkdownView(text: message.text)
                    }
                }
                if !streaming, !message.text.isEmpty {
                    HStack(spacing: 8) {
                        if !mine, let seconds = message.seconds {
                            Text(String(format: "%.1f秒%@", seconds, message.cancelled ? "・途中で止めました" : ""))
                        }
                        if !mine, let model = message.model {
                            Text(model)
                        }
                        ChatCopyButton(text: message.text)
                    }
                    .font(.caption2).foregroundStyle(.tertiary)
                }
                if !mine, let refs = message.references, !refs.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "link")
                        Text("参照した会話:")
                        ForEach(refs, id: \.self) { ref in
                            Button(ref.title) { ChatModel.shared.open(ref.id) }
                                .buttonStyle(.link)
                                .lineLimit(1)
                                .help("この会話を開く")
                        }
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(mine ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05)))
            if !mine { Spacer(minLength: 80) }
        }
    }

}

/// 文をクリップボードへ写すボタン（押すと少しの間「コピー済み」）
final class CopiedFlag: ObservableObject {
    @Published var on = false
}

struct ChatCopyButton: View {
    let text: String
    @StateObject private var copied = CopiedFlag()

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied.on = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [copied] in copied.on = false }
        } label: {
            Label(copied.on ? "コピー済み" : "コピー", systemImage: copied.on ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.borderless)
        .help("この文をコピー（Markdown のまま）")
    }
}

/// 付けた画像の小さな見本（クリックで「プレビュー」で開く）
/// 付けた書類の札（2.0.0b8）。押すと元のファイルを一時的な平文の写しで開く
struct ChatFileChip: View {
    let file: ChatFile

    var icon: String {
        switch file.ext {
        case "pdf": return "doc.richtext"
        case "xlsx", "xlsm", "csv", "tsv": return "tablecells"
        case "pptx": return "rectangle.on.rectangle"
        default: return "doc.text"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name).lineLimit(1).truncationMode(.middle)
                Text("\(file.chars.formatted())字").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: 220, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.secondary.opacity(0.25)))
        .onTapGesture { ChatPreview.show(file: file) }
        .help("クリックで中身を見る（\(file.name)）")
    }
}

struct ChatThumbnail: View {
    let name: String
    let size: CGFloat

    var body: some View {
        let url = ChatModel.imageURL(name)
        Group {
            if let data = try? Data(contentsOf: url), let plain = ChatVault.open(data), let image = NSImage(data: plain) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.secondary.opacity(0.25)))
        .onTapGesture { ChatPreview.show(image: name) }
        .help("クリックで大きく見る")
    }
}
