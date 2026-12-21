import AVFoundation
import AppKit
import Foundation

// 会議・面談の録音と文字起こし（2.0.0b11、1段目。設計は docs/dev/meeting-recording.md）。
// - 自分（マイク）と相手（この Mac から出る音）を別のトラックで録る。話者は「自分／相手」
// - 音声は約5秒ごとに封じて .ksa に書き足す（10分ごとにファイルを分ける）。平文の音声はディスクに書かない
// - 文字起こしは録音しながら、静かな所で約30秒ずつ区切ってエンジン（transcribe-stream）へパイプで渡す
// - session.kss（封じた JSON）に題名・時刻・文字起こしを置く。終わりの印が無いものは「途中で止まった録音」
// - 音声は日数を選んで消す（既定30日）。文字起こしは残す。置き場はこの Mac だけ

struct MeetingSegment: Codable, Equatable, Identifiable {
    var track: Int  // 0 = 自分、1 = 相手
    var start: Double  // 録音の頭からの秒
    var text: String
    var id: String { "\(track)-\(start)" }
    var speaker: String { track == 0 ? "自分" : "相手" }
}

struct MeetingSession: Codable, Equatable, Identifiable {
    var id = UUID()
    var title: String
    var started = Date()
    var ended: Date?
    var seconds: Double = 0
    var segments: [MeetingSegment] = []
    var audioDeleted = false
    var summary: String?

    var interrupted: Bool { ended == nil }
}

enum MeetingStore {
    static var folderOverride: URL?
    static var folder: URL { folderOverride ?? Places.support.appendingPathComponent("recordings", isDirectory: true) }
    static let sessionFile = "session.kss"
    /// 1つのファイルに入れる長さ（10分）
    static let fileSeconds = 600

    static func directory(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString, isDirectory: true) }

    static func audioURL(_ id: UUID, track: Int, index: Int) -> URL {
        directory(id).appendingPathComponent(String(format: "%@-%03d.ksa", track == 0 ? "mic" : "sys", index))
    }

    static func audioFiles(_ id: UUID, track: Int) -> [URL] {
        let prefix = track == 0 ? "mic-" : "sys-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory(id).path)) ?? []
        return names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".ksa") }.sorted().map { directory(id).appendingPathComponent($0) }
    }

    @discardableResult
    static func save(_ session: MeetingSession) -> Bool {
        let dir = directory(session.id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(session), let sealed = ChatVault.seal(data) else { return false }
        return (try? sealed.write(to: dir.appendingPathComponent(sessionFile), options: .atomic)) != nil
    }

    static func load(_ id: UUID) -> MeetingSession? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return ChatVault.openFile(directory(id).appendingPathComponent(sessionFile)).flatMap { try? decoder.decode(MeetingSession.self, from: $0) }
    }

    static func all() -> [MeetingSession] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap(UUID.init(uuidString:)).compactMap(load).sorted { $0.started > $1.started }
    }

    static func delete(_ id: UUID) { try? FileManager.default.removeItem(at: directory(id)) }

    static func deleteAudio(_ id: UUID) {
        for track in 0 ... 1 { for url in audioFiles(id, track: track) { try? FileManager.default.removeItem(at: url) } }
        if var session = load(id) { session.audioDeleted = true; save(session) }
    }

    // MARK: 音声の保持

    static let keepDaysKey = "meetingAudioDays"
    /// 音声を残す日数。0 = 消さない、-1 = 文字起こしが済んだらすぐ消す。既定は30日
    static var keepDays: Int {
        get { UserDefaults.standard.object(forKey: keepDaysKey) as? Int ?? 30 }
        set { UserDefaults.standard.set(newValue, forKey: keepDaysKey) }
    }

    /// 日数を過ぎた（終わった）録音の音声を消す。文字起こしは残す。消した数を返す
    @discardableResult
    static func prune(now: Date = Date(), except current: UUID? = nil) -> Int {
        let days = keepDays
        guard days != 0 else { return 0 }
        var count = 0
        for session in all() where session.id != current && !session.audioDeleted && !session.interrupted {
            let expired = days < 0 || (session.ended ?? session.started) < now.addingTimeInterval(-Double(days) * 86400)
            if expired { deleteAudio(session.id); count += 1 }
        }
        return count
    }
}

/// 1つのトラック（自分か相手）。音声のスレッドから feed で PCM を受け、枠に貯めて書き、文字起こしへ区切って渡す
final class MeetingTrack {
    let index: Int
    let session: UUID
    private let lock = NSLock()
    private var frame = Data()  // まだ書いていない分
    private var frameStart = 0
    private var pending = Data()  // まだ文字起こしに渡していない分
    private var pendingStart = 0
    private(set) var samples = 0  // 受けた全部のサンプル数
    private(set) var level: Float = 0
    /// 最後に声らしい音があった時（サンプル数）
    private(set) var lastSound = 0
    /// まったくの無音（0 だけ）でない音が一度でも来たか。Mac の音の許可が無いと 0 だけが届く
    private(set) var heardAnything = false
    /// 0.5秒ごとの大きさ（相手の声が自分のマイクに入っているかを見るため、直近の分だけ）
    private(set) var envelope: [Float] = []
    private var envelopeAcc: Double = 0
    private var envelopeCount = 0
    var writeFailed = false
    var onChunk: ((Int, Double, Data) -> Void)?  // トラック, 始まりの秒, PCM

    static let frameSamples = 5 * 16000
    static let chunkMin = 20 * 16000
    static let chunkMax = 30 * 16000

    init(index: Int, session: UUID) {
        self.index = index
        self.session = session
    }

    func feed(_ data: Data) {
        lock.lock()
        frame.append(data)
        pending.append(data)
        let count = data.count / 2
        let rms = Self.rms(data)
        level = Float(min(1, (rms / 0.05).squareRoot()))
        if rms > 0.004 { lastSound = samples + count }
        if !heardAnything, rms > 0 { heardAnything = true }
        samples += count
        envelopeAcc += rms * Double(count)
        envelopeCount += count
        if envelopeCount >= 8000 {
            envelope.append(Float(envelopeAcc / Double(envelopeCount)))
            if envelope.count > 120 { envelope.removeFirst(envelope.count - 120) }
            envelopeAcc = 0
            envelopeCount = 0
        }
        var write: (Int, Data)?
        if frame.count >= Self.frameSamples * 2 {
            write = (frameStart, frame)
            frameStart += frame.count / 2
            frame = Data()
        }
        var chunk: (Int, Data)?
        if pending.count >= Self.chunkMin * 2 + 2 * 16000 || pending.count >= Self.chunkMax * 2 {
            let cut = Self.quietCut(pending)
            chunk = (pendingStart, pending.prefix(cut * 2))
            pending.removeFirst(cut * 2)
            pendingStart += cut
        }
        lock.unlock()
        if let write { store(start: write.0, pcm: write.1) }
        if let chunk { send(chunk.0, chunk.1) }
    }

    /// 残りを書いて、文字起こしにも渡す（止めた時）
    func flush() {
        lock.lock()
        let write = frame.isEmpty ? nil : (frameStart, frame)
        frameStart += frame.count / 2
        frame = Data()
        let chunk = pending.isEmpty ? nil : (pendingStart, pending)
        pendingStart += pending.count / 2
        pending = Data()
        lock.unlock()
        if let write { store(start: write.0, pcm: write.1) }
        if let chunk { send(chunk.0, chunk.1) }
    }

    private func store(start: Int, pcm: Data) {
        let url = MeetingStore.audioURL(session, track: index, index: start / (MeetingStore.fileSeconds * 16000))
        if !KSAFile.append(start: start, pcm: pcm, to: url) { writeFailed = true }
    }

    private func send(_ start: Int, _ pcm: Data) {
        // ほとんど無音の区切りは渡さない（相手が黙っている間など。読んでも空になる）
        guard Self.rms(pcm) > 0.003 else { return }
        // 頭の無音を落とし、話し始めた時刻にする（自分と相手の発言の順を正しく並べるため）
        let skip = Self.leadingSilence(pcm)
        onChunk?(index, Double(start + skip) / 16000, Data(pcm.dropFirst(skip * 2)))
    }

    /// 頭の無音のサンプル数（0.1秒ごとに見て、声らしい所の0.2秒前まで）
    static func leadingSilence(_ pcm: Data) -> Int {
        let window = 1600
        var at = 0
        while (at + window) * 2 <= pcm.count {
            if rms(pcm[(pcm.startIndex + at * 2) ..< (pcm.startIndex + (at + window) * 2)]) > 0.004 { return max(0, at - 3200) }
            at += window
        }
        return 0
    }

    /// 20〜30秒の間で一番静かな所（0.1秒ごとに見る）。そこまでのサンプル数
    static func quietCut(_ pcm: Data) -> Int {
        let total = pcm.count / 2
        guard total > chunkMin else { return total }
        let window = 1600
        var best = min(total, chunkMax)
        var quietest = Double.infinity
        var at = chunkMin
        while at + window <= min(total, chunkMax) {
            let value = rms(pcm[(pcm.startIndex + at * 2) ..< (pcm.startIndex + (at + window) * 2)])
            if value < quietest { quietest = value; best = at + window / 2 }
            at += window
        }
        return best
    }

    static func rms(_ data: Data) -> Double {
        let count = data.count / 2
        guard count > 0 else { return 0 }
        let sum = data.withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).reduce(0.0) { $0 + Double($1) * Double($1) } }
        return (sum / Double(count)).squareRoot() / 32768
    }
}

/// 録音の文字起こし（エンジンの transcribe-stream）。区切った音声を順にパイプへ書き、区間ごとの文を受ける
final class MeetingTranscriber {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let writeQueue = DispatchQueue(label: "koesama.meeting.transcribe")
    var onPiece: ((MeetingSegment) -> Void)?
    var onDone: (() -> Void)?
    var onReady: (() -> Void)?
    private(set) var pendingChunks = 0
    private let lock = NSLock()

    init?(places: Places, tier: String) {
        var arguments = ["--tier", tier]
        if !FileManager.default.fileExists(atPath: places.home.appendingPathComponent("vocab.txt").path) { arguments.append("--no-vocab") }
        else { arguments += ["--vocab", places.home.appendingPathComponent("vocab.txt").path] }
        EngineProcess.configure(process, places: places, command: "transcribe-stream", arguments: arguments)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        var buffer = Data()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                DispatchQueue.main.async { self?.onDone?() }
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
        do { try process.run() } catch { return nil }
    }

    private func received(_ object: [String: Any]) {
        switch object["type"] as? String {
        case "ready": onReady?()
        case "piece":
            lock.lock(); pendingChunks = max(0, pendingChunks - 1); lock.unlock()
            let text = (object["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            onPiece?(MeetingSegment(track: object["track"] as? Int ?? 0, start: object["start"] as? Double ?? 0, text: text))
        default: break
        }
    }

    func send(track: Int, start: Double, pcm: Data) {
        lock.lock(); pendingChunks += 1; lock.unlock()
        let writer = input.fileHandleForWriting
        writeQueue.async {
            var startBits = start.bitPattern.littleEndian
            var payload = Data([UInt8(track)]) + Data(bytes: &startBits, count: 8) + pcm
            var length = UInt32(payload.count).littleEndian
            try? writer.write(contentsOf: Data([UInt8(ascii: "A")]) + Data(bytes: &length, count: 4) + payload)
            payload.resetBytes(in: 0 ..< payload.count)
        }
    }

    /// 渡し終えたら終わりの印を送る。エンジンは残りを読み終えてから終わる（onDone）
    func finish() {
        let writer = input.fileHandleForWriting
        writeQueue.async {
            var zero = UInt32(0)
            try? writer.write(contentsOf: Data([UInt8(ascii: "E")]) + Data(bytes: &zero, count: 4))
            try? writer.close()
        }
    }

    func terminate() { process.terminate() }
}

/// 録音の全体（画面と小窓が見る）
final class MeetingRecorder: ObservableObject {
    static let shared = MeetingRecorder()

    enum Phase: Equatable { case idle, recording, paused, finishing }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var session: MeetingSession?
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var micLevel: Float = 0
    @Published private(set) var sysLevel: Float = 0
    @Published private(set) var micHistory: [Float] = Array(repeating: 0, count: MeetingRecorder.historyLength)
    @Published private(set) var sysHistory: [Float] = Array(repeating: 0, count: MeetingRecorder.historyLength)
    static let historyLength = 44
    private var ticks = 0
    @Published private(set) var warnings: [String] = []
    @Published private(set) var transcribing = false
    @Published private(set) var sessions: [MeetingSession] = []
    @Published var message = ""

    var places: Places?
    var tier: () -> String = { "auto" }
    var log: (String) -> Void = { _ in }
    /// 確かめ用: マイクと Mac の音の代わりに音声を流し込む（nil なら本物の機器）
    var testSources: (mic: Data, sys: Data)?

    private var tracks: [MeetingTrack] = []
    private var mic: Recorder?
    private var tap: AnyObject?
    private var transcriber: MeetingTranscriber?
    private var timer: Timer?
    private var startedAt = Date()
    private var pausedTotal: Double = 0
    private var pausedAt: Date?
    private var saveScheduled = false

    var busy: Bool { phase != .idle }

    init() { reload() }

    func reload() { sessions = MeetingStore.all() }

    // MARK: 始める・止める

    func start(title: String) {
        guard phase == .idle else { return }
        guard ChatVault.key != nil else { message = "保存の鍵を読めないので録音できません（キーチェーンの許可を確かめてください）"; return }
        var session = MeetingSession(title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Self.defaultTitle() : title)
        session.started = Date()
        guard MeetingStore.save(session) else { message = "録音を保存できません"; return }
        self.session = session
        message = ""
        warnings = []
        tracks = [MeetingTrack(index: 0, session: session.id), MeetingTrack(index: 1, session: session.id)]
        if let places {
            transcriber = MeetingTranscriber(places: places, tier: tier())
            transcriber?.onPiece = { [weak self] segment in self?.add(segment) }
            transcriber?.onDone = { [weak self] in self?.transcriberEnded() }
            transcribing = transcriber != nil
        }
        for track in tracks { track.onChunk = { [weak self] track, start, pcm in self?.transcriber?.send(track: track, start: start, pcm: pcm) } }
        startedAt = Date()
        pausedTotal = 0
        pausedAt = nil
        phase = .recording
        if let test = testSources {
            feedTest(test)
        } else {
            startDevices()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        log("録音: 始めた")
    }

    private func startDevices() {
        let recorder = Recorder()
        recorder.onAudio = { [weak self] data in self?.feed(0, data) }
        do { try recorder.start() } catch { warn("マイクを使えません: \(error.localizedDescription)") }
        mic = recorder
        if #available(macOS 14.2, *) {
            let system = SystemAudioTap()
            system.onAudio = { [weak self] data in self?.feed(1, data) }
            do { try system.start() } catch { warn(error.localizedDescription) }
            tap = system
        } else {
            warn("相手の声（Mac の音）を録るには macOS 14.2 以降が要ります。自分の声だけ録ります")
        }
    }

    /// 確かめ用: 0.1秒ずつ流し込む（実際の速さより速く）
    private func feedTest(_ test: (mic: Data, sys: Data)) {
        DispatchQueue.global().async { [weak self] in
            let step = 3200
            var at = 0
            while at < max(test.mic.count, test.sys.count) {
                guard let self, self.phase != .idle, self.phase != .finishing else { return }
                if self.phase == .recording {
                    let a = at < test.mic.count ? test.mic[at ..< min(at + step, test.mic.count)] : Data(count: step)
                    let b = at < test.sys.count ? test.sys[at ..< min(at + step, test.sys.count)] : Data(count: step)
                    self.feed(0, Data(a))
                    self.feed(1, Data(b))
                    at += step
                }
                usleep(2000)
            }
        }
    }

    private func feed(_ track: Int, _ data: Data) {
        guard phase == .recording, track < tracks.count else { return }
        tracks[track].feed(data)
    }

    func pause(_ on: Bool) {
        if on, phase == .recording { phase = .paused; pausedAt = Date() }
        else if !on, phase == .paused { pausedTotal += Date().timeIntervalSince(pausedAt ?? Date()); pausedAt = nil; phase = .recording }
    }

    func stop() {
        guard phase == .recording || phase == .paused else { return }
        phase = .finishing
        mic?.stop()
        mic = nil
        if #available(macOS 14.2, *) { (tap as? SystemAudioTap)?.stop() }
        tap = nil
        for track in tracks { track.flush() }
        session?.seconds = Double(tracks.map(\.samples).max() ?? 0) / 16000
        session?.ended = Date()
        persist()
        if let transcriber {
            transcriber.finish()
        } else {
            transcriberEnded()
        }
        log("録音: 止めた（\(Int(session?.seconds ?? 0))秒）")
    }

    private func transcriberEnded() {
        transcriber = nil
        transcribing = false
        timer?.invalidate()
        timer = nil
        persist()
        if MeetingStore.keepDays < 0, let id = session?.id, session?.ended != nil { MeetingStore.deleteAudio(id) }
        phase = .idle
        let id = session?.id
        reload()
        session = id.flatMap(MeetingStore.load)
        micLevel = 0
        sysLevel = 0
        log("録音: 文字起こしが済んだ")
    }

    private func add(_ segment: MeetingSegment) {
        guard session != nil else { return }
        session?.segments.append(segment)
        session?.segments.sort { $0.start < $1.start }
        scheduleSave()
    }

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.saveScheduled = false
            self?.persist()
        }
    }

    private func persist() {
        guard let session else { return }
        MeetingStore.save(session)
    }

    // MARK: 様子

    private func tick() {
        guard tracks.count == 2 else { return }
        if phase == .recording { elapsed = Date().timeIntervalSince(startedAt) - pausedTotal }
        micLevel = phase == .recording ? tracks[0].level : 0
        sysLevel = phase == .recording ? tracks[1].level : 0
        // 小窓の波形（0.1秒ごと、直近の分）
        micHistory.append(micLevel); sysHistory.append(sysLevel)
        if micHistory.count > Self.historyLength { micHistory.removeFirst(micHistory.count - Self.historyLength) }
        if sysHistory.count > Self.historyLength { sysHistory.removeFirst(sysHistory.count - Self.historyLength) }
        session?.seconds = Double(tracks.map(\.samples).max() ?? 0) / 16000
        guard phase == .recording else { return }
        ticks += 1
        guard ticks % 5 == 0 else { return }  // 警告は0.5秒ごとに見る
        var list: [String] = []
        let now = tracks.map(\.samples).max() ?? 0
        if now > 30 * 16000 {
            if now - tracks[1].lastSound > 30 * 16000 {
                list.append(tracks[1].heardAnything
                    ? "相手の音が30秒届いていません。会議のアプリの音が、この Mac から出ているか確かめてください"
                    : "Mac の音がまったく届いていません。音が出ているのに届かない時は、システム設定の「プライバシーとセキュリティ」→「画面とシステムオーディオの録音」で KoeSama を許可してください")
            }
            if now - tracks[0].lastSound > 30 * 16000 { list.append("マイクの音が30秒ありません。マイクの許可と、入力の機器を確かめてください") }
        }
        if Self.echo(mic: tracks[0].envelope, sys: tracks[1].envelope) { list.append("相手の声が自分のマイクにも入っています。イヤホンを使うと、話し手を正しく分けられます") }
        if tracks.contains(where: \.writeFailed) { list.append("音声を保存できません（ディスクの空きか、キーチェーンの許可を確かめてください）") }
        if let free = try? Places.support.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           free < 1_000_000_000 { list.append("ディスクの空きが少なくなっています（残り \(free / 1_000_000)MB）") }
        warnings = list + warningsFromStart
    }

    private var warningsFromStart: [String] = []
    private func warn(_ text: String) {
        warningsFromStart.append(text)
        warnings.append(text)
        log("録音: \(text)")
    }

    /// 相手の声が自分のマイクにも入っているか: 相手の音が大きい時に、マイクの大きさが同じように動いているか（直近60秒、0.5秒ごと）
    static func echo(mic: [Float], sys: [Float]) -> Bool {
        let n = min(mic.count, sys.count)
        guard n >= 20 else { return false }
        let a = Array(mic.suffix(n)), b = Array(sys.suffix(n))
        let active = (0 ..< n).filter { b[$0] > 0.01 }
        guard active.count >= 10 else { return false }
        let ma = active.map { a[$0] }.reduce(0, +) / Float(active.count)
        let mb = active.map { b[$0] }.reduce(0, +) / Float(active.count)
        var cov: Float = 0, va: Float = 0, vb: Float = 0
        for i in active {
            cov += (a[i] - ma) * (b[i] - mb)
            va += (a[i] - ma) * (a[i] - ma)
            vb += (b[i] - mb) * (b[i] - mb)
        }
        guard va > 0, vb > 0 else { return false }
        return cov / (va.squareRoot() * vb.squareRoot()) > 0.6 && ma > 0.003
    }

    /// 直近の文字起こし（小窓に出す）
    var latest: [MeetingSegment] { Array((session?.segments ?? []).suffix(2)) }

    static func defaultTitle() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "M月d日 H:mm の録音"
        return f.string(from: Date())
    }

    // MARK: 録った後

    func delete(_ session: MeetingSession) {
        MeetingStore.delete(session.id)
        if self.session?.id == session.id { self.session = nil }
        reload()
    }

    func rename(_ session: MeetingSession, to title: String) {
        guard var stored = MeetingStore.load(session.id) else { return }
        stored.title = title
        MeetingStore.save(stored)
        reload()
    }

    /// 文字起こしの文（話し手と時刻つき）
    static func transcript(_ session: MeetingSession, times: Bool = true) -> String {
        var lines: [String] = []
        var last: (Int, String)?
        for segment in session.segments {
            // 同じ話し手が続く時はまとめる
            if let l = last, l.0 == segment.track {
                lines[lines.count - 1] += segment.text
            } else {
                lines.append((times ? "[\(FileTranscriber.clock(segment.start))] " : "") + "\(segment.speaker): " + segment.text)
            }
            last = (segment.track, segment.text)
        }
        return lines.joined(separator: "\n\n")
    }

    static func markdown(_ session: MeetingSession) -> String {
        let minutes = max(1, Int((session.seconds / 60).rounded()))
        return "# \(session.title)\n\n- 日時: \(Show.day(session.started)) \(Show.time(session.started))\n- 長さ: \(minutes)分\n"
            + (session.interrupted ? "- 途中で止まった録音\n" : "") + "\n" + transcript(session) + "\n"
    }

    /// 文字起こしを書き出す（利用者が選んだ場所に平文で）
    func exportText(_ session: MeetingSession) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = session.title.replacingOccurrences(of: "/", with: "-") + ".md"
        panel.allowedContentTypes = [.plainText]
        panel.allowsOtherFileTypes = true
        panel.message = "書き出したファイルは、この場所に平文で置かれます"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? Self.markdown(session).write(to: url, atomically: true, encoding: .utf8)
    }

    /// 音声を m4a で書き出す（自分と相手を混ぜたモノラル）。利用者が選んだ場所にだけ平文で書く
    func exportAudio(_ session: MeetingSession) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = session.title.replacingOccurrences(of: "/", with: "-") + ".m4a"
        panel.message = "書き出したファイルは、この場所に平文で置かれます"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        message = Self.writeM4A(session, to: url) ? "音声を書き出しました" : "音声を書き出せませんでした"
    }

    static func mixed(_ session: MeetingSession) -> Data {
        let a = KSAFile.track(MeetingStore.audioFiles(session.id, track: 0))
        let b = KSAFile.track(MeetingStore.audioFiles(session.id, track: 1))
        let n = max(a.count, b.count) / 2
        var out = [Int16](repeating: 0, count: n)
        a.withUnsafeBytes { ra in
            b.withUnsafeBytes { rb in
                let x = ra.bindMemory(to: Int16.self), y = rb.bindMemory(to: Int16.self)
                for i in 0 ..< n {
                    let v = Int32(i < x.count ? x[i] : 0) + Int32(i < y.count ? y[i] : 0)
                    out[i] = Int16(max(-32768, min(32767, v)))
                }
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    static func writeM4A(_ session: MeetingSession, to url: URL) -> Bool {
        let pcm = mixed(session)
        guard !pcm.isEmpty, let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count / 2)) else { return false }
        buffer.frameLength = AVAudioFrameCount(pcm.count / 2)
        pcm.withUnsafeBytes { memcpy(buffer.int16ChannelData![0], $0.baseAddress!, pcm.count) }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48000]
        try? FileManager.default.removeItem(at: url)
        guard let file = try? AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true) else { return false }
        return (try? file.write(from: buffer)) != nil
    }

    /// 途中で止まった録音（落ちた時など）を、残っている音声から文字起こしし直す
    func retranscribe(_ stored: MeetingSession) {
        guard phase == .idle, let places else { return }
        var session = stored
        session.segments = []
        let tracksPCM = [KSAFile.track(MeetingStore.audioFiles(session.id, track: 0)), KSAFile.track(MeetingStore.audioFiles(session.id, track: 1))]
        session.seconds = Double(tracksPCM.map(\.count).max() ?? 0) / 32000
        if session.ended == nil { session.ended = Date() }
        self.session = session
        guard let transcriber = MeetingTranscriber(places: places, tier: tier()) else { message = "エンジンを起動できません"; return }
        self.transcriber = transcriber
        transcribing = true
        phase = .finishing
        transcriber.onPiece = { [weak self] segment in self?.add(segment) }
        transcriber.onDone = { [weak self] in self?.transcriberEnded() }
        DispatchQueue.global().async {
            for (track, pcm) in tracksPCM.enumerated() {
                var at = 0
                while at < pcm.count / 2 {
                    let rest = pcm[(pcm.startIndex + at * 2)...]
                    let cut = rest.count / 2 > MeetingTrack.chunkMax ? MeetingTrack.quietCut(Data(rest.prefix(MeetingTrack.chunkMax * 2))) : rest.count / 2
                    let piece = Data(rest.prefix(cut * 2))
                    if MeetingTrack.rms(piece) > 0.003 {
                        let skip = MeetingTrack.leadingSilence(piece)
                        transcriber.send(track: track, start: Double(at + skip) / 16000, pcm: Data(piece.dropFirst(skip * 2)))
                    }
                    at += cut
                }
            }
            transcriber.finish()
        }
    }
}
