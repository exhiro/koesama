import AppKit
import CryptoKit
import PDFKit
import SwiftUI

/// エージェント（2.0 で作業中）。どの仕事も同じ段取り:
/// 1. 利用者がフォルダと仕事を選ぶ → 2. 案を作る（手元の LLM か、アプリの計算）→ 3. 利用者が確かめて外したいものを外す・直す →
/// 4. 実行（移す・名前を変える・新しいファイルを作るだけ。消さない、上書きしない）→ 5. 全部を記録し、「元に戻す」で戻せる。
/// 仕事:
/// - 整理: すぐ下のファイルの名前・種類・大きさ・日付だけを LLM に渡し、移し先を決める（中身は読まない）
/// - 重複: 中身が同じファイルを探し（SHA-256、アプリの中だけ）、1つを残してほかを「重複」フォルダへ移す
/// - 名前: 画像・PDF・文書を1件ずつ LLM に読ませ、中身に合う名前を付け直す
/// - 表: レシート・請求書などを1件ずつ読み、日付・相手・金額の表（CSV）を新しく作る
/// - まとめ: 文書や画像を1件ずつ読み、要点のメモ（Markdown）を新しく作る
enum AgentTask: String, CaseIterable, Identifiable, Codable {
    case organize, duplicates, rename, extract, records, summary, redact
    var id: String { rawValue }

    var tab: String {
        switch self {
        case .organize: return "整理"
        case .duplicates: return "重複"
        case .rename: return "名前"
        case .extract: return "表"
        case .summary: return "まとめ"
        case .records: return "記録"
        case .redact: return "黒塗り"
        }
    }

    var headline: String {
        switch self {
        case .organize: return "フォルダを整理する"
        case .duplicates: return "重複したファイルを探す"
        case .rename: return "名前を中身に合わせて付け直す"
        case .extract: return "レシートや請求書から表を作る"
        case .summary: return "中身をまとめたメモを作る"
        case .records: return "健康診断や明細の数字を表にする"
        case .redact: return "人に渡す前に個人情報を黒く塗る"
        }
    }

    var icon: String {
        switch self {
        case .organize: return "folder.badge.gearshape"
        case .duplicates: return "square.on.square"
        case .rename: return "character.cursor.ibeam"
        case .extract: return "tablecells"
        case .summary: return "text.alignleft"
        case .records: return "chart.line.uptrend.xyaxis"
        case .redact: return "eye.slash"
        }
    }

    var defaultInstruction: String { self == .organize ? "種類と用途ごとに整理して" : "" }

    var placeholder: String {
        switch self {
        case .organize: return "どう整理するか（例: 種類と用途ごとに、仕事と個人で分けて）"
        case .duplicates: return ""
        case .rename: return "付け方の希望（空でよい。例: 先頭に日付、英語で）"
        case .extract: return "希望（空でよい。例: メモには品目を書いて）"
        case .summary: return "希望（空でよい。例: 締め切りと金額を必ず入れて）"
        case .records: return "希望（空でよい。例: 血液検査の項目だけ、食費だけ）"
        case .redact: return "希望（空でよい。例: 会社名も隠して、電話番号は残して）"
        }
    }

    var button: String {
        switch self {
        case .organize: return "計画を作る"
        case .duplicates: return "探す"
        default: return "読んで案を作る"
        }
    }

    var footnote: String {
        switch self {
        case .organize:
            return "ファイルの名前・種類・大きさ・日付だけを、この Mac の中の AI に渡します。中身は読みません。まず計画を見せ、確かめてから移します。消すことはしません。"
        case .duplicates:
            return "中のフォルダも含めて、中身がまったく同じファイルを探します（AI は使わず、この Mac の中で比べるだけ）。1つを残し、ほかは「重複」フォルダへ移します。消すことはしません。"
        case .rename:
            return "すぐ下の画像・PDF・文書を1件ずつ、この Mac の中の AI が読みます（外へは送りません）。案を見て直してから名前を変えます。"
        case .extract:
            return "すぐ下の画像・PDF を1件ずつ、この Mac の中の AI が読みます（外へは送りません）。元のファイルには触らず、表（CSV）を新しく作ります。"
        case .summary:
            return "すぐ下の文書・PDF・画像を1件ずつ、この Mac の中の AI が読みます（外へは送りません）。元のファイルには触らず、まとめのメモを新しく作ります。"
        case .records:
            return "健康診断・検査結果・カードや給与の明細などを1件ずつ、この Mac の中の AI が読みます（外へは送りません）。項目ごとの表と、日付ごとに並べた推移の表（CSV）を新しく作ります。"
        case .redact:
            return "画像・PDF・文書の文字をこの Mac の中で読み、氏名・住所・電話・メール・番号などを探します（外へは送りません）。見つけた所を確かめてから、黒く塗った写しを作ります。元のファイルには触りません。PDF はページを画像にして塗るので、下の文字は残りません。"
        }
    }

    /// 1件ずつ中身を読む仕事か
    var reads: Bool { self != .organize && self != .duplicates }
}

struct AgentMove: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String  // ファイル名（重複では、選んだフォルダからの相対パス）
    var folder: String  // 移し先（選んだフォルダからの相対パス、2段まで）
    var include = true
    var keep: String?  // 重複: 残す方のファイル（相対パス）
}

/// 1件ずつ読んだ答え（名前・表・まとめ）
struct AgentItem: Identifiable, Equatable {
    var id = UUID()
    var name: String  // 元のファイル名
    var text = ""  // 名前: 新しい名前（拡張子なし）、まとめ: 箇条書き
    var kind = ""
    var date = ""
    var party = ""
    var total = ""
    var currency = ""
    var note = ""
    var line = 0  // 黒塗り: 行の番号
    var include = true
}

/// 実行した作業の記録（元に戻すため）。`~/Library/Application Support/KoeSama/agent/` に1回ずつ
struct AgentRecord: Codable, Equatable {
    struct Moved: Codable, Equatable {
        var from: String
        var to: String
    }
    var time = Date()
    var root: String
    var moved: [Moved] = []
    var createdFolders: [String] = []
    var undone = false
    var task: String?  // 2.0.0b5 から。無ければ整理
    var createdFiles: [String]?  // 表・まとめで作ったファイル（元に戻すとゴミ箱へ）

    var kind: AgentTask { task.flatMap(AgentTask.init(rawValue:)) ?? .organize }

    /// 「前回の作業」に出す説明
    var label: String {
        switch kind {
        case .organize: return "整理 \(moved.count)件"
        case .duplicates: return "重複 \(moved.count)件を移動"
        case .rename: return "名前の付け直し \(moved.count)件"
        case .extract: return "表を作成"
        case .summary: return "まとめを作成"
        case .records: return "記録の表を作成"
        case .redact: return "黒塗りの写し \(createdFiles?.count ?? 0)件を作成"
        }
    }
}

final class AgentModel: ObservableObject {
    static let shared = AgentModel()

    enum Stage: Equatable {
        case idle, planning, review, done, undone
    }

    @Published var task = AgentTask.organize {
        didSet {
            guard task != oldValue else { return }
            if instruction == oldValue.defaultInstruction { instruction = task.defaultInstruction }
            reset()
        }
    }
    @Published var folder: URL?
    @Published var instruction = AgentTask.organize.defaultInstruction
    @Published private(set) var stage = Stage.idle
    @Published private(set) var progress = 0  // 計画を書いた語の数
    @Published private(set) var readIndex = 0  // 読んでいる件（1から）
    @Published private(set) var readTotal = 0
    @Published private(set) var readName = ""
    @Published private(set) var summary = ""
    @Published var moves: [AgentMove] = []
    @Published var items: [AgentItem] = []
    @Published private(set) var fileCount = 0
    @Published private(set) var skipped = 0  // 多すぎて渡さなかったファイル
    @Published var error: String?
    @Published private(set) var last: AgentRecord?
    @Published private(set) var seconds: Double?
    private var requestID = ""
    private var files: [String] = []
    private var queue: [URL] = []
    private var started = Date()
    private var scanCancelled = false
    /// 黒塗り: 読み取ったファイル（塗る時に使う）
    private var redactDocs: [String: AgentRedact.Document] = [:]

    /// エンジンへ送る（AppDelegate が設定する）
    var sendToEngine: ((_ id: String, _ instruction: String, _ files: [[String: String]], _ folders: [String]) -> Void)?
    var askEngine: ((_ id: String, _ task: String, _ name: String, _ instruction: String, _ text: String, _ image: String?) -> Void)?
    var cancelInEngine: ((_ id: String) -> Void)?

    /// 1回に渡すファイルの数（多いと計画が長くなり、時間もかかる）
    static let maxFiles = 200
    /// 1回に読むファイルの数（1件に数秒かかる）
    static let maxReads = 50
    /// 重複を探す時に見るファイルの数
    static let maxScan = 20000
    static let duplicateFolder = "重複"
    static var recordFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/KoeSama/agent", isDirectory: true)
    static let imageTypes: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "gif", "tif", "tiff", "webp", "bmp"]
    static let plainTypes: Set<String> = ["txt", "md", "markdown", "csv", "tsv", "json", "log", "text"]
    static let richTypes: Set<String> = ["rtf", "rtfd", "doc", "docx", "odt", "html", "htm", "webarchive"]

    init() { last = Self.loadLast() }

    var planning: Bool { stage == .planning }

    // MARK: フォルダ

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "作業するフォルダを選んでください"
        panel.prompt = "このフォルダを選ぶ"
        if panel.runModal() == .OK, let url = panel.url {
            folder = url
            reset()
        }
    }

    func useDownloads() {
        folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        reset()
    }

    func reset() {
        if planning { cancel() }
        stage = .idle
        moves = []
        items = []
        redactDocs = [:]
        summary = ""
        error = nil
        seconds = nil
    }

    func start() {
        switch task {
        case .organize: makePlan()
        case .duplicates: findDuplicates()
        default: startReading()
        }
    }

    /// すぐ下のファイル（隠しファイル・フォルダを除く）を新しい順に。folders にはすぐ下のフォルダの名前
    private func topFiles(_ folder: URL) -> (files: [(url: URL, values: URLResourceValues)], folders: [String])? {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey, .localizedTypeDescriptionKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            return nil
        }
        var list: [(url: URL, values: URLResourceValues)] = []
        var folders: [String] = []
        for url in items {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isDirectory == true, values.isPackage != true {
                folders.append(url.lastPathComponent)
            } else {
                list.append((url, values))
            }
        }
        list.sort { ($0.values.contentModificationDate ?? .distantPast) > ($1.values.contentModificationDate ?? .distantPast) }
        return (list, folders.sorted())
    }

    // MARK: 整理

    func makePlan() {
        guard let folder, !planning else { return }
        guard let sendToEngine else {
            error = "エンジンが動いていません"
            return
        }
        error = nil
        guard let (list, folders) = topFiles(folder) else {
            error = "フォルダを読めません（アクセスの許可が必要かもしれません）"
            return
        }
        guard !list.isEmpty else {
            error = "このフォルダのすぐ下には、整理するファイルがありません"
            return
        }
        // 多すぎる時は新しいものから（古いものは次の回に）
        fileCount = list.count
        skipped = max(0, list.count - Self.maxFiles)
        let chosen = list.prefix(Self.maxFiles)
        files = chosen.map { $0.url.lastPathComponent }
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        let payload: [[String: String]] = chosen.map { item in
            [
                "name": item.url.lastPathComponent,
                "kind": item.values.localizedTypeDescription ?? item.url.pathExtension,
                "size": ByteCountFormatter.string(fromByteCount: Int64(item.values.fileSize ?? 0), countStyle: .file),
                "modified": item.values.contentModificationDate.map { day.string(from: $0) } ?? "",
            ]
        }
        requestID = UUID().uuidString
        progress = 0
        stage = .planning
        sendToEngine(requestID, instruction.trimmingCharacters(in: .whitespacesAndNewlines), payload, folders)
    }

    func cancel() {
        guard planning else { return }
        if task == .duplicates {
            scanCancelled = true
        } else {
            cancelInEngine?(requestID)
        }
        queue = []
        requestID = ""
        stage = .idle
    }

    // MARK: 重複（AI を使わない）

    func findDuplicates() {
        guard let folder, !planning else { return }
        error = nil
        stage = .planning
        progress = 0
        readIndex = 0
        readTotal = 0
        scanCancelled = false
        started = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Self.duplicates(in: folder, cancelled: { self?.scanCancelled ?? true }) { done, total in
                DispatchQueue.main.async {
                    self?.readIndex = done
                    self?.readTotal = total
                }
            }
            DispatchQueue.main.async {
                guard let self, self.planning, self.task == .duplicates, !self.scanCancelled else { return }
                self.fileCount = result.scanned
                self.skipped = result.skipped
                self.seconds = Date().timeIntervalSince(self.started)
                self.moves = result.moves
                if result.moves.isEmpty {
                    self.error = "中身が同じファイルはありませんでした（\(result.scanned)件を比べました）"
                    self.stage = .idle
                } else {
                    let groups = Set(result.moves.compactMap(\.keep)).count
                    self.summary = "中身が同じファイルが\(groups)組ありました。1つずつ残し、ほかの\(result.moves.count)件を「\(Self.duplicateFolder)」へ移します"
                    self.stage = .review
                }
            }
        }
    }

    /// 中身が同じファイルの組を探す。大きさで先に分け、同じ大きさのものだけ SHA-256 を比べる。
    /// 残すのは、浅い場所・短い名前・古いものの順で1つ
    static func duplicates(in root: URL, cancelled: () -> Bool = { false }, progress: (Int, Int) -> Void = { _, _ in })
        -> (moves: [AgentMove], scanned: Int, skipped: Int)
    {
        // 名前は文字のまま（enumerator(atPath:) の相対パス）。URL を通すと濁点のある名前が分解した形になる
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .creationDateKey]
        guard let walker = FileManager.default.enumerator(atPath: root.path) else { return ([], 0, 0) }
        var bySize: [Int: [(path: String, created: Date)]] = [:]
        var scanned = 0
        var skipped = 0
        while let relative = walker.nextObject() as? String {
            let name = (relative as NSString).lastPathComponent
            if name.hasPrefix(".") || relative == duplicateFolder || relative.hasPrefix(duplicateFolder + "/") {
                if (walker.fileAttributes?[.type] as? FileAttributeType) == .typeDirectory { walker.skipDescendants() }
                continue
            }
            let url = URL(fileURLWithPath: join(root.path, relative))
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if (walker.fileAttributes?[.type] as? FileAttributeType) == .typeDirectory {
                if (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { walker.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true, let size = values.fileSize, size > 0 else { continue }
            if scanned >= maxScan {
                skipped += 1
                continue
            }
            scanned += 1
            bySize[size, default: []].append((relative, values.creationDate ?? .distantFuture))
        }
        let candidates = bySize.values.filter { $0.count > 1 }
        let total = candidates.reduce(0) { $0 + $1.count }
        var done = 0
        var moves: [AgentMove] = []
        for group in candidates {
            var byHash: [String: [(path: String, created: Date)]] = [:]
            for file in group {
                if cancelled() { return ([], scanned, skipped) }
                if let hash = sha256(URL(fileURLWithPath: join(root.path, file.path))) { byHash[hash, default: []].append(file) }
                done += 1
                if done % 20 == 0 || done == total { progress(done, total) }
            }
            for same in byHash.values where same.count > 1 {
                let sorted = same.sorted {
                    let a = ($0.path.split(separator: "/").count, $0.path.count, $0.created)
                    let b = ($1.path.split(separator: "/").count, $1.path.count, $1.created)
                    return a < b
                }
                for other in sorted.dropFirst() {
                    moves.append(AgentMove(name: other.path, folder: duplicateFolder, keep: sorted[0].path))
                }
            }
        }
        moves.sort { ($0.keep ?? "", $0.name) < ($1.keep ?? "", $1.name) }
        return (moves, scanned, skipped)
    }

    static func sha256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try? handle.read(upToCount: 1 << 20), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: 1件ずつ読む（名前・表・まとめ）

    /// 読めるファイルか（仕事ごと）
    static func readable(_ url: URL, for task: AgentTask) -> Bool {
        let ext = url.pathExtension.lowercased()
        if imageTypes.contains(ext) || ext == "pdf" { return true }
        if task == .extract { return false }  // 表は画像と PDF だけ
        if task == .redact, richTypes.contains(ext) { return false }  // 黒塗りの写しは文（.txt）で作るので、書式のある文書は扱わない
        return plainTypes.contains(ext) || richTypes.contains(ext)
    }

    func startReading() {
        guard let folder, !planning else { return }
        guard askEngine != nil else {
            error = "エンジンが動いていません"
            return
        }
        error = nil
        guard let (list, _) = topFiles(folder) else {
            error = "フォルダを読めません（アクセスの許可が必要かもしれません）"
            return
        }
        let usable = list.map(\.url).filter { Self.readable($0, for: task) }
        guard !usable.isEmpty else {
            error = task == .extract
                ? "このフォルダのすぐ下に、画像や PDF がありません"
                : "このフォルダのすぐ下に、読めるファイル（画像・PDF・文書）がありません"
            return
        }
        fileCount = usable.count
        skipped = max(0, usable.count - Self.maxReads)
        queue = Array(usable.prefix(Self.maxReads))
        readTotal = queue.count
        readIndex = 0
        items = []
        redactDocs = [:]
        started = Date()
        stage = .planning
        askNext()
    }

    private func askNext() {
        guard planning, let askEngine else { return }
        guard !queue.isEmpty else {
            finishReading()
            return
        }
        let url = queue.removeFirst()
        readIndex += 1
        readName = url.lastPathComponent
        if task == .redact {
            // 文字を読む（時間がかかるので裏で）→ 決まりで探す → 行の番号付きで LLM に渡す
            let id = UUID().uuidString
            requestID = id
            let wish = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = Result { try AgentRedact.read(url) }
                DispatchQueue.main.async {
                    guard let self, self.planning, self.requestID == id else { return }
                    switch result {
                    case .failure(let error):
                        self.items.append(AgentItem(name: url.lastPathComponent, text: "\(error)", kind: "なし", include: false))
                        self.askNext()
                    case .success(let document):
                        self.redactDocs[url.lastPathComponent] = document
                        let text = AgentRedact.numbered(document)
                        if text.isEmpty {
                            self.items.append(AgentItem(name: url.lastPathComponent, text: "文字がありませんでした", kind: "なし", include: false))
                            self.askNext()
                        } else {
                            askEngine(id, "redact", url.lastPathComponent, wish, text, nil)
                        }
                    }
                }
            }
            return
        }
        guard let content = Self.content(of: url) else {
            items.append(AgentItem(name: url.lastPathComponent, include: false))
            askNext()
            return
        }
        requestID = UUID().uuidString
        askEngine(requestID, task.rawValue, url.lastPathComponent, instruction.trimmingCharacters(in: .whitespacesAndNewlines), content.text, content.image)
    }

    /// エンジンに渡す中身: 画像はそのままのパス、PDF は文（文が無ければ1ページ目を画像に）、文書は文
    /// content の image がこれで始まる時は、パスではなく base64 の画像（エンジンには image_data で渡す）
    static let imageDataPrefix = "base64:"

    /// agent_ask の画像の欄: パスは "image"、メモリの画像は "image_data"
    static func imageField(_ image: String) -> (key: String, value: String) {
        image.hasPrefix(imageDataPrefix) ? ("image_data", String(image.dropFirst(imageDataPrefix.count))) : ("image", image)
    }

    static func content(of url: URL) -> (text: String, image: String?)? {
        let ext = url.pathExtension.lowercased()
        if imageTypes.contains(ext) { return ("", url.path) }
        if ext == "pdf" {
            guard let document = PDFDocument(url: url) else { return nil }
            let text = (document.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count >= 20 { return (String(text.prefix(6000)), nil) }
            guard let page = document.page(at: 0) else { return nil }
            let bounds = page.bounds(for: .mediaBox)
            let scale = 1600 / max(bounds.width, bounds.height, 1)
            let image = page.thumbnail(of: NSSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
            guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
            // ページの絵はファイルにせず、base64 で渡す（2.0.0b10。前は一時フォルダに PNG を置いていた）
            return ("", AgentModel.imageDataPrefix + png.base64EncodedString())
        }
        if plainTypes.contains(ext) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .shiftJIS) ?? String(data: data, encoding: .japaneseEUC)
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (String(text.prefix(6000)), nil)
        }
        if richTypes.contains(ext) {
            guard let text = try? NSAttributedString(url: url, options: [:], documentAttributes: nil).string,
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return (String(text.prefix(6000)), nil)
        }
        return nil
    }

    private func answered(_ text: String) {
        let name = readName
        var item = AgentItem(name: name)
        switch task {
        case .rename:
            let ext = (name as NSString).pathExtension
            item.text = Self.cleanName(text, ext: ext)
            let current = (name as NSString).deletingPathExtension
            item.include = !item.text.isEmpty && item.text != current
        case .extract:
            let fields = Self.parseFields(text)
            item.kind = fields["kind"] ?? ""
            item.date = fields["date"] ?? ""
            item.party = fields["party"] ?? ""
            item.total = Self.cleanAmount(fields["total"] ?? "")
            item.currency = fields["currency"] ?? ""
            item.note = fields["note"] ?? ""
            item.include = !(item.kind == "その他" && item.total.isEmpty)
        case .summary:
            item.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            item.include = !item.text.isEmpty
        case .redact:
            guard let document = redactDocs[name] else { return }
            let kept = AgentRedact.keptKinds(instruction)
            let found = AgentRedact.merge(AgentRedact.patternFindings(document) + AgentRedact.modelFindings(text, document)).filter { !kept.contains($0.kind) }
            if found.isEmpty {
                items.append(AgentItem(name: name, text: "個人情報は見つかりませんでした", kind: "なし", include: false))
            }
            for f in found { items.append(AgentItem(name: name, text: f.text, kind: f.kind, line: f.line)) }
            return
        case .records:
            let rows = (Self.parseJSON(text)?["rows"] as? [[String: Any]]) ?? []
            func field(_ row: [String: Any], _ key: String) -> String {
                if let s = row[key] as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
                if let n = row[key] as? NSNumber { return n.stringValue }
                return ""
            }
            var added = 0
            for row in rows {
                var r = AgentItem(name: name)
                r.date = field(row, "date")
                r.party = field(row, "item")
                r.total = Self.cleanNumber(field(row, "value"))
                r.currency = field(row, "unit")
                r.note = field(row, "note")
                guard !r.party.isEmpty, !r.total.isEmpty else { continue }
                items.append(r)
                added += 1
            }
            if added == 0 { items.append(AgentItem(name: name, text: "記録が見つかりませんでした", kind: "なし", include: false)) }
            return
        default:
            break
        }
        items.append(item)
    }

    private func finishReading() {
        seconds = Date().timeIntervalSince(started)
        let useful = items.filter(\.include).count
        guard useful > 0 else {
            error = task == .extract ? "表に入れられる書類はありませんでした" : "案を作れるファイルはありませんでした"
            stage = .idle
            return
        }
        switch task {
        case .rename: summary = "\(items.count)件を読みました。名前を変える案は\(useful)件です"
        case .redact:
            let files = Set(items.filter(\.include).map(\.name)).count
            summary = "\(readTotal)件を読み、\(files)件のファイルで隠す所が\(useful)か所見つかりました"
        case .records:
            let files = Set(items.filter(\.include).map(\.name)).count
            summary = "\(readTotal)件を読み、\(files)件のファイルから\(useful)行の記録を取り出しました"
        case .extract: summary = "\(items.count)件を読みました。表に入れるのは\(useful)件です"
        default: summary = "\(items.count)件を読みました。まとめに入れるのは\(useful)件です"
        }
        stage = .review
    }

    /// モデルが付けた名前を、ファイル名に使える形にする（1行目だけ、引用符・拡張子・/ : を外す、40文字まで）
    static func cleanName(_ raw: String, ext: String) -> String {
        var line = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`「」『』*"))
        if let colon = line.range(of: "名前:") ?? line.range(of: "名前："), colon.lowerBound == line.startIndex {
            line = String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        if !ext.isEmpty, line.lowercased().hasSuffix("." + ext.lowercased()) { line = String(line.dropLast(ext.count + 1)) }
        line = line.replacingOccurrences(of: "/", with: "・").replacingOccurrences(of: ":", with: "：")
        while line.hasPrefix(".") { line.removeFirst() }
        // 長すぎる時は60文字まで（英語の名前で、40文字では語の途中で切れた）。区切り（- _ 空白）があればそこで切る
        if line.count > 60 {
            let head = String(line.prefix(60))
            if let cut = head.lastIndex(where: { "-_ ".contains($0) }), head.distance(from: head.startIndex, to: cut) > 30 { line = String(head[..<cut]) } else { line = head }
        }
        return line.trimmingCharacters(in: CharacterSet(charactersIn: " -_"))
    }

    static func parseFields(_ text: String) -> [String: String] {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
            let data = String(text[start ... end]).data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        var fields: [String: String] = [:]
        for (key, value) in json {
            if let s = value as? String { fields[key] = s.trimmingCharacters(in: .whitespacesAndNewlines) } else if let n = value as? NSNumber { fields[key] = n.stringValue }
        }
        return fields
    }

    /// 形の崩れた計画から、移し先を1件ずつ拾う（200件の時、最後の } が抜けて読めなかった。2.0.0b6 の試験）
    static func salvage(_ text: String) -> [String: Any]? {
        guard let regex = try? NSRegularExpression(pattern: #"\{\s*"n"\s*:\s*"?(\d+)"?\s*,\s*"to"\s*:\s*"([^"]*)"\s*\}"#) else { return nil }
        let ns = text as NSString
        let moves = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            ["n": Int(ns.substring(with: $0.range(at: 1))) ?? 0, "to": ns.substring(with: $0.range(at: 2))] as [String: Any]
        }
        guard !moves.isEmpty else { return nil }
        var summary = ""
        if let match = try? NSRegularExpression(pattern: #""summary"\s*:\s*"([^"]*)""#).firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
            summary = ns.substring(with: match.range(at: 1))
        }
        return ["summary": summary, "moves": moves]
    }

    static func parseJSON(_ text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
            let data = String(text[start ... end]).data(using: .utf8)
        else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// 記録の値: 数字・小数点・負の印だけ（「120/80」の血圧はそのまま）
    static func cleanNumber(_ raw: String) -> String {
        let s = AgentRedact.narrow(raw).replacingOccurrences(of: ",", with: "")
        if s.range(of: #"^\s*-?\d+(\.\d+)?\s*/\s*-?\d+(\.\d+)?\s*$"#, options: .regularExpression) != nil { return s.replacingOccurrences(of: " ", with: "") }
        let kept = s.filter { $0.isASCII && ($0.isNumber || $0 == "." || $0 == "-") }
        return kept
    }

    /// 金額を数字だけに（「2,010円」→「2010」）
    static func cleanAmount(_ raw: String) -> String {
        let kept = raw.filter { $0.isASCII && ($0.isNumber || $0 == ".") }
        return kept.isEmpty ? "" : kept
    }

    // MARK: エンジンからの知らせ（メインスレッド）

    func progress(id: String, tokens: Int) {
        if id == requestID, planning { progress = tokens }
    }

    func planned(id: String, text: String, seconds: Double?) {
        guard id == requestID, planning else { return }
        if task.reads {
            answered(text)
            askNext()
            return
        }
        self.seconds = seconds
        guard let plan = Self.parse(text, files: files) else {
            error = "計画を読み取れませんでした。頼み方を変えて、もう一度試してください"
            stage = .idle
            return
        }
        summary = plan.summary
        moves = plan.moves
        stage = plan.moves.isEmpty ? .idle : .review
        if plan.moves.isEmpty { error = "移すファイルはありませんでした（\(plan.summary)）" }
    }

    func failed(id: String, message: String) {
        guard id == requestID else { return }
        stopReading(message)
    }

    /// エンジンが打ち切った（チャットを始めた、エンジンが止まった）
    func interrupted(id: String) {
        guard id == requestID, planning else { return }
        stopReading("途中で止まりました（チャットを始めると止まります）。もう一度試してください")
    }

    /// 読んでいる途中で止まった時は、読めた分だけで案を見せる
    private func stopReading(_ message: String) {
        queue = []
        if task.reads, items.contains(where: \.include) {
            finishReading()
            error = message + "（読めた分だけ表示しています）"
        } else {
            error = message
            stage = .idle
        }
    }

    func engineRestarted() {
        if planning, task != .duplicates { interrupted(id: requestID) }
    }

    /// モデルの答え（JSON）を読む。番号が一覧に無いもの・二度目のもの・移し先がおかしいものは捨てる
    static func parse(_ text: String, files: [String]) -> (summary: String, moves: [AgentMove])? {
        guard let json = parseJSON(text) ?? parseJSON(text + "}") ?? parseJSON(text + "]}") ?? salvage(text) else { return nil }
        var used = Set<Int>()
        var moves: [AgentMove] = []
        for item in json["moves"] as? [[String: Any]] ?? [] {
            let number = (item["n"] as? Int) ?? Int(item["n"] as? String ?? "") ?? 0
            guard number >= 1, number <= files.count, !used.contains(number),
                let folder = cleanFolder(item["to"] as? String ?? "")
            else { continue }
            used.insert(number)
            moves.append(AgentMove(name: files[number - 1], folder: folder))
        }
        return (json["summary"] as? String ?? "", moves)
    }

    /// 移し先を、選んだフォルダの中の2段までの名前にする（".." や "/" で外へ出させない）
    static func cleanFolder(_ raw: String) -> String? {
        let parts = raw.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") && !$0.contains(":") }
            .prefix(2).map { String($0.prefix(40)) }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    // MARK: 実行と元に戻す

    var included: [AgentMove] { moves.filter(\.include) }
    var includedItems: [AgentItem] { items.filter { $0.include && $0.kind != "なし" && (task != .rename || !$0.text.isEmpty) } }
    var canRun: Bool { task.reads ? !includedItems.isEmpty : !included.isEmpty }

    func run() {
        guard let folder, stage == .review else { return }
        var record = AgentRecord(root: folder.path, task: task.rawValue)
        var failures = 0
        switch task {
        case .organize, .duplicates: failures = runMoves(folder, &record)
        case .rename: failures = runRenames(folder, &record)
        case .redact:
            var created: [String] = []
            for name in Set(includedItems.map(\.name)).sorted() {
                guard let document = redactDocs[name] else {
                    failures += 1
                    continue
                }
                let findings = includedItems.filter { $0.name == name }.map { AgentRedact.Finding(line: $0.line, text: $0.text, kind: $0.kind) }
                do {
                    created.append(try AgentRedact.write(document, findings).path)
                } catch {
                    failures += 1
                }
            }
            record.createdFiles = created
        case .records:
            do {
                record.createdFiles = try writeRecords(folder).map(\.path)
            } catch {
                self.error = "ファイルを作れませんでした: \(error.localizedDescription)"
                return
            }
        case .extract, .summary:
            do {
                record.createdFiles = [try writeOutput(folder).path]
            } catch {
                self.error = "ファイルを作れませんでした: \(error.localizedDescription)"
                return
            }
        }
        save(record)
        last = record
        stage = .done
        error = failures > 0 ? "\(failures)件はできませんでした（使用中か、もう無いファイル）" : nil
    }

    /// パスは文字のままつなぐ（URL の appendingPathComponent は濁点のある名前を分解した形に変え、
    /// 元に戻した後に「見た目は同じで中身の違う名前」になった。2.0.0b6 の試験で見つけた）
    static func join(_ base: String, _ name: String) -> String { base.hasSuffix("/") ? base + name : base + "/" + name }

    private func runMoves(_ folder: URL, _ record: inout AgentRecord) -> Int {
        let manager = FileManager.default
        let root = folder.path
        var failures = 0
        for move in included {
            let source = Self.join(root, move.name)
            guard manager.fileExists(atPath: source) else {
                failures += 1
                continue
            }
            // 作るフォルダを記録（元に戻す時、空なら片付ける）
            var path = root
            for part in move.folder.split(separator: "/") {
                path = Self.join(path, String(part))
                if !manager.fileExists(atPath: path) {
                    if mkdir(path, 0o755) == 0 { record.createdFolders.append(path) }
                }
            }
            let destination = Self.freePath(Self.join(path, (move.name as NSString).lastPathComponent))
            do {
                try Self.move(path: source, to: destination)
                record.moved.append(.init(from: source, to: destination))
            } catch {
                failures += 1
            }
        }
        return failures
    }

    private func runRenames(_ folder: URL, _ record: inout AgentRecord) -> Int {
        let manager = FileManager.default
        let root = folder.path
        var failures = 0
        for item in includedItems {
            let source = Self.join(root, item.name)
            let ext = (item.name as NSString).pathExtension
            let base = Self.cleanName(item.text, ext: ext)
            guard !base.isEmpty, manager.fileExists(atPath: source) else {
                failures += 1
                continue
            }
            let name = ext.isEmpty ? base : base + "." + ext
            if name == item.name { continue }
            let destination = Self.freePath(Self.join(root, name))
            do {
                try Self.move(path: source, to: destination)
                record.moved.append(.init(from: source, to: destination))
            } catch {
                failures += 1
            }
        }
        return failures
    }

    /// 表（CSV、Excel でも文字化けしないよう BOM 付き）かまとめ（Markdown）を、選んだフォルダに新しく作る
    private func writeOutput(_ folder: URL) throws -> URL {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HHmm"
        let now = stamp.string(from: Date())
        let file: URL
        let body: String
        if task == .extract {
            file = Self.freeName(folder.appendingPathComponent("読み取り結果 \(now).csv"))
            var rows = [["ファイル", "種類", "日付", "相手", "金額", "通貨", "メモ"]]
            for item in includedItems { rows.append([item.name, item.kind, item.date, item.party, item.total, item.currency, item.note]) }
            body = "\u{FEFF}" + rows.map { $0.map(Self.csvField).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
        } else {
            file = Self.freeName(folder.appendingPathComponent("まとめ \(now).md"))
            var lines = ["# まとめ（\(folder.lastPathComponent)、\(now)）", ""]
            for item in includedItems {
                lines += ["## \(item.name)", "", item.text, ""]
            }
            body = lines.joined(separator: "\n")
        }
        try Data(body.utf8).write(to: file, options: .withoutOverwriting)
        return file
    }

    /// 記録: 項目ごとの表（長い形）と、日付が2つ以上ある時は推移の表（行が項目、列が日付）
    private func writeRecords(_ folder: URL) throws -> [URL] {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HHmm"
        let now = stamp.string(from: Date())
        let rows = includedItems.sorted { ($0.party, $0.date, $0.name) < ($1.party, $1.date, $1.name) }
        var table = [["項目", "日付", "値", "単位", "メモ", "ファイル"]]
        for r in rows { table.append([r.party, r.date, r.total, r.currency, r.note, r.name]) }
        let main = Self.freeName(folder.appendingPathComponent("記録 \(now).csv"))
        try Data(Self.csv(table).utf8).write(to: main, options: .withoutOverwriting)
        var out = [main]
        let dates = Array(Set(rows.map(\.date).filter { !$0.isEmpty })).sorted()
        if dates.count >= 2 {
            let names = Array(Set(rows.map { $0.party + ($0.currency.isEmpty ? "" : "（\($0.currency)）") })).sorted()
            var pivot = [["項目"] + dates]
            for name in names {
                var line = [name]
                for date in dates {
                    let values = rows.filter { $0.party + ($0.currency.isEmpty ? "" : "（\($0.currency)）") == name && $0.date == date }.map(\.total)
                    line.append(values.joined(separator: " / "))
                }
                pivot.append(line)
            }
            let trend = Self.freeName(folder.appendingPathComponent("記録の推移 \(now).csv"))
            try Data(Self.csv(pivot).utf8).write(to: trend, options: .withoutOverwriting)
            out.append(trend)
        }
        return out
    }

    static func csv(_ rows: [[String]]) -> String {
        "\u{FEFF}" + rows.map { $0.map(csvField).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    static func csvField(_ s: String) -> String {
        let flat = s.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        return flat.contains(where: { $0 == "," || $0 == "\"" }) ? "\"" + flat.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : flat
    }

    /// 最後の作業を元に戻す（移した・名前を変えたファイルを元へ。作ったフォルダは空なら片付ける。作ったファイルはゴミ箱へ）
    func undo() {
        guard var record = last, !record.undone else { return }
        let manager = FileManager.default
        var failures = 0
        for item in record.moved.reversed() {
            // パスは記録した文字のまま使う（URL(fileURLWithPath:) を通すと、濁点のある名前が分解した形に変わる）
            let back = Self.freePath(item.from)
            do {
                try Self.move(path: item.to, to: back)
            } catch {
                failures += 1
            }
        }
        for path in record.createdFolders.reversed() {
            let contents = (try? manager.contentsOfDirectory(atPath: path)) ?? ["?"]
            if contents.allSatisfy({ $0 == ".DS_Store" }) { try? manager.removeItem(atPath: path) }
        }
        for path in record.createdFiles ?? [] where manager.fileExists(atPath: path) {
            do {
                try manager.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            } catch {
                failures += 1
            }
        }
        record.undone = true
        save(record)
        last = record
        stage = .undone
        error = failures > 0 ? "\(failures)件は戻せませんでした（後から動かされたファイル）" : nil
    }

    /// 移す・名前を変える。名前の文字をそのまま保つ（FileManager.moveItem はパスを分解した形（NFD）に変えて書くので、
    /// 「コピー」のような濁点・半濁点のある名前が、元に戻した後に見た目は同じで中身の違う名前になった）。
    /// 移し先に同じ名前があれば失敗する（上書きしない）。別のディスクへは FileManager に任せる
    static func move(_ source: URL, _ destination: URL) throws {
        try move(path: source.path, to: destination.path)
    }

    static func move(path source: String, to destination: String) throws {
        if renamex_np(source, destination, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        if code == EXDEV {
            try FileManager.default.moveItem(atPath: source, toPath: destination)
            return
        }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }

    /// freeName の文字のまま版（元に戻す時）
    static func freePath(_ path: String) -> String {
        let manager = FileManager.default
        guard manager.fileExists(atPath: path) else { return path }
        let ns = path as NSString
        let folder = ns.deletingLastPathComponent
        let ext = ns.pathExtension
        let base = (ns.lastPathComponent as NSString).deletingPathExtension
        for n in 2 ... 999 {
            let candidate = folder + "/" + (ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            if !manager.fileExists(atPath: candidate) { return candidate }
        }
        return folder + "/" + UUID().uuidString + (ext.isEmpty ? "" : "." + ext)
    }

    /// 同じ名前があれば「名前 2.拡張子」のようにずらす（上書きしない）
    static func freeName(_ url: URL) -> URL {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        let folder = url.deletingLastPathComponent()
        for n in 2 ... 999 {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = folder.appendingPathComponent(name)
            if !manager.fileExists(atPath: candidate.path) { return candidate }
        }
        return folder.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : "." + ext))
    }

    /// 記録（どのファイルをどこへ動かしたか。ファイル名や中身の要約が入る）は封じて置く（2.0.0b10。鍵が無ければ書かない）
    private func save(_ record: AgentRecord) {
        try? FileManager.default.createDirectory(at: Self.recordFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = ISO8601DateFormatter().string(from: record.time).replacingOccurrences(of: ":", with: "-") + ".json"
        if let data = try? JSONEncoder().encode(record), let sealed = ChatVault.seal(data) {
            try? sealed.write(to: Self.recordFolder.appendingPathComponent(name), options: .atomic)
        }
    }

    private static func loadLast() -> AgentRecord? {
        sealOldRecords()
        let files = (try? FileManager.default.contentsOfDirectory(at: recordFolder, includingPropertiesForKeys: nil)) ?? []
        guard let newest = files.filter({ $0.pathExtension == "json" }).map(\.lastPathComponent).sorted().last,
              let data = ChatVault.openFile(recordFolder.appendingPathComponent(newest)) else { return nil }
        return try? JSONDecoder().decode(AgentRecord.self, from: data)
    }

    /// 2.0.0b9 までの平文の記録を封じて書き直す。封じた数を返す
    @discardableResult
    static func sealOldRecords() -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: recordFolder, includingPropertiesForKeys: nil)) ?? []
        var count = 0
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url), !ChatVault.isSealed(data), let sealed = ChatVault.seal(data) else { continue }
            if (try? sealed.write(to: url, options: .atomic)) != nil { count += 1 }
        }
        return count
    }

    /// 見た目の確かめ用（--maincheck、--agentcheck）
    func preview(folder: URL, summary: String, moves: [AgentMove], stage: Stage, task: AgentTask = .organize, items: [AgentItem] = []) {
        self.task = task
        self.folder = folder
        self.summary = summary
        self.moves = moves
        self.items = items
        self.stage = stage
        fileCount = max(moves.count, items.count) + 2
        seconds = 12.3
    }

    func reloadLast() { last = Self.loadLast() }
}

// MARK: - 画面

struct AgentPage: View {
    @ObservedObject var agent: AgentModel
    @ObservedObject private var llm = LLMName.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            taskCard
            if let error = agent.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
            }
            switch agent.stage {
            case .idle:
                if let last = agent.last, !last.undone { lastRun(last) }
                Spacer()
            case .planning:
                planningView
                Spacer()
            case .review:
                review
            case .done:
                doneView
                Spacer()
            case .undone:
                Label("元に戻しました。", systemImage: "arrow.uturn.backward.circle").font(.headline)
                Spacer()
            }
        }
        .padding(.horizontal, 24).padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 頼みの欄: 仕事・フォルダ・頼み
    private var taskCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $agent.task) {
                ForEach(AgentTask.allCases) { Text($0.tab).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().disabled(agent.planning)
            Label(agent.task.headline, systemImage: agent.task.icon).font(.headline)
            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text(agent.folder.map { $0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") } ?? "フォルダがまだ選ばれていません")
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(agent.folder == nil ? .secondary : .primary)
                Spacer()
                Button("ダウンロード") { agent.useDownloads() }.disabled(agent.planning)
                Button("選ぶ…") { agent.chooseFolder() }.disabled(agent.planning)
            }
            HStack(spacing: 8) {
                if agent.task != .duplicates {
                    TextField(agent.task.placeholder, text: $agent.instruction)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { agent.start() }
                } else {
                    Spacer()
                }
                if agent.planning {
                    Button("やめる") { agent.cancel() }
                } else {
                    Button(agent.task.button) { agent.start() }
                        .buttonStyle(.borderedProminent)
                        .disabled(agent.folder == nil)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(agent.task.footnote)
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                if agent.task != .duplicates, !llm.display.isEmpty {
                    Label(llm.display, systemImage: "cpu").font(.caption).foregroundStyle(.tertiary).fixedSize()
                        .help("この仕事に使う、この Mac の中の AI")
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private var planningView: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Group {
                switch agent.task {
                case .organize:
                    Text("計画を作っています…（\(agent.fileCount)件のファイル\(agent.progress > 0 ? "、\(agent.progress)語" : "")）")
                case .duplicates:
                    Text(agent.readTotal > 0 ? "中身を比べています…（\(agent.readIndex)／\(agent.readTotal)件）" : "ファイルを数えています…")
                default:
                    Text("読んでいます… \(agent.readIndex)／\(agent.readTotal)件目（\(agent.readName)）")
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    private var countLine: String {
        let time = agent.seconds.map { String(format: "・%.0f秒", $0) } ?? ""
        switch agent.task {
        case .organize:
            let places = Set(agent.moves.map(\.folder)).count
            return "\(agent.moves.count)件を\(places)か所のフォルダへ（\(agent.fileCount - agent.moves.count)件はそのまま）\(time)\(agent.skipped > 0 ? "・多いので新しい\(AgentModel.maxFiles)件だけ" : "")"
        case .duplicates:
            return "\(agent.fileCount)件を比べました\(time)\(agent.skipped > 0 ? "・多いので\(AgentModel.maxScan)件まで" : "")"
        default:
            return "\(agent.items.count)件を読みました\(time)\(agent.skipped > 0 ? "・多いので新しい\(AgentModel.maxReads)件だけ" : "")"
        }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(agent.summary.isEmpty ? "計画ができました" : agent.summary).font(.headline).fixedSize(horizontal: false, vertical: true)
                Text(countLine).font(.callout).foregroundStyle(.secondary)
            }
            ListBox {
                List {
                    switch agent.task {
                    case .organize: moveList
                    case .duplicates: duplicateList
                    case .rename: renameList
                    case .extract: extractList
                    case .summary: summaryList
                    case .records: recordList
                    case .redact: redactList
                    }
                }
                .scrollContentBackground(.hidden)
            }
            HStack {
                Button("やめる") { agent.reset() }
                Spacer()
                Text(runCount).foregroundStyle(.secondary)
                Button("実行する") { agent.run() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!agent.canRun)
            }
        }
    }

    private var runCount: String {
        switch agent.task {
        case .organize, .duplicates: return "移すのは \(agent.included.count)件"
        case .rename: return "名前を変えるのは \(agent.includedItems.count)件"
        case .extract: return "表に入れるのは \(agent.includedItems.count)件"
        case .summary: return "まとめに入れるのは \(agent.includedItems.count)件"
        case .records: return "表に入れるのは \(agent.includedItems.count)行"
        case .redact: return "塗るのは \(agent.includedItems.count)か所（\(Set(agent.includedItems.map(\.name)).count)件の写し）"
        }
    }

    /// 整理: 移し先ごとにまとめ、1件ずつ外せる
    @ViewBuilder private var moveList: some View {
        let groups = Dictionary(grouping: agent.moves.indices, by: { agent.moves[$0].folder })
        ForEach(groups.keys.sorted(), id: \.self) { name in
            Section {
                ForEach(groups[name] ?? [], id: \.self) { index in
                    Toggle(isOn: $agent.moves[index].include) {
                        Text(agent.moves[index].name).lineLimit(1).truncationMode(.middle)
                    }
                    .toggleStyle(.checkbox)
                }
            } header: {
                Label(name, systemImage: "folder").font(.callout.weight(.semibold))
            }
        }
    }

    /// 重複: 残す方ごとにまとめる
    @ViewBuilder private var duplicateList: some View {
        let groups = Dictionary(grouping: agent.moves.indices, by: { agent.moves[$0].keep ?? "" })
        ForEach(groups.keys.sorted(), id: \.self) { keep in
            Section {
                ForEach(groups[keep] ?? [], id: \.self) { index in
                    Toggle(isOn: $agent.moves[index].include) {
                        HStack(spacing: 6) {
                            Text(agent.moves[index].name).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                            Text(AgentModel.duplicateFolder).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            } header: {
                Label("残す: \(keep)", systemImage: "checkmark.seal").font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    /// 名前: 今の名前 → 新しい名前（直せる）
    @ViewBuilder private var renameList: some View {
        ForEach(agent.items.indices, id: \.self) { index in
            let item = agent.items[index]
            HStack(spacing: 8) {
                Toggle("", isOn: $agent.items[index].include).toggleStyle(.checkbox).labelsHidden()
                Text(item.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    .frame(width: 200, alignment: .leading)
                Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                TextField("新しい名前", text: $agent.items[index].text).textFieldStyle(.roundedBorder)
                let ext = (item.name as NSString).pathExtension
                if !ext.isEmpty { Text("." + ext).foregroundStyle(.secondary) }
            }
        }
    }

    /// 表: 1件1行（日付・相手・金額は直せる）
    @ViewBuilder private var extractList: some View {
        Section {
            ForEach(agent.items.indices, id: \.self) { index in
                HStack(spacing: 8) {
                    Toggle("", isOn: $agent.items[index].include).toggleStyle(.checkbox).labelsHidden()
                    Text(agent.items[index].name).lineLimit(1).truncationMode(.middle).frame(width: 150, alignment: .leading)
                    Text(agent.items[index].kind).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
                    TextField("日付", text: $agent.items[index].date).frame(width: 96)
                    TextField("相手", text: $agent.items[index].party)
                    TextField("金額", text: $agent.items[index].total).multilineTextAlignment(.trailing).frame(width: 80)
                }
                .textFieldStyle(.roundedBorder)
            }
        } header: {
            HStack(spacing: 8) {
                Text("").frame(width: 16)
                Text("ファイル").frame(width: 150, alignment: .leading)
                Text("種類").frame(width: 56, alignment: .leading)
                Text("日付").frame(width: 96, alignment: .leading)
                Text("相手")
                Spacer()
                Text("金額").frame(width: 80, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
        }
    }

    /// 記録: 1行ずつ（日付・項目・値・単位は直せる）
    @ViewBuilder private var recordList: some View {
        let groups = Dictionary(grouping: agent.items.indices, by: { agent.items[$0].name })
        ForEach(groups.keys.sorted(), id: \.self) { name in
            Section {
                ForEach(groups[name] ?? [], id: \.self) { index in
                    if agent.items[index].kind == "なし" {
                        Text(agent.items[index].text).foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) {
                            Toggle("", isOn: $agent.items[index].include).toggleStyle(.checkbox).labelsHidden()
                            TextField("日付", text: $agent.items[index].date).monospacedDigit().frame(width: 108)
                            TextField("項目", text: $agent.items[index].party)
                            TextField("値", text: $agent.items[index].total).multilineTextAlignment(.trailing).frame(width: 90)
                            TextField("単位", text: $agent.items[index].currency).frame(width: 64)
                            Text(agent.items[index].note).foregroundStyle(.secondary).lineLimit(1).frame(width: 90, alignment: .leading)
                        }
                        .textFieldStyle(.roundedBorder)
                    }
                }
            } header: {
                Label(name, systemImage: "doc").font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    /// 黒塗り: ファイルごとに、見つけた所（種類と文字）。外したものは塗らない
    @ViewBuilder private var redactList: some View {
        let groups = Dictionary(grouping: agent.items.indices, by: { agent.items[$0].name })
        ForEach(groups.keys.sorted(), id: \.self) { name in
            Section {
                ForEach(groups[name] ?? [], id: \.self) { index in
                    if agent.items[index].kind == "なし" {
                        Text(agent.items[index].text).foregroundStyle(.secondary)
                    } else {
                        Toggle(isOn: $agent.items[index].include) {
                            HStack(spacing: 8) {
                                Text(agent.items[index].kind)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                                    .frame(width: 70, alignment: .leading)
                                Text(agent.items[index].text).lineLimit(1).truncationMode(.middle)
                                Text("\(agent.items[index].line + 1)行目").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            } header: {
                Label(name, systemImage: "doc").font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    /// まとめ: ファイルごとの箇条書き
    @ViewBuilder private var summaryList: some View {
        ForEach(agent.items.indices, id: \.self) { index in
            Toggle(isOn: $agent.items[index].include) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(agent.items[index].name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(agent.items[index].text.isEmpty ? "（読めませんでした）" : agent.items[index].text)
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.checkbox)
            .padding(.vertical, 2)
        }
    }

    private var doneView: some View {
        let record = agent.last
        let created = record?.createdFiles?.first.map { URL(fileURLWithPath: $0) }
        let message: String
        switch record?.kind ?? .organize {
        case .organize, .duplicates: message = "\(record?.moved.count ?? 0)件を移しました。"
        case .rename: message = "\(record?.moved.count ?? 0)件の名前を変えました。"
        case .extract, .summary: message = "「\(created?.lastPathComponent ?? "")」を作りました。"
        case .records: message = (record?.createdFiles?.count ?? 0) > 1 ? "記録の表と推移の表を作りました。" : "「\(created?.lastPathComponent ?? "")」を作りました。"
        case .redact: message = "黒塗りの写しを\(record?.createdFiles?.count ?? 0)件作りました。元のファイルはそのままです。"
        }
        return VStack(alignment: .leading, spacing: 10) {
            Label(message, systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
            HStack {
                if let created {
                    Button("開く") { NSWorkspace.shared.open(created) }
                    Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([created]) }
                } else {
                    Button("Finder で開く") { if let folder = agent.folder { NSWorkspace.shared.open(folder) } }
                }
                Button("元に戻す") { agent.undo() }
            }
            Text(created == nil ? "気に入らなければ「元に戻す」で、全部を元の場所・元の名前に戻せます。" : "気に入らなければ「元に戻す」で、作ったファイルをゴミ箱へ移します。元のファイルには触っていません。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func lastRun(_ record: AgentRecord) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
            Text("前回の作業: \(Show.day(record.time)) \(Show.time(record.time))、\(record.label)（\(URL(fileURLWithPath: record.root).lastPathComponent)）")
                .foregroundStyle(.secondary)
            Button("元に戻す") { agent.undo() }
        }
        .font(.callout)
    }
}
