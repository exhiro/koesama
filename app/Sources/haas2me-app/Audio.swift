import AVFoundation

/// 入力の音声を 16kHz・モノラル・16bit のPCMに変換する。
final class PCMConverter {
    static let target = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private let converter: AVAudioConverter
    private let source: AVAudioFormat

    init?(from source: AVAudioFormat) {
        guard let converter = AVAudioConverter(from: source, to: Self.target) else { return nil }
        self.converter = converter
        self.source = source
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        let ratio = Self.target.sampleRate / source.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.target, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            if given {
                outStatus.pointee = .noDataNow
                return nil
            }
            given = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, out.frameLength > 0, let samples = out.int16ChannelData else { return nil }
        return Data(bytes: samples[0], count: Int(out.frameLength) * 2)
    }
}

/// マイク録音。録音中、変換済みのPCMを onAudio に渡す（音声スレッドから呼ばれる）。
/// 入力の機器が変わると（Bluetooth のマイクが外れた時など）、AVAudioEngine は前の機器のままで動かなくなる。
/// そのため、機器が変わったと知らされた時と、始められなかった時は、AVAudioEngine を作り直す（0.7.2）。
final class Recorder {
    private var engine = AVAudioEngine()
    private var converter: PCMConverter?
    private var stale = false
    private var observer: NSObjectProtocol?
    /// 今の AVAudioEngine に指定したマイク（nil = Mac の設定のまま）
    private var applied: AudioDeviceID?
    /// マイクを指定した時刻（指定したこと自体の「変わった」知らせを、外れた知らせと取り違えないため）
    private var appliedAt = Date.distantPast
    var onAudio: ((Data) -> Void)?
    private(set) var running = false
    /// 直近の音の大きさ（0〜1）。メニューバーの波形を動かすのに使う
    private(set) var level: Float = 0

    init() { watch() }

    /// 入力の機器が変わった知らせ（AVAudioEngine は止まり、前の機器の形のままになる）
    private func watch() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            guard let self, Date().timeIntervalSince(self.appliedAt) > 1 else { return }
            self.stale = true
            log("マイク: 入力の機器が変わりました（次の録音で作り直します）")
        }
    }

    private func rebuild() {
        if running {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            running = false
        }
        engine = AVAudioEngine()
        stale = false
        applied = nil
        watch()
    }

    func start() throws {
        guard !running else { return }
        // 選んだマイク（つながっていなければ Mac の設定のマイク）。変わったら作り直して指定し直す
        let want = Microphones.preferred()
        if stale || want?.device != applied { rebuild() }
        if let want, applied == nil { use(want) }
        do {
            try begin()
        } catch {
            // 前の機器のまま止まっていることがあるので、作り直してもう1回だけ試す
            log("マイク: 始められません（\(error.localizedDescription)）。作り直して試します")
            rebuild()
            if let want = Microphones.preferred() { use(want) }
            try begin()
        }
    }

    /// 入力の機器を指定する（AVAudioEngine を動かす前に）
    private func use(_ device: InputDevice) {
        guard let unit = engine.inputNode.audioUnit else { return }
        var id = device.device
        let status = AudioUnitSetProperty(
            unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id,
            UInt32(MemoryLayout<AudioDeviceID>.size))
        appliedAt = Date()
        if status == noErr {
            applied = device.device
            log("マイク: \(device.name) を使います")
        } else {
            log("マイク: \(device.name) を指定できません（\(status)）。Mac の設定のマイクを使います")
        }
    }

    private func begin() throws {
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let converter = PCMConverter(from: format) else {
            throw NSError(
                domain: "haas2me", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "マイクが見つからないか、入力形式を取得できません（マイクの許可と、サウンドの入力の機器を確認）"])
        }
        self.converter = converter
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self, let data = self.converter?.convert(buffer) else { return }
            self.level = Self.loudness(data)
            self.onAudio?(data)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            node.removeTap(onBus: 0)
            throw error
        }
        running = true
    }

    /// 16bit PCM の大きさを 0〜1 に直す（ふつうの声で 0.5〜0.9 になるくらいの目盛り）
    private static func loudness(_ data: Data) -> Float {
        let count = data.count / 2
        guard count > 0 else { return 0 }
        let sum: Double = data.withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).reduce(0.0) { $0 + Double($1) * Double($1) }
        }
        let rms = (sum / Double(count)).squareRoot() / 32768
        return Float(min(1, (rms / 0.05).squareRoot()))
    }

    func stop() {
        level = 0
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
    }
}

/// 音声ファイルを 16kHz・モノラル・16bit のPCMとして読む（--selftest 用）。
func loadPCM(file url: URL) throws -> Data {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)),
        let converter = PCMConverter(from: format)
    else {
        throw NSError(domain: "haas2me", code: 2, userInfo: [NSLocalizedDescriptionKey: "音声ファイルを読めません"])
    }
    try file.read(into: buffer)
    return converter.convert(buffer) ?? Data()
}
