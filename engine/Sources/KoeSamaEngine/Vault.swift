// 開発者向けの録音（data/）を封じる（2.0.0b10）。
// アプリの ChatVault と同じ形: ファイルは "KSV1" ＋ AES-GCM の combined、記録の1行は "S1:" ＋ その base64。
// 鍵はアプリがキーチェーンから読み、保存がオンの時だけ "saving" の頼みに入れて渡す（標準入力のパイプ。ファイルには書かない）。
// 鍵が無い時は保存しない（平文に戻さない）。
import AudioToolbox
import CryptoKit
import Foundation

public enum EngineVault {
    static let magic = Data("KSV1".utf8)
    public static let linePrefix = "S1:"
    /// 封じたファイルの名前の後ろに付ける
    public static let fileSuffix = ".ksv"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: SymmetricKey?

    public static var key: SymmetricKey? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }

    /// base64 の鍵（32バイト）を受け取る。形が違えば鍵を外す
    public static func setKey(base64: String?) {
        guard let base64, let data = Data(base64Encoded: base64), data.count == 32 else { key = nil; return }
        key = SymmetricKey(data: data)
    }

    public static func seal(_ plain: Data) -> Data? {
        guard let key, let box = try? AES.GCM.seal(plain, using: key), let combined = box.combined else { return nil }
        return magic + combined
    }

    public static func open(_ data: Data) -> Data? {
        guard data.prefix(magic.count) == magic else { return data }  // 2.0.0b9 までの平文
        guard let key, let box = try? AES.GCM.SealedBox(combined: data.dropFirst(magic.count)) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }

    public static func sealLine(_ line: String) -> String? {
        seal(Data(line.utf8)).map { linePrefix + $0.base64EncodedString() }
    }

    /// 封じた行を開く。平文の行はそのまま。開けなければ nil
    public static func openLine(_ line: String) -> String? {
        guard line.hasPrefix(linePrefix) else { return line }
        guard let data = Data(base64Encoded: String(line.dropFirst(linePrefix.count))), let plain = open(data) else { return nil }
        return String(decoding: plain, as: UTF8.self)
    }
}

enum VaultError: Error { case noKey }

// MARK: FLAC をメモリの中で作る（平文の音声ファイルを書かないため）
// 入れ物は CAF（中身の符号は FLAC）。FLAC の入れ物は、メモリに書く形（AudioFileInitializeWithCallbacks）だと
// ExtAudioFile が受けつけない（kExtAudioFileProperty_ClientDataFormat が -50）。CAF なら通る（2026-12-21 に試した）。
// 学習の道具が読む .flac には、アプリの「書き出す…」で変える

private final class MemoryFile {
    var data = Data()
}

/// 16kHz・モノラル・16bit を、FLAC で符号化した CAF としてメモリの中で作る（writeFLAC と同じ値の丸め）
func flacData(_ audio: [Float]) throws -> Data {
    let memory = MemoryFile()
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
    let write: AudioFile_WriteProc = { client, position, requestCount, buffer, actualCount in
        let file = Unmanaged<MemoryFile>.fromOpaque(client).takeUnretainedValue()
        let start = Int(position)
        let n = Int(requestCount)
        if file.data.count < start + n { file.data.append(Data(count: start + n - file.data.count)) }
        file.data.withUnsafeMutableBytes { memcpy($0.baseAddress! + start, buffer, n) }
        actualCount.pointee = requestCount
        return noErr
    }
    let getSize: AudioFile_GetSizeProc = { client in
        Int64(Unmanaged<MemoryFile>.fromOpaque(client).takeUnretainedValue().data.count)
    }
    let setSize: AudioFile_SetSizeProc = { client, size in
        let file = Unmanaged<MemoryFile>.fromOpaque(client).takeUnretainedValue()
        let n = Int(size)
        if n < file.data.count { file.data.removeSubrange(n...) } else if n > file.data.count { file.data.append(Data(count: n - file.data.count)) }
        return noErr
    }
    var format = AudioStreamBasicDescription(
        mSampleRate: Double(sampleRate), mFormatID: kAudioFormatFLAC, mFormatFlags: kAppleLosslessFormatFlag_16BitSourceData,
        mBytesPerPacket: 0, mFramesPerPacket: 0, mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
    var fileID: AudioFileID?
    var status = AudioFileInitializeWithCallbacks(box.toOpaque(), read, write, getSize, setSize, kAudioFileCAFType, &format, [], &fileID)
    guard status == noErr, let fileID else { throw StoreError.audio(status) }
    var ext: ExtAudioFileRef?
    status = ExtAudioFileWrapAudioFileID(fileID, true, &ext)
    guard status == noErr, let ext else { AudioFileClose(fileID); throw StoreError.audio(status) }
    var client = AudioStreamBasicDescription(
        mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    status = ExtAudioFileSetProperty(ext, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout.size(ofValue: client)), &client)
    guard status == noErr else { ExtAudioFileDispose(ext); AudioFileClose(fileID); throw StoreError.audio(status) }
    var pcm = audio.map { x -> Int16 in
        let v = (Double(x) * 32767.0).rounded()
        return Int16(max(-32768, min(32767, v)))
    }
    let count = pcm.count
    var writeStatus = noErr
    pcm.withUnsafeMutableBytes { raw in
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
        writeStatus = ExtAudioFileWrite(ext, UInt32(count), &list)
    }
    ExtAudioFileDispose(ext)  // ここで書き終わる（見出しの書き直しを含む）
    AudioFileClose(fileID)
    for i in pcm.indices { pcm[i] = 0 }
    guard writeStatus == noErr else { throw StoreError.audio(writeStatus) }
    return memory.data
}

/// 音声を封じて url（名前.flac.ksv。中身は FLAC の CAF）に書く。鍵が無ければ書かない
func writeSealedFLAC(_ audio: [Float], to url: URL) throws {
    var flac = try flacData(audio)
    defer { flac.resetBytes(in: 0 ..< flac.count) }
    guard let sealed = EngineVault.seal(flac) else { throw VaultError.noKey }
    try sealed.write(to: url, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

// MARK: 確かめ用

/// koesama-engine store-check <フォルダ>: 試験の鍵で Store に書き、封じてあるか、開くと FLAC と記録に戻るかを確かめる。
/// 開いた FLAC は <フォルダ>/opened.flac に書く（afinfo で確かめるため。確かめ用のフォルダだけ）
public func storeCheck(_ dir: URL) -> Bool {
    let manager = FileManager.default
    try? manager.removeItem(at: dir)
    var ok = true
    func expect(_ cond: Bool, _ what: String) { print((cond ? "OK " : "NG ") + what); if !cond { ok = false } }
    let audio = (0 ..< 16000).map { Float(sin(Double($0) * 2 * .pi * 440 / 16000) * 0.3) }
    EngineVault.key = nil
    let none = Store(dataDir: dir)
    expect((try? none.save(audio, Reading(text: "鍵なし", plain: "", boosted: "", seconds: 0), startSeconds: 0, polished: nil)) == nil
           && !manager.fileExists(atPath: dir.appendingPathComponent("log.jsonl").path), "鍵が無い時は何も書かない")
    // KOESAMA_STORE_KEY（base64）: アプリの書き出しを試す時に、アプリの試験の鍵と合わせる
    EngineVault.setKey(base64: ProcessInfo.processInfo.environment["KOESAMA_STORE_KEY"] ?? Data(repeating: 7, count: 32).base64EncodedString())
    let store = Store(dataDir: dir)
    var url: URL?
    do { url = try store.save(audio, Reading(text: "封じる試験の文", plain: "", boosted: "", seconds: 0), startSeconds: 0, polished: "封じる試験の文。") } catch { print("保存の失敗: \(error)") }
    let full = try? store.saveFull(audio, threshold: 0.01)
    try? store.saveSession(raw: "ふうじる", text: "封じる試験の文。", mode: "polish", instruction: nil, style: "punct", audio: full, target: nil,
                           timing: nil, llm: nil, screenWords: nil, language: "ja", version: "test")
    expect(url?.lastPathComponent.hasSuffix(".flac.ksv") ?? false, "音声は .flac.ksv")
    let sealed = url.flatMap { try? Data(contentsOf: $0) } ?? Data()
    expect(sealed.prefix(4) == EngineVault.magic && sealed.range(of: Data("caff".utf8)) == nil, "音声は封じてある（CAF の頭が見えない）")
    let flac = EngineVault.open(sealed) ?? Data()
    expect(flac.prefix(4) == Data("caff".utf8), "開くと FLAC の CAF（\(flac.count)バイト）")
    try? flac.write(to: dir.appendingPathComponent("opened.caf"))
    for name in logNames {
        let text = (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? ""
        let lines = text.split(separator: "\n").map(String.init)
        expect(!lines.isEmpty && lines.allSatisfy { $0.hasPrefix(EngineVault.linePrefix) } && !text.contains("封じる"), "\(name) の行は封じてある")
        let opened = lines.compactMap(EngineVault.openLine)
        expect(opened.count == lines.count && opened.allSatisfy { $0.contains("封じる試験の文") }, "\(name) の行を開ける")
    }
    expect(prune(days: 1, dataDir: dir) == 0, "日数で消す時も、封じた行の時刻を読める（今日の分は残す）")
    // 2.0.0b9 までの平文
    let old = dir.appendingPathComponent("old", isDirectory: true)
    try? manager.createDirectory(at: old.appendingPathComponent("audio/2026-11-01"), withIntermediateDirectories: true)
    try? Data(#"{"time":"2026-11-01T10:00:00","text":"古い平文"}"#.utf8 + Data("\n".utf8)).write(to: old.appendingPathComponent("sessions.jsonl"))
    try? Data("fLaC-old-audio".utf8).write(to: old.appendingPathComponent("audio/2026-11-01/100000_full.flac"))
    expect(sealOldData(old) == 2, "平文の記録の行と音声を封じる")
    let oldText = (try? String(contentsOf: old.appendingPathComponent("sessions.jsonl"), encoding: .utf8)) ?? ""
    let oldAudio = try? Data(contentsOf: old.appendingPathComponent("audio/2026-11-01/100000_full.flac.ksv"))
    expect(oldText.hasPrefix(EngineVault.linePrefix) && !oldText.contains("古い平文")
           && !manager.fileExists(atPath: old.appendingPathComponent("audio/2026-11-01/100000_full.flac").path)
           && oldAudio.flatMap(EngineVault.open) == Data("fLaC-old-audio".utf8), "封じた後に平文が残らず、開くと元に戻る")
    expect(sealOldData(old) == 0, "2回目は何もしない")
    EngineVault.key = nil
    return ok
}

/// 2.0.0b9 までの平文の記録（data/）を封じる: 記録の行と、audio/ の .flac（中身はそのまま FLAC で封じて .flac.ksv に）。
/// 書くのはエンジンだけなので、鍵を受け取った時にエンジンで行う（アプリと書き足しがぶつからない）。封じた数を返す
@discardableResult
public func sealOldData(_ dataDir: URL) -> Int {
    guard EngineVault.key != nil else { return 0 }
    let manager = FileManager.default
    var count = 0
    for name in logNames {
        let url = dataDir.appendingPathComponent(name)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard lines.contains(where: { !$0.hasPrefix(EngineVault.linePrefix) }) else { continue }
        var out: [String] = []
        for line in lines {
            if line.hasPrefix(EngineVault.linePrefix) { out.append(line); continue }
            guard let sealed = EngineVault.sealLine(line) else { return count }
            out.append(sealed)
            count += 1
        }
        try? (out.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    let audio = dataDir.appendingPathComponent("audio")
    let files = (manager.enumerator(at: audio, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
    for url in files where url.pathExtension == "flac" {
        guard let data = try? Data(contentsOf: url), let sealed = EngineVault.seal(data) else { continue }
        let target = url.appendingPathExtension(String(EngineVault.fileSuffix.dropFirst()))
        if (try? sealed.write(to: target, options: .atomic)) != nil {
            try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            try? manager.removeItem(at: url)
            count += 1
        }
    }
    return count
}
