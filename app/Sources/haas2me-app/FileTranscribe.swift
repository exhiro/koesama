import AVFoundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers

// ファイルの文字起こし（0.12.0）: 音声や動画のファイルを、この Mac の中で文字にする。
// 1. AVFoundation で 16kHz・モノラルの PCM に変え、そのままエンジンの標準入力へ流す（2.0.0b10 から。前は一時ファイルの WAV）
// 2. エンジンを「transcribe-file - -」で別のプロセスとして動かす（音声認識 → 整え）。進み具合も結果も標準出力に1行の JSON で届く
//    平文の一時ファイル（音声・途中の文章・結果）を作らない。極めて機密な音声を扱う前提（2026-12-21 利用者）
// 3. できた文章を transcripts/ に残す。2.0.0b10 から封じて置く（<UUID>.kst。題名も中に入れ、ファイル名から元の名前が分からないように）
// 音声入力のエンジンとは別のプロセスなので、止める時は終わらせるだけ。音声入力の間は一時停止して、音声入力を待たせない。
// 外部の LLM は使わない（外部を選んでいても、手元の整えのモデルで整える）。話し手の聞き分けはしない。

enum AudioFileReader {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// url の音声（動画なら音声の部分）を、16kHz・モノラル・16bit の PCM にして少しずつ write に渡す。長さ（秒）を返す
    static func convert(_ url: URL, cancelled: () -> Bool, write: (Data) throws -> Void) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw Failure(message: "このファイルには音声がありません") }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        // 音声のトラックが複数あれば混ぜる
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        guard reader.canAdd(output) else { throw Failure(message: "この形式の音声は読めません") }
        reader.add(output)
        guard reader.startReading() else { throw Failure(message: "読めません: \(reader.error?.localizedDescription ?? "")") }
        var bytes = 0
        while let buffer = output.copyNextSampleBuffer() {
            if cancelled() {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var data = Data(count: length)
            data.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
            }
            try write(data)
            data.resetBytes(in: 0 ..< data.count)
            bytes += length
        }
        if reader.status == .failed { throw Failure(message: "読めません: \(reader.error?.localizedDescription ?? "")") }
        guard bytes > 0 else { throw Failure(message: "音声が空です") }
        return Double(bytes) / 32000
    }
}

/// 残した書き起こし（transcripts/<UUID>.kst、中身は封じた JSON）。一覧には開いた題名と日時を出す
struct Transcript: Identifiable, Hashable {
    let url: URL
    let name: String
    let date: Date
    var id: URL { url }

    /// 封じて置く中身
    struct Stored: Codable {
        var title: String
        var created: Date
        var markdown: String
    }

    static let ext = "kst"

    static func read(_ url: URL) -> Stored? {
        ChatVault.openFile(url).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
    }

    /// 封じて書く。鍵が無ければ false（平文では書かない）
    static func write(_ stored: Stored, to url: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(stored), let sealed = ChatVault.seal(data) else { return false }
        guard (try? sealed.write(to: url, options: .atomic)) != nil else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return true
    }
}

final class FileTranscriber: ObservableObject {
    enum Phase: Equatable { case idle, converting, running, done, failed }

    static let shared = FileTranscriber()

    @Published private(set) var phase = Phase.idle
    @Published private(set) var source = ""
    @Published private(set) var stage = ""
    @Published private(set) var done = 0
    @Published private(set) var total = 1
    @Published private(set) var latest = ""
    @Published private(set) var text = ""
    @Published private(set) var message = ""
    @Published private(set) var minutes = 0.0
    @Published private(set) var paused = false
    @Published private(set) var stoppedEarly = false
    /// 段落と、その始まりの時刻（秒）。Markdown に [00:12:34] で入れる（0.12.1）
    private var sections: [(start: Double, text: String)] = []
    @Published private(set) var polished = true
    @Published private(set) var startedAt = Date()
    @Published private(set) var saved: [Transcript] = []
    @Published var dropTargeted = false
    @Published var showing: Transcript?

    /// アプリが渡す: エンジンの置き場と、整えの段（設定の値）
    var places: Places?
    var tier: () -> String = { "auto" }
    var log: (String) -> Void = { _ in }

    private var process: Process?
    private var cancelled = false
    private var pauseCount = 0
    /// エンジンから届いた途中までの文章と、最後の結果（メモリの中だけに持つ）
    private var partial = ""
    private var result: [String: Any]?

    /// 確かめ用に差し替えられる（--storecheck）
    static var folderOverride: URL?
    static var folder: URL { folderOverride ?? Places.support.appendingPathComponent("transcripts", isDirectory: true) }
    static let fileTypes: [UTType] = [.audio, .movie, .audiovisualContent, .mpeg4Movie, .quickTimeMovie, .mp3, .wav, .aiff]

    var busy: Bool { phase == .converting || phase == .running }

    init() { reloadSaved() }

    func reloadSaved() {
        Self.sealOldTranscripts()
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        saved = files.filter { $0.pathExtension == Transcript.ext }.compactMap { url in
            Transcript.read(url).map { Transcript(url: url, name: $0.title, date: $0.created) }
        }
        .sorted { $0.date > $1.date }
    }

    /// 2.0.0b9 までの平文の Markdown（「日時 題名.md」）を封じて置き換える。封じた数を返す
    @discardableResult
    static func sealOldTranscripts() -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var count = 0
        for url in files where url.pathExtension == "md" {
            guard let markdown = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            let title = markdown.components(separatedBy: "\n").first.map { $0.hasPrefix("# ") ? String($0.dropFirst(2)) : "" }
                .flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
            let target = folder.appendingPathComponent(UUID().uuidString + "." + Transcript.ext)
            guard Transcript.write(Transcript.Stored(title: title, created: date, markdown: markdown), to: target) else { return count }
            try? FileManager.default.removeItem(at: url)
            count += 1
        }
        return count
    }

    // MARK: 始める・止める

    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.fileTypes
        panel.allowsMultipleSelection = false
        panel.message = "文字にする音声か動画のファイルを選んでください"
        if panel.runModal() == .OK, let url = panel.url { start(url) }
    }

    func start(_ url: URL) {
        guard !busy, let places else {
            if places == nil { fail("エンジンが見つかりません") }
            return
        }
        cancelled = false
        source = url.lastPathComponent
        text = ""
        latest = ""
        message = ""
        done = 0
        total = 1
        stage = "convert"
        stoppedEarly = false
        sections = []
        startedAt = Date()
        showing = nil
        phase = .converting
        partial = ""
        result = nil
        let process = Process()
        var arguments = ["-", "-", "--progress", "--tier", tier()]
        if !FileManager.default.fileExists(atPath: places.home.appendingPathComponent("vocab.txt").path) { arguments.append("--no-vocab") }
        else { arguments += ["--vocab", places.home.appendingPathComponent("vocab.txt").path] }
        EngineProcess.configure(process, places: places, command: "transcribe-file", arguments: arguments)
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        var buffer = Data()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                // 終わり: 届いた行をすべて渡してから終わりを知らせる（同じ main の順に並ぶ）
                handle.readabilityHandler = nil
                process.waitUntilExit()
                let status = process.terminationStatus
                DispatchQueue.main.async { self?.ended(status: status) }
                return
            }
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex ..< newline)
                buffer.removeSubrange(buffer.startIndex ... newline)
                guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                DispatchQueue.main.async { self?.received(object) }
            }
        }
        do {
            try process.run()
        } catch {
            return fail("エンジンを起動できません: \(error.localizedDescription)")
        }
        self.process = process
        if pauseCount > 0 { kill(process.processIdentifier, SIGSTOP); paused = true }
        log("ファイルの文字起こし: 変換を始める（エンジンへ直接流す）")
        let writer = input.fileHandleForWriting
        Task.detached { [weak self] in
            do {
                let seconds = try await AudioFileReader.convert(url, cancelled: { self?.cancelled ?? true }) { try writer.write(contentsOf: $0) }
                try? writer.close()
                await MainActor.run { self?.converted(seconds: seconds) }
            } catch {
                try? writer.close()
                let cancelled = error is CancellationError
                await MainActor.run {
                    guard let self, !self.cancelled else { return }
                    if !cancelled { self.message = error.localizedDescription }
                    self.process?.terminate()
                }
            }
        }
    }

    /// 音声を流し終えた: ここからはエンジンの読みと整え
    private func converted(seconds: Double) {
        guard !cancelled, process != nil else { return }
        minutes = seconds / 60
        phase = .running
        if stage == "convert" { stage = "load" }
        log(String(format: "ファイルの文字起こし: %.1f分の音声", minutes))
    }

    private func received(_ object: [String: Any]) {
        guard busy else { return }
        if (object["type"] as? String) == "result" { result = object; return }
        guard (object["type"] as? String) == "progress" else { return }
        partial = object["partial"] as? String ?? partial
        guard phase == .running else { return }
        stage = object["stage"] as? String ?? stage
        done = object["done"] as? Int ?? done
        total = max(object["total"] as? Int ?? total, 1)
        latest = object["latest"] as? String ?? latest
        polished = object["polish"] as? Bool ?? polished
    }

    private func ended(status: Int32) {
        process = nil
        paused = false
        if cancelled {
            // 止めた: そこまでの文章があれば残す（整え終えた所は整えた文、まだの所は認識のまま）
            if !partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                text = partial
                stoppedEarly = true
                phase = .done
                save()
                return cleanUp(keepPhase: true)
            }
            return cleanUp()
        }
        guard status == 0, let object = result, let text = object["text"] as? String else {
            return fail(message.isEmpty ? "書き起こせませんでした（エンジンが終了 \(status)）" : message)
        }
        self.text = text
        sections = Self.sections(object["paragraphs_detail"] as? [[String: Any]] ?? [])
        phase = .done
        log(String(format: "ファイルの文字起こし: できた（%.0f秒）", Date().timeIntervalSince(startedAt)))
        save()
        cleanUp(keepPhase: true)
    }

    func stop() {
        cancelled = true
        if let process {
            if paused { kill(process.processIdentifier, SIGCONT) }
            process.terminate()
        } else {
            cleanUp()
        }
        log("ファイルの文字起こし: 止めた")
    }

    private func fail(_ why: String) {
        message = why
        phase = .failed
        log("ファイルの文字起こし: \(why)")
        cleanUp(keepPhase: true)
    }

    private func cleanUp(keepPhase: Bool = false) {
        process = nil
        partial = ""
        result = nil
        paused = false
        if !keepPhase { phase = .idle }
    }

    /// 音声入力の間は止めておく（呼んだ数だけ再開を呼ぶ）
    func pause(_ on: Bool) {
        pauseCount = max(0, pauseCount + (on ? 1 : -1))
        guard let process, process.isRunning else { return }
        if pauseCount > 0, !paused {
            kill(process.processIdentifier, SIGSTOP)
            paused = true
        } else if pauseCount == 0, paused {
            kill(process.processIdentifier, SIGCONT)
            paused = false
        }
    }

    // MARK: 残す・書き出す

    /// エンジンの段落（まとまり）を、文の途中で切れていれば次と続けて、始まりの時刻つきの段落にする（エンジンの text と同じつなぎ方）
    static func sections(_ detail: [[String: Any]]) -> [(start: Double, text: String)] {
        let ends: Set<Character> = ["。", "？", "！", "?", "!", "」"]
        var result: [(start: Double, text: String)] = []
        var joinNext = false
        for item in detail {
            let text = (item["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if joinNext, !result.isEmpty {
                result[result.count - 1].text += text
            } else {
                result.append((item["start"] as? Double ?? 0, text))
            }
            joinNext = !(text.last.map(ends.contains) ?? true)
        }
        return result
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    /// Markdown の本文: 段落ごとに始まりの時刻（分かる時）
    private var markdownBody: String {
        guard !sections.isEmpty else { return text }
        return sections.map { "[\(Self.clock($0.start))] \($0.text)" }.joined(separator: "\n\n")
    }

    private func markdown(title: String) -> String {
        let minutesText = minutes > 0 ? String(format: "%.0f分", max(1, minutes.rounded())) : "—"
        return "# \(title)\n\n- 元のファイル: \(source)\n- 長さ: \(minutesText)\n- 書き起こした日時: \(Show.day(startedAt)) \(Show.time(startedAt))\n"
            + (polished ? "" : "- 整えのモデルが無いため、認識したままの文章\n")
            + (stoppedEarly ? "- 途中で止めたため、止めた所まで（整えの済んでいない所は認識したまま）\n" : "") + "\n" + markdownBody + "\n"
    }

    private func save() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let base = (source as NSString).deletingPathExtension.replacingOccurrences(of: "/", with: "-")
        let url = Self.folder.appendingPathComponent(UUID().uuidString + "." + Transcript.ext)
        if !Transcript.write(Transcript.Stored(title: base, created: startedAt, markdown: markdown(title: base)), to: url) {
            message = "残せませんでした（暗号化の鍵を読めません）。「書き出す…」で保存できます"
        }
        reloadSaved()
    }

    /// 表示中の文章（今の結果か、残したものを開いた時はその本文）
    var shownText: String {
        if let showing { return Self.body(of: showing) }
        return text
    }

    /// 残した Markdown から本文（見出しと箇条書きの後）を取り出す
    static func body(of transcript: Transcript) -> String {
        guard let all = Transcript.read(transcript.url)?.markdown else { return "" }
        let lines = all.components(separatedBy: "\n")
        guard let blank = lines.dropFirst(2).firstIndex(where: { $0.isEmpty }) else { return all }
        let body = lines[(blank + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        // 段落の頭の時刻（[00:12:34] ）は、表示とコピーでは外す
        return body.replacingOccurrences(of: #"(?m)^\[\d{2}:\d{2}:\d{2}\] "#, with: "", options: .regularExpression)
    }

    func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(shownText, forType: .string)
    }

    func export() {
        let panel = NSSavePanel()
        let base = showing?.name ?? (source as NSString).deletingPathExtension
        panel.nameFieldStringValue = base + ".txt"
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "md") ?? .plainText]
        panel.allowsOtherFileTypes = false
        panel.message = "拡張子を .md にすると Markdown（見出し付き）で書き出します"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let content: String
        if url.pathExtension.lowercased() == "md" {
            content = showing.flatMap { Transcript.read($0.url)?.markdown } ?? markdown(title: base)
        } else {
            content = shownText + "\n"
        }
        try? content.write(to: url, atomically: true, encoding: .utf8)
    }

    func delete(_ transcript: Transcript) {
        try? FileManager.default.removeItem(at: transcript.url)
        if showing == transcript { showing = nil }
        reloadSaved()
    }

    // MARK: 見積もり

    /// 残りの時間の見積もり（進んだ割合から。最初の数歩は出さない）
    var remaining: String? {
        guard phase == .running, done >= 3, total > done else { return nil }
        let elapsed = Date().timeIntervalSince(startedAt)
        let left = elapsed / Double(done) * Double(total - done)
        return left < 60 ? "あと1分ほど" : "あと約\(Int((left / 60).rounded()))分"
    }

    var stageTitle: String {
        switch phase {
        case .converting: return "音声を取り出しています"
        case .running:
            if paused { return "音声入力の間は一時停止中" }
            switch stage {
            case "load": return "モデルを読み込んでいます"
            case "read": return "文字にしています"
            case "polish": return "文章を整えています"
            default: return "仕上げています"
            }
        default: return ""
        }
    }
}

// MARK: - 画面

struct FileTranscribePage: View {
    @ObservedObject var job = FileTranscriber.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch job.phase {
                case .idle, .failed: dropZone
                case .converting, .running: progressCard
                case .done: EmptyView()
                }
                if job.phase == .failed {
                    Label(job.message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                if job.phase == .done || job.showing != nil { resultCard }
                if job.phase == .done { Button("別のファイルを文字にする…") { job.choose() } }
                if !job.saved.isEmpty { savedList }
                notes
            }
            .padding(.horizontal, 24).padding(.bottom, 24)
        }
        .onAppear { job.reloadSaved() }
    }

    private var dropZone: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform.and.magnifyingglass")
                .font(.system(size: 30, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(DashColor.hero))
            Text("音声か動画のファイルをここへドロップ").font(.title3.weight(.semibold))
            Text("m4a・mp3・wav・mp4・mov など。話し手の聞き分けはしません").font(.callout).foregroundStyle(.secondary)
            Button("ファイルを選ぶ…") { job.choose() }.buttonStyle(.borderedProminent).controlSize(.large)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 34)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [7, 6]))
                .foregroundStyle(job.dropTargeted ? DashColor.heat : Color.secondary.opacity(0.4))
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(job.dropTargeted ? DashColor.heat.opacity(0.08) : Color.clear))
        )
        .onDrop(of: [.fileURL], isTargeted: $job.dropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { job.start(url) } }
            }
            return true
        }
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(job.source, systemImage: "doc.richtext").font(.headline).lineLimit(1)
                Spacer()
                Button(role: .destructive) { job.stop() } label: { Label("止める", systemImage: "stop.fill") }
            }
            if job.phase == .running && job.stage != "load" {
                ProgressView(value: Double(job.done), total: Double(job.total)).tint(DashColor.heat)
            } else {
                ProgressView().progressViewStyle(.linear).tint(DashColor.heat)
            }
            HStack {
                Text(job.stageTitle).foregroundStyle(job.paused ? DashColor.orange : .secondary)
                Spacer()
                if let remaining = job.remaining { Text(remaining).foregroundStyle(.secondary).monospacedDigit() }
                if job.minutes > 0 { Text(String(format: "音声 %.0f分", max(1, job.minutes.rounded()))).foregroundStyle(.secondary) }
            }
            .font(.callout)
            if !job.latest.isEmpty {
                Text(job.latest).font(.callout).lineLimit(3).foregroundStyle(.primary.opacity(0.8))
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
            }
        }
        .padding(16)
        .background(CardBackground())
    }

    private var resultCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(job.showing?.name ?? job.source, systemImage: "checkmark.seal.fill").font(.headline).lineLimit(1)
                    .foregroundStyle(job.showing == nil ? DashColor.green : .primary)
                Spacer()
                Button { job.copy() } label: { Label("コピー", systemImage: "doc.on.doc") }
                Button { job.export() } label: { Label("書き出す…", systemImage: "square.and.arrow.up") }
                if job.showing != nil { Button("閉じる") { job.showing = nil } }
            }
            if job.showing == nil && job.stoppedEarly {
                Text("途中で止めたため、止めた所までの文章です（整えの済んでいない所は、認識したまま）").font(.callout).foregroundStyle(DashColor.orange)
            }
            if job.showing == nil && !job.polished {
                Text("整えのモデルが無いため、認識したままの文章です（句読点なし）").font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                Text(job.shownText).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .frame(height: 300)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
            Text("\(job.shownText.filter { !$0.isWhitespace }.count)字").font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .background(CardBackground())
    }

    private var savedList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("残した書き起こし", systemImage: "tray.full").font(.headline)
                Spacer()
            }
            ForEach(job.saved.prefix(20)) { item in
                HStack {
                    Image(systemName: "doc.text").foregroundStyle(.secondary)
                    Button(item.name) { job.showing = item }.buttonStyle(.link).lineLimit(1)
                    Spacer()
                    Button { job.delete(item) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("消す")
                }
                .font(.callout)
            }
        }
        .padding(16)
        .background(CardBackground())
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("すべてこの Mac の中で処理します。外部の LLM を選んでいても、ファイルの文字起こしには使いません。")
            Text("目安: 1時間の音声で約4分（整えのモデル Gemma 4 12B、M5 Max の Mac で測定）。音声入力をしている間は一時停止します。")
            Text("文字起こしの間は、音声認識と整えのモデルをもう1組読み込むため、メモリを多く使います（12B で約9GB）。")
            Text("書き起こしはこの Mac に残ります。ファイルにしたい時は「書き出す…」で選んだ場所に書き出します。")
        }
        .font(.footnote).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}
