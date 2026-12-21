import AppKit
import AudioToolbox
import Foundation

// 開発者向けの録音（data/）を、利用者が選んだフォルダに平文で書き出す（2.0.0b10）。
// エンジンは音声を封じた CAF（中身の符号は FLAC、名前は .flac.ksv）、記録は1行ずつ封じて置く（エンジンの Vault.swift）。
// 学習の道具（src/haas2me）は、書き出した先を data として読む: 記録の場所（audio/日付/名前.flac）と形は 2.0.0b9 までと同じ。
enum RecordingsExport {
    struct Result {
        var lines = 0
        var audio = 0
        var unreadable = 0
    }

    /// data/ を out に書き出す。out は空のフォルダか、無いフォルダ
    static func export(from data: URL, to out: URL) -> Result {
        let manager = FileManager.default
        var result = Result()
        try? manager.createDirectory(at: out, withIntermediateDirectories: true)
        for name in ["sessions.jsonl", "log.jsonl"] {
            guard let text = try? String(contentsOf: data.appendingPathComponent(name), encoding: .utf8) else { continue }
            var lines: [String] = []
            for line in text.split(separator: "\n") {
                if let opened = History.openLine(line) { lines.append(opened); result.lines += 1 } else { result.unreadable += 1 }
            }
            try? (lines.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        if let guide = try? Data(contentsOf: data.appendingPathComponent("README.md")) { try? guide.write(to: out.appendingPathComponent("README.md")) }
        let audio = data.appendingPathComponent("audio")
        let files = (manager.enumerator(at: audio, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
        for url in files {
            let relative = url.path.dropFirst(audio.path.count + 1)
            let isSealed = url.lastPathComponent.hasSuffix(".flac.ksv")
            guard isSealed || url.pathExtension == "flac" else { continue }
            let target = out.appendingPathComponent("audio").appendingPathComponent(isSealed ? String(relative.dropLast(4)) : String(relative))
            try? manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let raw = try? Data(contentsOf: url), let plain = isSealed ? ChatVault.open(raw) : raw else { result.unreadable += 1; continue }
            if plain.prefix(4) == Data("caff".utf8) {
                if writeFLAC(fromCAF: plain, to: target) { result.audio += 1 } else { result.unreadable += 1 }
            } else {
                // 2.0.0b9 までの FLAC をそのまま封じたもの
                if (try? plain.write(to: target)) != nil { result.audio += 1 } else { result.unreadable += 1 }
            }
        }
        return result
    }

    private final class MemoryFile {
        let data: Data
        init(_ data: Data) { self.data = data }
    }

    /// メモリの中の CAF（FLAC）を開いて PCM に戻し、FLAC のファイルに書く
    static func writeFLAC(fromCAF caf: Data, to url: URL) -> Bool {
        let memory = MemoryFile(caf)
        let box = Unmanaged.passRetained(memory)
        defer { box.release() }
        let read: AudioFile_ReadProc = { client, position, requestCount, buffer, actualCount in
            let file = Unmanaged<MemoryFile>.fromOpaque(client).takeUnretainedValue()
            let start = Int(position)
            let n = max(0, min(Int(requestCount), file.data.count - start))
            if n > 0 { file.data.withUnsafeBytes { memcpy(buffer, $0.baseAddress! + start, n) } }
            actualCount.pointee = UInt32(n)
            return noErr
        }
        let getSize: AudioFile_GetSizeProc = { client in Int64(Unmanaged<MemoryFile>.fromOpaque(client).takeUnretainedValue().data.count) }
        var fileID: AudioFileID?
        guard AudioFileOpenWithCallbacks(box.toOpaque(), read, nil, getSize, nil, kAudioFileCAFType, &fileID) == noErr, let fileID else { return false }
        defer { AudioFileClose(fileID) }
        var reader: ExtAudioFileRef?
        guard ExtAudioFileWrapAudioFileID(fileID, false, &reader) == noErr, let reader else { return false }
        defer { ExtAudioFileDispose(reader) }
        var client = AudioStreamBasicDescription(
            mSampleRate: 16000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        let size = UInt32(MemoryLayout.size(ofValue: client))
        guard ExtAudioFileSetProperty(reader, kExtAudioFileProperty_ClientDataFormat, size, &client) == noErr else { return false }
        var format = AudioStreamBasicDescription(
            mSampleRate: 16000, mFormatID: kAudioFormatFLAC, mFormatFlags: kAppleLosslessFormatFlag_16BitSourceData,
            mBytesPerPacket: 0, mFramesPerPacket: 0, mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        var writer: ExtAudioFileRef?
        guard ExtAudioFileCreateWithURL(url as CFURL, kAudioFileFLACType, &format, nil, AudioFileFlags.eraseFile.rawValue, &writer) == noErr,
              let writer else { return false }
        defer { ExtAudioFileDispose(writer) }
        guard ExtAudioFileSetProperty(writer, kExtAudioFileProperty_ClientDataFormat, size, &client) == noErr else { return false }
        var buffer = [Int16](repeating: 0, count: 8192)
        while true {
            var frames = UInt32(buffer.count)
            let status = buffer.withUnsafeMutableBytes { raw -> OSStatus in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                return ExtAudioFileRead(reader, &frames, &list)
            }
            guard status == noErr else { return false }
            if frames == 0 { break }
            let wrote = buffer.withUnsafeMutableBytes { raw -> OSStatus in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 2, mData: raw.baseAddress))
                return ExtAudioFileWrite(writer, frames, &list)
            }
            guard wrote == noErr else { return false }
        }
        return true
    }

    /// 設定の「書き出す…」: フォルダを選んで書き出し、結果を返す（やめたら nil）
    static func chooseAndExport(from data: URL) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "ここに書き出す"
        panel.message = "録音と認識結果を、選んだフォルダに書き出します。書き出したファイルは暗号化されません"
        guard panel.runModal() == .OK, let folder = panel.url else { return nil }
        let out = folder.appendingPathComponent("KoeSama data " + History.stamp(Date()).replacingOccurrences(of: ":", with: ""), isDirectory: true)
        let result = export(from: data, to: out)
        NSWorkspace.shared.activateFileViewerSelecting([out])
        return "記録 \(result.lines)行・音声 \(result.audio)件を書き出しました" + (result.unreadable > 0 ? "（開けないもの \(result.unreadable)件）" : "")
    }
}
