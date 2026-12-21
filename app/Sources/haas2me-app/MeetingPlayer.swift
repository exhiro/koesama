import AVFoundation
import Foundation

/// 録音をアプリの中で聞く（書き出さずに）。
/// - 開く時に .ksa の枠を一度ずつ開いて「どの枠がどこから始まるか」だけ覚える（中身は捨てる）
/// - 鳴らす時は、5秒ずつ、要る枠だけ開いて AAC を戻し、自分と相手を混ぜてプレイヤーへ渡す（先に2つ分まで）
/// - 平文の音声はメモリの中だけ。ディスクには書かない
final class MeetingPlayer: ObservableObject {
    static let shared = MeetingPlayer()

    @Published private(set) var sessionID: UUID?
    @Published private(set) var playing = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published var rate: Float = 1 { didSet { timePitch.rate = rate } }
    @Published private(set) var failed = ""

    private struct FrameRef {
        let url: URL
        let offset: UInt64
        let length: Int
        let start: Int
    }

    private var tracks: [[FrameRef]] = [[], []]
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private let queue = DispatchQueue(label: "koesama.meeting.player")
    private var cache: [String: Data] = [:]  // 戻した枠（"トラック-番号" → PCM）。少しだけ持つ
    private var cacheOrder: [String] = []
    private var origin = 0  // いま鳴らしている所の頭（サンプル）
    private var nextChunk = 0  // 次に渡す所（サンプル）
    private var generation = 0  // 止める・飛ぶたびに増やし、古い分の知らせを捨てる
    private var timer: Timer?
    static let chunk = 5 * 16000

    init() {
        engine.attach(node)
        engine.attach(timePitch)
        engine.connect(node, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
    }

    /// 録音を開く（同じなら何もしない）
    func open(_ session: MeetingSession) {
        guard sessionID != session.id else { return }
        close()
        sessionID = session.id
        duration = session.seconds
        failed = ""
        let id = session.id
        queue.async { [weak self] in
            let index = (0 ... 1).map { Self.index(MeetingStore.audioFiles(id, track: $0)) }
            self?.clearCache()
            self?.tracks = index  // tracks と cache はこの queue の中だけで触る
            DispatchQueue.main.async {
                guard let self, self.sessionID == id else { return }
                if index.allSatisfy(\.isEmpty) { self.failed = "音声を開けません" }
            }
        }
    }

    func close() {
        stop()
        sessionID = nil
        position = 0
        duration = 0
        queue.async { [weak self] in self?.tracks = [[], []]; self?.clearCache() }
    }

    /// 枠の場所と始まりだけを読む
    private static func index(_ urls: [URL]) -> [FrameRef] {
        var refs: [FrameRef] = []
        for url in urls {
            guard let data = try? Data(contentsOf: url), data.prefix(4) == KSAFile.magic else { continue }
            var at = data.startIndex + 4
            while at + 4 <= data.endIndex {
                let length = data[at ..< at + 4].withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
                at += 4
                guard length > 0, at + length <= data.endIndex else { break }
                if var plain = ChatVault.open(Data(data[at ..< at + length])), plain.count > 8 {
                    let start = plain.prefix(8).withUnsafeBytes { Int(UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self))) }
                    plain.resetBytes(in: 0 ..< plain.count)
                    refs.append(FrameRef(url: url, offset: UInt64(at - data.startIndex), length: length, start: start))
                }
                at += length
            }
        }
        return refs.sorted { $0.start < $1.start }
    }

    // MARK: 鳴らす

    func toggle() { playing ? pause() : play() }

    func play() {
        guard sessionID != nil, !playing else { return }
        if position >= duration - 0.2 { position = 0 }
        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            failed = "音を出せません: \(error.localizedDescription)"
            return
        }
        startFrom(Int(position * 16000))
        playing = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
    }

    func pause() {
        guard playing else { return }
        position = currentPosition()
        stopNode()
        playing = false
    }

    func stop() {
        stopNode()
        playing = false
        if engine.isRunning { engine.stop() }
    }

    /// 秒の位置へ飛ぶ（鳴らしている時はそこから続ける）
    func seek(_ seconds: Double) {
        let target = max(0, min(duration, seconds))
        position = target
        if playing {
            stopNode()
            startFrom(Int(target * 16000))
        }
    }

    private func stopNode() {
        generation += 1
        timer?.invalidate()
        timer = nil
        node.stop()
        node.reset()
    }

    private func startFrom(_ sample: Int) {
        generation += 1
        origin = sample
        nextChunk = sample
        let current = generation
        if timer == nil, playing { timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() } }
        scheduleNext(current)
        scheduleNext(current)
        node.play()
    }

    /// 次の5秒を作って渡す。鳴り終わったらもう1つ
    private func scheduleNext(_ current: Int) {
        let from = nextChunk
        let total = Int(duration * 16000)
        guard from < total else { return }
        let count = min(Self.chunk, total - from)
        nextChunk = from + count
        queue.async { [weak self] in
            guard let self else { return }
            let buffer = self.mixed(from: from, count: count)
            DispatchQueue.main.async {
                guard self.generation == current else { return }
                self.node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    DispatchQueue.main.async {
                        guard let self, self.generation == current else { return }
                        if from + count >= total { self.finished() } else { self.scheduleNext(current) }
                    }
                }
            }
        }
    }

    private func finished() {
        stopNode()
        playing = false
        position = duration
    }

    private func currentPosition() -> Double {
        guard let last = node.lastRenderTime, let time = node.playerTime(forNodeTime: last) else { return position }
        return min(duration, Double(origin + Int(time.sampleTime)) / 16000)
    }

    private func tick() {
        guard playing else { return }
        position = currentPosition()
    }

    // MARK: 混ぜる

    private func mixed(from: Int, count: Int) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        let out = buffer.floatChannelData![0]
        out.initialize(repeating: 0, count: count)
        for track in 0 ... 1 {
            let refs = tracks[track]
            // from より前で一番近い枠から、範囲の終わりまで
            var i = max(0, (refs.lastIndex { $0.start <= from }) ?? 0)
            while i < refs.count, refs[i].start < from + count {
                if let pcm = decoded(track, i) {
                    let frameStart = refs[i].start
                    let frameEnd = i + 1 < refs.count ? min(frameStart + pcm.count / 2, refs[i + 1].start) : frameStart + pcm.count / 2
                    let a = max(from, frameStart), b = min(from + count, frameEnd)
                    if a < b {
                        pcm.withUnsafeBytes { raw in
                            let samples = raw.bindMemory(to: Int16.self)
                            for s in a ..< b { out[s - from] += Float(samples[s - frameStart]) / 32768 }
                        }
                    }
                }
                i += 1
            }
        }
        for s in 0 ..< count { out[s] = max(-1, min(1, out[s])) }
        return buffer
    }

    private func decoded(_ track: Int, _ i: Int) -> Data? {
        let key = "\(track)-\(i)"
        if let hit = cache[key] { return hit }
        let ref = tracks[track][i]
        guard let handle = try? FileHandle(forReadingFrom: ref.url) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: ref.offset)) != nil, let sealed = try? handle.read(upToCount: ref.length),
              var plain = ChatVault.open(sealed), plain.count > 8 else { return nil }
        let pcm = AudioBlob.decode(Data(plain.dropFirst(8)))
        plain.resetBytes(in: 0 ..< plain.count)
        guard let pcm else { return nil }
        cache[key] = pcm
        cacheOrder.append(key)
        if cacheOrder.count > 8 { evict(cacheOrder.removeFirst()) }
        return pcm
    }

    private func evict(_ key: String) {
        if var data = cache.removeValue(forKey: key) { data.resetBytes(in: 0 ..< data.count) }
    }

    private func clearCache() {
        for key in cacheOrder { evict(key) }
        cacheOrder = []
    }

    /// 確かめ用: 範囲を混ぜた PCM（-1〜1）
    func testMixed(from: Int, count: Int) -> [Float] {
        let buffer = queue.sync { mixed(from: from, count: count) }
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: count))
    }
    var testReady: Bool { queue.sync { !tracks.allSatisfy(\.isEmpty) } }
}
