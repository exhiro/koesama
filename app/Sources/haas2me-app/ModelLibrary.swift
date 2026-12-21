import AppKit
import CryptoKit
import Foundation
import SwiftUI

/// モデルの置き場の管理: 取得、大きさの表示、削除。
/// - どのモデルも（日本語の認識モデル Haas も、0.7.0 から）、利用者がボタンを押した時だけ、決まった取得元・決まった版から取る。
///   取った中身は SHA-256 で確かめ、違えば捨てる。置き場は ~/Library/Application Support/KoeSama/models/
struct ModelFile {
    let path: String
    let size: Int64
    let sha256: String
    init(_ path: String, _ size: Int64, _ sha256: String) {
        self.path = path
        self.size = size
        self.sha256 = sha256
    }
}

struct ModelSpec: Identifiable {
    /// models/ からの置き場（例 llm/gemma-4-e4b-it-4bit）
    let id: String
    let name: String
    let role: String
    let license: String
    /// 取得元（Hugging Face のリポジトリと、固定した版）。nil は同梱
    let repo: String?
    let revision: String?
    let files: [ModelFile]
    /// 整えの段階（ume / take / matsu）。整え用でなければ nil
    let tier: String?
    /// 動かす時に使うメモリの目安
    let memory: String

    var size: Int64 { files.reduce(0) { $0 + $1.size } }
    var source: String { repo.map { "huggingface.co/\($0)" } ?? "アプリに同梱" }
    var shortRevision: String { String((revision ?? "").prefix(7)) }
}

enum ModelCatalog {
    /// 日本語の音声認識（必須）。公式の .nemo から手元で変換し、Hugging Face に公開したもの（2026-12-15。README の開発メモ）。
    /// アプリには入れず、初めての起動で取得する。取得が終わるまで音声入力はできない
    static let japanese = ModelSpec(
        id: "Haas-ja-v1.0-mlx", name: "Haas-ja-v1.0", role: "日本語の音声認識（必須）", license: "Apache-2.0 · Third Intelligence",
        repo: "exhiro/Haas-ja-v1.0-mlx", revision: "2ccbac1af332312f91c567c0db23173ca0608fdb",
        files: [
            .init("config.json", 640, "907721ac7efa8454a35ae492314e6de5fa8e9722d42b783963ae293d8f41f11b"),
            .init("model.safetensors", 1_231_827_296, "b69412e9b545b7f9b061802d013c735c80d524c9bb5f7e0c6c65a485d1deae80"),
            .init("tokenizer.model", 279711, "9bd7bcdff62e43200001cd4c258d22e475b7b3b1e0f64f8be8e6e046f402f38c"),
            .init("LICENSE", 11358, "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"),
            .init("NOTICE", 1011, "47ee2dde5170b77f98522572808a705ecadd1afe40e9880ed7abb35452423fb1"),
        ], tier: nil, memory: "約1.5GB")

    /// 取得して使うモデル全部（日本語が先頭）
    static var all: [ModelSpec] { [japanese] + downloadable }

    /// 版と中身の SHA-256 は 2026-12-14 に確かめた（開発機に置いていたものと一致）
    static let downloadable: [ModelSpec] = [
        ModelSpec(
            id: "llm/gemma-4-e2b-it-4bit", name: "Gemma 4 E2B（軽い）", role: "整えと翻訳", license: "Apache-2.0 · Google",
            repo: "mlx-community/gemma-4-e2b-it-4bit", revision: "238767527555cb75a05732a84dff5d6ba0dd6809",
            files: [
                .init("chat_template.jinja", 17336, "2f1b4d75d067bae3fe44e676721c7f077d243bc007156cb9c2f8b5836613d082"),
                .init("config.json", 6395, "6397cb6eca41b911d1dcab74e17941351057bd759284052a2331918ff6f9246c"),
                .init("generation_config.json", 208, "d4226bbe3117d2d253ba4609720ba82c6c4ce4627a9a6ae05387c78983ac03de"),
                .init("model.safetensors", 3_550_670_554, "038e39a37a7667373d2c3991375446b10c96ae1d717a68674870343db376b76e"),
                .init("model.safetensors.index.json", 218323, "edb157dbf495e23f37377af4a628a9ad13c4ee7937f93ccb36ec9e9a19940f16"),
                .init("processor_config.json", 1316, "de3e580aebdc98272d4c4547daffe6525fcbae18a83a0e0bcf0d7444d4ee6f37"),
                .init("tokenizer.json", 32_169_626, "cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f"),
                .init("tokenizer_config.json", 2740, "080d9e1aff284e2f6043889cd05367966f7c7b80e025fbc0b06745e218158656"),
            ], tier: "ume", memory: "約3GB"),
        ModelSpec(
            id: "llm/gemma-4-e4b-it-4bit", name: "Gemma 4 E4B（標準）", role: "整えと翻訳", license: "Apache-2.0 · Google",
            repo: "mlx-community/gemma-4-e4b-it-4bit", revision: "475b9088d29754a3379866cf5aeb6b41acd313c2",
            files: [
                .init("chat_template.jinja", 17336, "2f1b4d75d067bae3fe44e676721c7f077d243bc007156cb9c2f8b5836613d082"),
                .init("config.json", 6628, "780ccb3a514a5f1ced161d383f948fc22eca9b84b752ca19494f625bd9bad7a6"),
                .init("generation_config.json", 208, "d4226bbe3117d2d253ba4609720ba82c6c4ce4627a9a6ae05387c78983ac03de"),
                .init("model.safetensors", 5_146_800_534, "932b8271fc3fe65adcc78b96c10c6268bbfb13e8f67d1358727c0d6ee97e1eff"),
                .init("model.safetensors.index.json", 240961, "f8accac59ee7efe87e0c298c854610b262c3cadd477407503147c71209ff0093"),
                .init("processor_config.json", 1316, "de3e580aebdc98272d4c4547daffe6525fcbae18a83a0e0bcf0d7444d4ee6f37"),
                .init("tokenizer.json", 32_169_626, "cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f"),
                .init("tokenizer_config.json", 2740, "080d9e1aff284e2f6043889cd05367966f7c7b80e025fbc0b06745e218158656"),
            ], tier: "take", memory: "約4.5GB"),
        ModelSpec(
            id: "llm/gemma-4-12B-it-4bit", name: "Gemma 4 12B（高品質）", role: "整えと翻訳", license: "Apache-2.0 · Google",
            repo: "mlx-community/gemma-4-12B-it-4bit", revision: "73bcf09092aa277861d5a191b989b666f7f32e8f",
            files: [
                .init("chat_template.jinja", 17466, "36e3a42e5cf14cd0020e72d92e1fdd9970f59b82170e421f0cbe1bb42bead3f0"),
                .init("config.json", 5415, "fbc1c1cb48ed86ec98482b2d41f5a03d3991aba74b7c29a93d430761e6518a38"),
                .init("generation_config.json", 260, "a8349d9bd64cc5841297fcb5002f0fdc4749c473c8f1b10ea337f9ce4ee7014e"),
                .init("model-00001-of-00002.safetensors", 5_351_756_584, "0d58feed0c98a69c07317b4481aeae5ab2785f12a496ea96ab24c4842808de78"),
                .init("model-00002-of-00002.safetensors", 1_389_282_927, "5b00a1bcb596ce6e827b4cdea6ecf2a0f35bb01306eb87c1ea4b3bcde36c7755"),
                .init("model.safetensors.index.json", 135329, "9ac99e7a6cf3e4d40eb8df01644fe9c04036ace94f3389df35db9d9449758516"),
                .init("processor_config.json", 868, "016a1db9c4f41ea0c61919c46855ea5e7c45c6e4ae4bfbedfb5b6bed79a2fe92"),
                .init("tokenizer.json", 32_169_626, "cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f"),
                .init("tokenizer_config.json", 2719, "fc1384a911d2c9860ac07bc3ceafff20bff26695991744b7dbe5e1e4522bfa57"),
            ], tier: "matsu", memory: "約7GB"),
        ModelSpec(
            id: "parakeet-tdt-0.6b-v2-mlx", name: "Parakeet TDT 0.6B v2", role: "英語の音声認識（録音中に E）",
            license: "CC-BY-4.0 · NVIDIA",
            repo: "mlx-community/parakeet-tdt-0.6b-v2", revision: "8ae155301e23d820d82aa60d24817c900e69e487",
            files: [
                .init("config.json", 36176, "9bd323e60afe2615c983a5d9fc3a2c0470df2a03edf90c0f861bd59509d07264"),
                .init("model.safetensors", 2_471_559_904, "b958c37a6baa6874a279108755c8f2818e27bf647d72d54800a234a421341dfe"),
                .init("tokenizer.model", 251396, "5a3a82c48998709f9bc9f5db2924d99a899d20bf82550ca52272da7c7557b0a0"),
                .init("tokenizer.vocab", 10393, "dbe7ec6bd066c4526080940e1614e6582b9161515e856c2c39a1d49267c88cbc"),
                .init("vocab.txt", 5066, "70b25deed256d79365a3c290d6191c31cc2315d952faf18d5c3a334f46e4866e"),
            ], tier: nil, memory: "約2.6GB"),
    ]

    /// この Mac のメモリに合う整えのモデル（エンジンの tier_for_this_mac と同じ境目）
    static var recommended: ModelSpec {
        downloadable.first { $0.tier == SettingsModel.autoTier }!
    }
    static var memoryGB: Int { Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded()) }
}

final class ModelLibrary: ObservableObject {
    let places: Places
    /// 取得中のモデルと、その進み具合（0〜1）。0.18.2 から、いくつでも同時に取得できる
    @Published private(set) var active: [String: Double] = [:]
    /// 今の一続きの取得で始めたモデルと進み具合（済んだものは 1）。全体の割合を出すため。全部済んでから次に始めた時に空にする
    @Published private(set) var batch: [String: Double] = [:]
    /// 取得中のモデル（1つだけ見せる所向け。音声認識を先に）
    var downloading: String? { active[ModelCatalog.japanese.id] != nil ? ModelCatalog.japanese.id : active.keys.sorted().first }
    /// downloading の進み具合
    var progress: Double { downloading.flatMap { active[$0] } ?? 0 }
    var isBusy: Bool { !active.isEmpty }
    func isDownloading(_ id: String) -> Bool { active[id] != nil }
    func progress(of id: String) -> Double { active[id] ?? 0 }
    /// 一続きの取得の、全体の大きさと進み具合（大きさで重みづけ）
    var batchSize: Int64 { batch.keys.reduce(Int64(0)) { sum, id in sum + (ModelCatalog.all.first { m in m.id == id }?.size ?? 0) } }
    var batchProgress: Double {
        let total = Double(max(batchSize, 1))
        return batch.reduce(0.0) { sum, item in
            sum + item.value * Double(ModelCatalog.all.first { $0.id == item.key }?.size ?? 0)
        } / total
    }
    @Published var message = ""
    @Published private(set) var usage: [String: Int64] = [:]
    @Published private(set) var dataUsage: Int64 = 0
    @Published private(set) var freeSpace: Int64 = 0
    /// 初回の案内（整えのモデルが1つも無い時に出す）
    @Published var showGuide = false
    @Published var confirmUninstall = false
    /// モデルが増えた・減った時（取得・削除・手で置いた時。refresh で気づく。エンジンに読み直させる）
    var onChange: () -> Void = {}
    var onUninstall: () -> Void = {}

    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var cancelledIDs: Set<String> = []
    private let lock = NSLock()
    /// 前に数えた時に、そろっていたモデル（手で置かれたモデルに気づくため）
    private var installedIDs: Set<String>?

    init(places: Places) {
        self.places = places
        refresh()
    }

    static let guideKey = "modelGuideDone"

    /// 日本語の音声認識モデルがそろっているか（無ければエンジンを起動しない）
    var hasJapanese: Bool { isInstalled(ModelCatalog.japanese) }

    var hasAnyLLM: Bool { ModelCatalog.downloadable.contains { $0.tier != nil && isInstalled($0) } }

    func folder(_ spec: ModelSpec) -> URL {
        spec.repo == nil ? places.modelFolder(spec.id) : places.models.appendingPathComponent(spec.id, isDirectory: true)
    }

    func isInstalled(_ spec: ModelSpec) -> Bool {
        let fm = FileManager.default
        if spec.repo == nil { return fm.fileExists(atPath: folder(spec).appendingPathComponent("model.safetensors").path) }
        return spec.files.allSatisfy { file in
            let path = folder(spec).appendingPathComponent(file.path).path
            return (try? fm.attributesOfItem(atPath: path)[.size] as? Int64) == file.size
        }
    }

    /// 大きさを数え直す（画面を開いた時と、取得・削除の後）
    func refresh() {
        let places = places
        DispatchQueue.global(qos: .utility).async {
            var usage: [String: Int64] = [:]
            for spec in ModelCatalog.all {
                let url = spec.repo == nil
                    ? places.modelFolder(spec.id) : places.models.appendingPathComponent(spec.id, isDirectory: true)
                usage[spec.id] = Self.size(of: url)
            }
            let total = Self.size(of: places.home)
            let free = (try? places.home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? 0
            DispatchQueue.main.async {
                self.usage = usage
                self.dataUsage = total
                self.freeSpace = free
                // 手で置かれた（または手で消された）モデルがあれば、エンジンに読み直させる
                let now = Set(ModelCatalog.all.filter { self.isInstalled($0) }.map(\.id))
                // モデルが増えた・減ったら知らせる（取得したモデルは、そろってから置き場へ移すので、途中で数えても増えない）。
                // 0.18.2 から同時に取得するので、取得の途中でも知らせる（音声認識が先に済めば、整えの取得中にエンジンを起動する）
                if let before = self.installedIDs, before != now { self.onChange() }
                self.installedIDs = now
            }
        }
    }

    static func size(of url: URL) -> Int64 {
        guard let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in items {
            total += Int64((try? item.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    static func text(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: 取得

    func download(_ spec: ModelSpec) {
        guard active[spec.id] == nil, let repo = spec.repo, let revision = spec.revision else { return }
        // 空きが足りなければ始めない（同時に取得中の分と、途中で一杯にならないよう 1GB の余裕を見る）
        let others = active.keys.reduce(Int64(0)) { sum, id in sum + (ModelCatalog.all.first { m in m.id == id }?.size ?? 0) }
        let need = spec.size + others + 1_000_000_000
        refreshFreeSpaceNow()
        if freeSpace > 0 && freeSpace < need {
            message = "空き容量が足りません（\(Self.text(spec.size)) 要ります。空きは \(Self.text(freeSpace))）"
            return
        }
        if active.isEmpty { batch = [:] }
        active[spec.id] = 0
        batch[spec.id] = 0
        lock.lock(); cancelledIDs.remove(spec.id); lock.unlock()
        message = ""
        let partial = places.models.appendingPathComponent(".partial", isDirectory: true).appendingPathComponent(spec.id, isDirectory: true)
        let target = folder(spec)
        Places.makePrivateFolder(places.models)
        Task.detached { [weak self] in
            guard let self else { return }
            do {
                try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
                var done: Int64 = 0
                for file in spec.files {
                    let destination = partial.appendingPathComponent(file.path)
                    // 途中までで止めた分は、中身が正しければ使い直す
                    if (try? Self.sha256(of: destination)) != file.sha256 {
                        try? FileManager.default.removeItem(at: destination)
                        let url = URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(file.path)")!
                        let downloaded = try await self.fetch(url, id: spec.id) { written in
                            let fraction = Double(done + written) / Double(max(spec.size, 1))
                            DispatchQueue.main.async { self.setProgress(spec.id, fraction) }
                        }
                        guard try Self.sha256(of: downloaded) == file.sha256 else {
                            try? FileManager.default.removeItem(at: downloaded)
                            throw DownloadError.mismatch(file.path)
                        }
                        try FileManager.default.moveItem(at: downloaded, to: destination)
                    }
                    done += file.size
                    let fraction = Double(done) / Double(max(spec.size, 1))
                    DispatchQueue.main.async { self.setProgress(spec.id, fraction) }
                }
                // そろってから、置き場へ移す（途中で止めても、半端なモデルを読まない）
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: partial, to: target)
                // 途中の置き場は、空になった時だけ消す（同時に取得中のモデルの途中の分があるため）
                let partials = self.places.models.appendingPathComponent(".partial")
                if (try? FileManager.default.contentsOfDirectory(atPath: partials.path))?.isEmpty == true {
                    try? FileManager.default.removeItem(at: partials)
                }
                DispatchQueue.main.async {
                    self.active[spec.id] = nil
                    self.batch[spec.id] = 1
                    self.message = "\(spec.name) を取得しました"
                    self.refresh()  // 数え直しで、増えたモデルに気づいてエンジンに読み直させる
                }
            } catch {
                self.lock.lock(); let wasCancelled = self.cancelledIDs.contains(spec.id); self.lock.unlock()
                let text = wasCancelled
                    ? "取得をやめました（途中までの分は、次に取得する時に使います）"
                    : "取得できません: \(Self.describe(error))。ネットにつながらない時は、別の機器で取って手で置けます（使い方の「モデルを手で置く」）"
                DispatchQueue.main.async {
                    self.active[spec.id] = nil
                    self.batch[spec.id] = nil
                    self.message = text
                    self.refresh()
                }
            }
        }
    }

    /// 見た目の確認用（--warmupcheck）: 取得中の形にする
    func previewDownloading(_ ids: [String], progress: [Double]) {
        active = Dictionary(uniqueKeysWithValues: zip(ids, progress).filter { $0.1 < 1 })
        batch = Dictionary(uniqueKeysWithValues: zip(ids, progress).map { ($0.0, $0.1) })
    }

    private func setProgress(_ id: String, _ value: Double) {
        guard active[id] != nil else { return }
        active[id] = value
        batch[id] = value
    }

    /// 取得中のものを全部やめる
    func cancel() {
        lock.lock()
        cancelledIDs.formUnion(active.keys)
        let running = Array(tasks.values)
        lock.unlock()
        running.forEach { $0.cancel() }
    }

    /// 途中までの分を消す
    func discardPartial() {
        try? FileManager.default.removeItem(at: places.models.appendingPathComponent(".partial"))
        refresh()
    }

    func delete(_ spec: ModelSpec) {
        guard spec.repo != nil, spec.id != ModelCatalog.japanese.id, active[spec.id] == nil else { return }
        try? FileManager.default.removeItem(at: folder(spec))
        message = "\(spec.name) を消しました"
        refresh()  // 数え直しで、減ったモデルに気づいてエンジンに読み直させる
    }

    private func refreshFreeSpaceNow() {
        freeSpace = (try? places.home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
    }

    enum DownloadError: Error {
        case mismatch(String)
        case status(Int)
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case DownloadError.mismatch(let path): return "\(path) の中身が、決めた版と違います（捨てました）"
        case DownloadError.status(let code): return "サーバーの返事が \(code) でした"
        default: return error.localizedDescription
        }
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 1つのファイルを取る。written には、そのファイルで受け取った量を渡す
    private func fetch(_ url: URL, id: String, written: @escaping (Int64) -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let delegate = DownloadDelegate(written: written) { result in continuation.resume(with: result) }
            // 取得には、クッキーやキャッシュを残さない設定を使う
            let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
            let task = session.downloadTask(with: url)
            lock.lock()
            tasks[id] = task
            let cancelled = cancelledIDs.contains(id)
            lock.unlock()
            if cancelled { task.cancel() }
            task.resume()
            session.finishTasksAndInvalidate()
        }
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let written: (Int64) -> Void
    let finish: (Result<URL, Error>) -> Void
    private var finished = false

    init(written: @escaping (Int64) -> Void, finish: @escaping (Result<URL, Error>) -> Void) {
        self.written = written
        self.finish = finish
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        written(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // ここを抜けると一時ファイルが消されるので、その前に移す
        if let status = (downloadTask.response as? HTTPURLResponse)?.statusCode, status != 200 {
            complete(.failure(ModelLibrary.DownloadError.status(status)))
            return
        }
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent("koesama-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: keep)
            complete(.success(keep))
        } catch {
            complete(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { complete(.failure(error)) }
    }

    private func complete(_ result: Result<URL, Error>) {
        guard !finished else { return }
        finished = true
        finish(result)
    }
}

// MARK: 画面

struct LibraryTab: View {
    @ObservedObject var library: ModelLibrary

    var body: some View {
        Form {
            if library.showGuide { guide }
            Section {
                row(ModelCatalog.japanese)
            } header: {
                Text("音声認識（必須）")
            } footer: {
                footnote("音声入力に使うモデルです。取得が終わるまで、音声入力はできません。公式の重みから変換して公開したものを、決まった版で取り、中身を確かめてから使います。")
            }
            Section {
                ForEach(ModelCatalog.downloadable) { row($0) }
            } header: {
                Text("取得して使うモデル")
            } footer: {
                footnote("取得ボタンを押した時だけ、表示した取得元に、決まった版を取りに行きます。日本語の音声認識モデルの取得中は、ほかのモデルの取得を待ちます。取った中身は確かめてから使い、音声や文字は送りません。整えのモデルが無くても、音声入力はできます（句読点の整えと指示が使えないだけです）。")
            }
            if !library.message.isEmpty {
                Section { Text(library.message).font(.callout) }
            }
            storage
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .padding(.horizontal, 4)
        .onAppear { library.refresh() }
        .alert("KoeSama を Mac から取り除きますか？", isPresented: $library.confirmUninstall) {
            Button("取り除く", role: .destructive) { library.onUninstall() }
            Button("やめる", role: .cancel) {}
        } message: {
            Text("取得したモデル、単語帳と指示、覚えた言葉、録音の記録、ログ、設定、キーチェーンの API キー、ログイン時の起動を消し、アプリをゴミ箱に入れて終了します。元に戻せません。")
        }
    }

    private var guide: some View {
        let spec = ModelCatalog.recommended
        return Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("整えのモデルを選びましょう", systemImage: "sparkles").font(.headline)
                Text("この Mac のメモリは \(ModelCatalog.memoryGB)GB です。おすすめは「\(spec.name)」（\(ModelLibrary.text(spec.size))、動かす時のメモリ \(spec.memory)）。話した文章に句読点を付け、誤変換を直し、「英語にして」などの指示を実行します。")
                    .fixedSize(horizontal: false, vertical: true)
                Text("取得元: \(spec.source)（版 \(spec.shortRevision)）").font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Button("取得する") {
                        library.download(spec)
                        finishGuide()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(library.isBusy)
                    Button("あとで") { finishGuide() }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func finishGuide() {
        library.showGuide = false
        UserDefaults.standard.set(true, forKey: ModelLibrary.guideKey)
    }

    private var storage: some View {
        Section {
            LabeledContent("置き場所") {
                Text(library.places.home.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.footnote.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            }
            LabeledContent("使っている容量", value: ModelLibrary.text(library.dataUsage))
            LabeledContent("Mac の空き容量", value: ModelLibrary.text(library.freeSpace))
            HStack {
                Button("Finder で開く") { NSWorkspace.shared.activateFileViewerSelecting([library.places.home]) }
                if FileManager.default.fileExists(atPath: library.places.models.appendingPathComponent(".partial").path),
                    !library.isBusy
                {
                    Button("途中まで取得した分を消す") { library.discardPartial() }
                }
            }
            HStack {
                Button("KoeSama を Mac から取り除く…", role: .destructive) { library.confirmUninstall = true }
                    .disabled(library.places.kind != .bundled || library.isBusy)
            }
        } header: {
            Text("この Mac に置いているもの")
        } footer: {
            footnote(library.places.kind == .bundled
                ? "アプリだけをゴミ箱に入れると、ここに置いたモデルとデータは残ります。使わなくなった時は、上のボタンで取り除いてください。"
                : "開発用のビルドです。データはプロジェクトのフォルダにあるので、「取り除く」は使えません。")
        }
    }

    private func row(_ spec: ModelSpec) -> some View {
        let installed = library.isInstalled(spec)
        let busy = library.isDownloading(spec.id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(spec.name)
                        if spec.tier != nil && spec.tier == SettingsModel.autoTier {
                            Text("この Mac におすすめ").font(.caption).foregroundStyle(.secondary)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Capsule().stroke(Color.secondary.opacity(0.5)))
                        }
                    }
                    Text("\(spec.role) · メモリ \(spec.memory) · \(spec.license)").font(.footnote).foregroundStyle(.secondary)
                    if spec.repo != nil {
                        Text("取得元: \(spec.source)（版 \(spec.shortRevision)）").font(.caption).foregroundStyle(.tertiary)
                            .textSelection(.enabled)
                    }
                }
                Spacer()
                if spec.repo == nil {
                    Text(installed ? ModelLibrary.text(library.usage[spec.id] ?? 0) : "見つかりません")
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                } else if busy {
                    Button("やめる") { library.cancel() }
                } else if installed {
                    Text(ModelLibrary.text(library.usage[spec.id] ?? spec.size)).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    if spec.id != ModelCatalog.japanese.id {  // 音声認識のモデルは消させない（消すと音声入力ができなくなる）
                        Button("削除", role: .destructive) { library.delete(spec) }
                    }
                } else {
                    Text(ModelLibrary.text(spec.size)).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    Button("取得") { library.download(spec) }.disabled(library.isDownloading(spec.id))
                }
            }
            if busy {
                ProgressView(value: library.progress(of: spec.id)) {
                    Text("取得中 \(Int(library.progress(of: spec.id) * 100))%").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func footnote(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: 取り除く

enum Uninstaller {
    /// 配る形のときだけ使う（開発の形ではデータがプロジェクトのフォルダにあるので、消さない）
    /// 消すファイルとフォルダ（場所は決め打ちで、利用者の他のファイルには触れない）
    static func targets(id: String) -> [URL] {
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
        return [
            Places.support,
            Places.legacyLogFile,
            library.appendingPathComponent("Caches/\(id)"),
            library.appendingPathComponent("HTTPStorages/\(id)"),
            library.appendingPathComponent("Saved Application State/\(id).savedState"),
            library.appendingPathComponent("Preferences/\(id).plist"),
        ]
    }

    static func run(places: Places) {
        guard places.kind == .bundled, let id = Bundle.main.bundleIdentifier else { return }
        let fm = FileManager.default
        Keychain.deleteAll()
        ChatVault.deleteKey()  // 保存の鍵（チャット・履歴・録音などを封じる鍵）。iCloud Drive の会話は残る（回復キーがあれば別の Mac で開ける）
        SettingsModel.unregisterLoginItem()
        UserDefaults.standard.removePersistentDomain(forName: id)
        UserDefaults.standard.synchronize()
        for url in targets(id: id) { try? fm.removeItem(at: url) }
        // マイクとアクセシビリティの許可の記録も消す（できなければ、システム設定に名前が残るだけ）
        let reset = Process()
        reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        reset.arguments = ["reset", "All", id]
        try? reset.run()
        reset.waitUntilExit()
        NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, _ in
            exit(0)  // terminate を通すと、終わり際に設定を書き戻すことがあるので、そのまま終わる
        }
    }
}
