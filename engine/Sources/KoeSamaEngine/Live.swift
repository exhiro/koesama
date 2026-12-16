// ライブ認識: 話している最中のフレーズを約0.25秒ごとに読み直し、区切れたら確定する。
// フレーズの区切りは Haas-ASR の demos/segmenter.py（Apache-2.0、Third Intelligence）、
// 発話の直前の音を足す仕組みは Python の segment.py、読み直しは live.py を写したもの。
import Foundation

public struct SegmenterConfig: Sendable {
    public var pauseSeconds = 0.7
    public var maxPhraseSeconds = 14.0
    public var cutSearchSeconds = 3.0
    public var minAudioSeconds = 0.8
    public var minSpeechSeconds = 0.3
    public var silenceRMS = 0.012  // これより静かなフレームは無音（約 -38 dBFS）
    public init() {}
}

struct Phrase {
    let audio: [Float]
    let startSeconds: Double
}

/// 音声のフレームを貯め、フレーズに分ける。無音の最後の preroll 秒を、フレーズの頭に戻す（語頭の弱い子音を切り落とさない）
final class PhraseSegmenter {
    let config: SegmenterConfig
    let rate = Double(sampleRate)
    private(set) var frames: [Float] = []
    private(set) var length = 0
    private(set) var speech = 0
    private(set) var silence = 0
    private(set) var received = 0
    private(set) var start = 0
    private let prerollMax: Int
    private var preroll: [[Float]] = []
    private var prerollLength = 0

    init(_ config: SegmenterConfig, prerollSeconds: Double = 0.3) {
        self.config = config
        prerollMax = Int(prerollSeconds * Double(sampleRate))
    }

    func push(_ frame: [Float]) {
        let waiting = speech == 0 && length == 0
        let before = received
        pushBase(frame)
        if !waiting { return }
        if length == 0 {
            // 無音として捨てられた: 直前の音として取っておく
            preroll.append(frame)
            prerollLength += frame.count
            while let first = preroll.first, prerollLength - first.count >= prerollMax {
                prerollLength -= first.count
                preroll.removeFirst()
            }
            return
        }
        // フレーズが始まった: 取っておいた音を頭に付ける
        if !preroll.isEmpty && prerollMax > 0 {
            let all = preroll.flatMap { $0 }
            let head = Array(all.suffix(prerollMax))
            frames = head + frames
            length += head.count
            start = before - head.count
        }
        preroll.removeAll()
        prerollLength = 0
    }

    /// 公式の PhraseSegmenter.push
    private func pushBase(_ frame: [Float]) {
        // float32 の大きさを、倍精度のしきい値と比べる（Python の float(...) < silence_rms と同じ）
        let silent = Double(npRMS(frame[...])) < config.silenceRMS
        if silent && speech == 0 {
            received += frame.count
            return
        }
        if length == 0 { start = received }
        frames += frame
        length += frame.count
        received += frame.count
        if silent {
            silence += frame.count
            if Double(silence) >= config.pauseSeconds * rate && !readable() {
                reset(received)  // 短い雑音のあとの間は、フレーズではない
            }
        } else {
            silence = 0
            speech += frame.count
        }
    }

    var audio: [Float] { frames }
    var startSeconds: Double { Double(start) / rate }

    func readable() -> Bool {
        Double(length) >= config.minAudioSeconds * rate && Double(speech) >= config.minSpeechSeconds * rate
    }

    func endedByPause() -> Bool { readable() && Double(silence) >= config.pauseSeconds * rate }
    func tooLong() -> Bool { Double(length) >= config.maxPhraseSeconds * rate }

    func hasSomeSpeech(_ seconds: Double = 0.09) -> Bool { Double(speech) >= seconds * rate }

    func takePhrase() -> Phrase {
        let audio = frames, start = self.start
        if !tooLong() {
            reset(received)
            return Phrase(audio: audio, startSeconds: Double(start) / rate)
        }
        let cut = quietCut(audio)
        let rest = Array(audio[cut...])
        reset(start + cut)
        if !rest.isEmpty {
            frames = rest
            length = rest.count
            speech = rest.count
        }
        return Phrase(audio: Array(audio[..<cut]), startSeconds: Double(start) / rate)
    }

    private func reset(_ start: Int) {
        frames = []
        length = 0; speech = 0; silence = 0
        self.start = start
        // 区切った直後の音はもう前のフレーズに入っているので、付け足しには使わない
        preroll.removeAll()
        prerollLength = 0
    }

    /// 最後の cutSearchSeconds の中で、いちばん静かな 100ms の窓の真ん中
    private func quietCut(_ audio: [Float]) -> Int {
        let window = sampleRate / 10
        let first = max(0, audio.count - Int(config.cutSearchSeconds * rate))
        let span = audio.count - first
        if span <= window { return audio.count }
        var energy = [Double](repeating: 0, count: span + 1)
        for i in 0..<span { energy[i + 1] = energy[i] + Double(audio[first + i]) * Double(audio[first + i]) }
        var best = 0
        var bestValue = Double.infinity
        for k in 0...(span - window) {
            let v = energy[window + k] - energy[k]
            if v < bestValue { bestValue = v; best = k }
        }
        return first + best + window / 2
    }
}

public struct Settled {
    public let audio: [Float]
    public let startSeconds: Double
    public let reading: Reading
}

/// 聞き取りの部品（日本語の Recognizer か、英語の English）
public protocol Listener: AnyObject {
    func read(_ audio: [Float], boost: Bool, chunkSeconds: Double) -> Reading
}

extension Recognizer: Listener {}

/// 1回の録音。フレームを受け取り、読み直しと確定を行ってコールバックで知らせる（live.LiveSession）
final class LiveSession {
    static let readInterval = 0.25
    let listener: Listener
    let onPending: (String, Double) -> Void
    let onSettled: (Settled) -> Void
    let wallClock: Bool
    let segmenter: PhraseSegmenter
    private var received = 0
    private var lastRead = -1.0
    private var fresh = false
    private let began = Date()
    /// 声かどうかの判定（0.13.1）。声の無い区切りは、途中の表示も確定もしない（小窓に、話していない文字が出ないように）
    var voice: VoiceDetector?
    private var stream: VoiceDetector.Stream?
    private var streamStart = -1.0

    /// 前に途中の表示を読んだ時の、声の量（区切りの始まりと、声らしい 32ms の数か、声の大きさを超えたサンプル数）
    private var lastReadMark: (start: Double, amount: Int) = (-1, -1)

    /// 前に読んでから、新しく声が増えたか（0.14.1。黙って考えている間に、同じ音を読み直して表示が変わり続けないように）
    private func newSpeechSinceRead() -> Bool {
        let amount = voice != nil ? (stream?.voiced ?? 0) : segmenter.speech
        return segmenter.startSeconds != lastReadMark.start || amount > lastReadMark.amount
    }

    /// 今の区切りに、声らしい 32ms が2つ以上あるか（判定が無ければ常に true）
    private func voicedNow() -> Bool {
        guard let voice else { return true }
        let audio = segmenter.audio
        if stream == nil || segmenter.startSeconds != streamStart || audio.count < stream!.done {
            stream = voice.stream()
            streamStart = segmenter.startSeconds
        }
        stream!.feed(audio)
        return stream!.voiced >= 2
    }

    init(_ listener: Listener, config: SegmenterConfig, wallClock: Bool, onPending: @escaping (String, Double) -> Void, onSettled: @escaping (Settled) -> Void) {
        self.listener = listener
        self.onPending = onPending
        self.onSettled = onSettled
        self.wallClock = wallClock
        segmenter = PhraseSegmenter(config)
    }

    private func settle() {
        if !voicedNow() {
            // 声が無い: 読まずに捨てる（認識の時間も使わない）
            _ = segmenter.takePhrase()
            stream = nil
            onPending("", 0)
            return
        }
        let phrase = segmenter.takePhrase()
        stream = nil
        let reading = listener.read(phrase.audio, boost: true, chunkSeconds: 30)
        onPending("", 0)
        if !reading.text.isEmpty { onSettled(Settled(audio: phrase.audio, startSeconds: phrase.startSeconds, reading: reading)) }
    }

    func push(_ frame: [Float]?) {
        if let frame, !frame.isEmpty {
            segmenter.push(frame)
            received += frame.count
            fresh = true
        }
        if segmenter.tooLong() || segmenter.endedByPause() {
            settle()
            fresh = false
            return
        }
        let now = wallClock ? Date().timeIntervalSince(began) : Double(received) / Double(sampleRate)
        if fresh && segmenter.readable() && now - lastRead >= LiveSession.readInterval && voicedNow() && newSpeechSinceRead() {
            lastRead = now
            fresh = false
            lastReadMark = (segmenter.startSeconds, voice != nil ? (stream?.voiced ?? 0) : segmenter.speech)
            let reading = listener.read(segmenter.audio, boost: true, chunkSeconds: 30)
            onPending(reading.text, reading.seconds)
        }
    }

    /// 録音の終わり。keepShort では、短すぎる断片でも声が少しでも入っていれば確定する
    func finish(keepShort: Bool = false) {
        if segmenter.readable() || (keepShort && segmenter.hasSomeSpeech()) { settle() }
        onPending("", 0)
    }
}
