import AVFoundation
import CoreAudio

/// この Mac から出る音（会議の相手の声など）を録る（2.0.0b11、会議・面談の録音）。
/// Core Audio のプロセスタップ（macOS 14.2〜）: 全部のアプリの音をモノラルに混ぜたものを、非公開の集約機器から受け取る。
/// 画面収録の許可は要らず、「システムオーディオの録音」の許可（NSAudioCaptureUsageDescription）で済む。
/// 自分（KoeSama）の音は除く。録った音は 16kHz・モノラル・16bit の PCM にして onAudio に渡す（音声のスレッドから呼ばれる）。
@available(macOS 14.2, *)
final class SystemAudioTap {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    var onAudio: ((Data) -> Void)?
    private(set) var running = false
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var converter: PCMConverter?
    private var format: AVAudioFormat?
    private let queue = DispatchQueue(label: "koesama.systemaudio", qos: .userInitiated)

    func start() throws {
        guard !running else { return }
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: Self.ownProcess().map { [$0] } ?? [])
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        description.name = "KoeSama"
        var tap = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr else { throw Failure(message: "Mac の音を録る準備ができません（\(status)）。システム設定の「プライバシーとセキュリティ」→「画面とシステムオーディオの録音」で許可してください") }
        tapID = tap
        // タップの音の形
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd)
        guard status == noErr, let format = AVAudioFormat(streamDescription: &asbd), let converter = PCMConverter(from: format) else {
            stop()
            throw Failure(message: "Mac の音の形を読めません（\(status)）")
        }
        self.format = format
        self.converter = converter
        // タップだけを入れた非公開の集約機器（出力の機器を主にして時計を合わせる）
        let output = try Self.defaultOutputUID()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "KoeSama の録音",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: output,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        var device = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device)
        guard status == noErr else { stop(); throw Failure(message: "Mac の音を録る機器を作れません（\(status)）") }
        aggregateID = device
        var proc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, queue) { [weak self] _, input, _, _, _ in
            self?.received(input)
        }
        guard status == noErr, let proc else { stop(); throw Failure(message: "Mac の音を受け取れません（\(status)）") }
        procID = proc
        status = AudioDeviceStart(aggregateID, proc)
        guard status == noErr else { stop(); throw Failure(message: "Mac の音を録り始められません（\(status)）") }
        running = true
    }

    private func received(_ input: UnsafePointer<AudioBufferList>) {
        guard let format, let converter,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil),
              let data = converter.convert(buffer) else { return }
        onAudio?(data)
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        running = false
    }

    deinit { stop() }

    /// このプロセスの Core Audio のオブジェクト（自分の音を除くため）
    private static func ownProcess() -> AudioObjectID? {
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    private static func defaultOutputUID() throws -> String {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else {
            throw Failure(message: "音の出力の機器が見つかりません")
        }
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        address.mSelector = kAudioDevicePropertyDeviceUID
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr, let uid else {
            throw Failure(message: "音の出力の機器の名前を読めません")
        }
        return uid.takeRetainedValue() as String
    }
}
