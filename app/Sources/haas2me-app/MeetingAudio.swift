import AudioToolbox
import Foundation

// 会議の録音の音声の入れ物（2.0.0b11、設計は docs/dev/meeting-recording.md）。
// - 音声は 16kHz・モノラル。約5秒ごとに AAC で符号化した CAF をメモリの中で作り（ファイルにしない）、封じて .ksa に書き足す
// - .ksa: 頭 "KSA1"、続けて枠を並べる。枠 = 長さ（4バイト、リトルエンディアン）＋ 封じた中身（ChatVault、"KSV1" ＋ AES-GCM）
//   中身 = 始まりの位置（8バイト、そのトラックの頭からのサンプル数）＋ CAF（AAC）
// - 最後の枠が壊れている（書いている途中で落ちた）時は、そこまでを読む
enum AudioBlob {
    static let sampleRate = 16000.0

    private final class MemoryFile {
        var data: Data
        init(_ data: Data = Data()) { self.data = data }
    }

    private static let readProc: AudioFile_ReadProc = { client, position, requestCount, buffer, actualCount in
        let file = Unmanaged<MemoryFile>.fromOpaque(client).takeUnretainedValue()
        let start = Int(position)
        let n = max(0, min(Int(requestCount), file.data.count - start))
        if n > 0 { file.data.withUnsafeBytes { memcpy(buffer, $0.baseAddress! + start, n) } }
        actualCount.pointee = UInt32(n)
        return noErr
    }
    private static let writeProc: AudioFile_WriteProc = { client, position, requestCount, buffer, actualCount in
        let file = Unmanaged<MemoryFile>.fromOpaque(client).takeUnretainedValue()
        let start = Int(position)
        let n = Int(requestCount)
        if file.data.count < start + n { file.data.append(Data(count: start + n - file.data.count)) }
        file.data.withUnsafeMutableBytes { memcpy($0.baseAddress! + start, buffer, n) }
        actualCount.pointee = requestCount
        return noErr
    }
    private static let getSizeProc: AudioFile_GetSizeProc = { client in
        Int64(Unmanaged<MemoryFile>.fromOpaque(client).takeUnretainedValue().data.count)
    }
    private static let setSizeProc: AudioFile_SetSizeProc = { client, size in
        let file = Unmanaged<MemoryFile>.fromOpaque(client).takeUnretainedValue()
        let n = Int(size)
        if n < file.data.count { file.data.removeSubrange(n...) } else if n > file.data.count { file.data.append(Data(count: n - file.data.count)) }
        return noErr
    }

    static var pcm16: AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    }

    /// 16kHz・モノラル・16bit の PCM を、AAC の CAF にする（メモリの中だけ）
    static func encode(_ pcm: Data) -> Data? {
        let memory = MemoryFile()
        let box = Unmanaged.passRetained(memory)
        defer { box.release() }
        var format = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        var fileID: AudioFileID?
        guard AudioFileInitializeWithCallbacks(box.toOpaque(), readProc, writeProc, getSizeProc, setSizeProc, kAudioFileCAFType, &format, [], &fileID) == noErr,
              let fileID else { return nil }
        var ext: ExtAudioFileRef?
        guard ExtAudioFileWrapAudioFileID(fileID, true, &ext) == noErr, let ext else { AudioFileClose(fileID); return nil }
        var client = pcm16
        var ok = ExtAudioFileSetProperty(ext, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout.size(ofValue: client)), &client) == noErr
        if ok {
            var copy = pcm
            let frames = UInt32(copy.count / 2)
            ok = copy.withUnsafeMutableBytes { raw -> Bool in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                return ExtAudioFileWrite(ext, frames, &list) == noErr
            }
            copy.resetBytes(in: 0 ..< copy.count)
        }
        ExtAudioFileDispose(ext)
        AudioFileClose(fileID)
        return ok ? memory.data : nil
    }

    /// AAC（や FLAC）の CAF を、16kHz・モノラル・16bit の PCM に戻す（メモリの中だけ）
    static func decode(_ caf: Data) -> Data? {
        let memory = MemoryFile(caf)
        let box = Unmanaged.passRetained(memory)
        defer { box.release() }
        var fileID: AudioFileID?
        guard AudioFileOpenWithCallbacks(box.toOpaque(), readProc, nil, getSizeProc, nil, kAudioFileCAFType, &fileID) == noErr, let fileID else { return nil }
        defer { AudioFileClose(fileID) }
        var reader: ExtAudioFileRef?
        guard ExtAudioFileWrapAudioFileID(fileID, false, &reader) == noErr, let reader else { return nil }
        defer { ExtAudioFileDispose(reader) }
        var client = pcm16
        guard ExtAudioFileSetProperty(reader, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout.size(ofValue: client)), &client) == noErr else { return nil }
        var out = Data()
        var buffer = [Int16](repeating: 0, count: 8192)
        while true {
            var frames = UInt32(buffer.count)
            let status = buffer.withUnsafeMutableBytes { raw -> OSStatus in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                return ExtAudioFileRead(reader, &frames, &list)
            }
            guard status == noErr else { return nil }
            if frames == 0 { break }
            buffer.withUnsafeBytes { out.append(contentsOf: $0.prefix(Int(frames) * 2)) }
        }
        return out
    }
}

/// .ksa（封じた音声の枠を並べたファイル）
enum KSAFile {
    static let magic = Data("KSA1".utf8)

    struct Frame {
        let start: Int  // トラックの頭からのサンプル数
        let pcm: Data
    }

    /// 枠を1つ書き足す。鍵が無ければ false（書かない）
    static func append(start: Int, pcm: Data, to url: URL) -> Bool {
        guard let caf = AudioBlob.encode(pcm) else { return false }
        var header = UInt64(start).littleEndian
        guard let sealed = ChatVault.seal(Data(bytes: &header, count: 8) + caf) else { return false }
        var length = UInt32(sealed.count).littleEndian
        let record = Data(bytes: &length, count: 4) + sealed
        let manager = FileManager.default
        if !manager.fileExists(atPath: url.path) {
            guard manager.createFile(atPath: url.path, contents: magic + record, attributes: [.posixPermissions: 0o600]) else { return false }
            return true
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return false }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: record)
            try handle.synchronize()
        } catch { return false }
        return true
    }

    /// 枠をすべて読む（壊れた最後の枠と、開けない枠は飛ばす）
    static func frames(_ url: URL) -> [Frame] {
        guard let data = try? Data(contentsOf: url), data.prefix(4) == magic else { return [] }
        var frames: [Frame] = []
        var at = data.startIndex + 4
        while at + 4 <= data.endIndex {
            let length = data[at ..< at + 4].withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            at += 4
            guard length > 0, at + length <= data.endIndex else { break }
            if let plain = ChatVault.open(Data(data[at ..< at + length])), plain.count > 8 {
                let start = plain.prefix(8).withUnsafeBytes { Int(UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self))) }
                if let pcm = AudioBlob.decode(Data(plain.dropFirst(8))) { frames.append(Frame(start: start, pcm: pcm)) }
            }
            at += length
        }
        return frames
    }

    /// トラックの全部の音声を、時刻どおりに並べた PCM にする（抜けは無音で埋める）
    static func track(_ urls: [URL]) -> Data {
        var out = Data()
        for frame in urls.flatMap(frames).sorted(by: { $0.start < $1.start }) {
            let at = frame.start * 2
            if out.count < at { out.append(Data(count: at - out.count)) }
            if out.count > at { out.removeSubrange(at...) }  // AAC の端の余りが前の枠と重なる分
            out.append(frame.pcm)
        }
        return out
    }
}
