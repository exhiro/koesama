// 録音の記録: フレーズごとに音声（FLAC）と認識結果を data/ に貯める。Python の store.py を写したもの。
// 設定の「開発者向け」で保存をオンにした時だけ使う（既定はオフ）。
// 2.0.0b10: 音声は封じた FLAC（名前.flac.ksv）、記録は1行ずつ封じる（Vault.swift）。鍵が無い時は保存しない
import AudioToolbox
import Foundation

public let sampleRate = 16000

/// 16kHz・モノラル・16bit の FLAC に書く（soundfile の subtype="PCM_16" と同じ値の丸め）
func writeFLAC(_ audio: [Float], to url: URL) throws {
    var format = AudioStreamBasicDescription(
        mSampleRate: Double(sampleRate), mFormatID: kAudioFormatFLAC, mFormatFlags: kAppleLosslessFormatFlag_16BitSourceData,
        mBytesPerPacket: 0, mFramesPerPacket: 0, mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
    var file: ExtAudioFileRef?
    var status = ExtAudioFileCreateWithURL(url as CFURL, kAudioFileFLACType, &format, nil, AudioFileFlags.eraseFile.rawValue, &file)
    guard status == noErr, let file else { throw StoreError.audio(status) }
    defer { ExtAudioFileDispose(file) }
    var client = AudioStreamBasicDescription(
        mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    status = ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout.size(ofValue: client)), &client)
    guard status == noErr else { throw StoreError.audio(status) }
    // libsndfile と同じく、1.0 を 32767 にして四捨五入する（はみ出しは切り詰める）
    var pcm = audio.map { x -> Int16 in
        let v = (Double(x) * 32767.0).rounded()
        return Int16(max(-32768, min(32767, v)))
    }
    let count = pcm.count
    try pcm.withUnsafeMutableBytes { raw in
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
        let status = ExtAudioFileWrite(file, UInt32(count), &list)
        if status != noErr { throw StoreError.audio(status) }
    }
}

enum StoreError: Error { case audio(OSStatus) }

/// 「2026-11-26T15:30:12」の形の今の時刻（Python の datetime.now().isoformat(timespec="seconds")）
func isoNow(_ date: Date = Date()) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    return f.string(from: date)
}

public final class Store {
    let dataDir: URL
    let source: String
    let session: String
    let audioDir: URL
    var count = 0

    public init(dataDir: URL, source: String = "app", now: Date = Date()) {
        self.dataDir = dataDir
        self.source = source
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HHmmss"
        let base = f.string(from: now)
        f.dateFormat = "yyyy-MM-dd"
        audioDir = dataDir.appendingPathComponent("audio").appendingPathComponent(f.string(from: now))
        // 同じ秒に始まった録音がもうあれば、名前の後ろに番号を付ける（同じ名前で上書きしないように）
        let clock = String(base.split(separator: "_")[1])
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: audioDir.path)) ?? []
        var name = base, n = 1
        func taken(_ c: String) -> Bool { existing.contains { $0.hasPrefix(c + "_") } }
        while taken(n == 1 ? clock : "\(clock)-\(n)") { n += 1 }
        if n > 1 { name = "\(base)-\(n)" }
        session = name
    }

    var clock: String { String(session.split(separator: "_")[1]) }

    func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    @discardableResult
    func save(_ audio: [Float], _ reading: Reading, startSeconds: Double, polished: String?) throws -> URL {
        guard EngineVault.key != nil else { throw VaultError.noKey }
        count += 1
        try makeFolder(audioDir)
        // 記録には今までと同じ .flac の場所を書く（書き出した先がその形になる）。置くのは .flac.ksv
        let name = String(format: "%@_%03d.flac", clock, count)
        let url = audioDir.appendingPathComponent(name + EngineVault.fileSuffix)
        try writeSealedFLAC(audio, to: url)
        let record: JSON = .object([
            ("id", .string(String(format: "%@_%03d", session, count))),
            ("time", .string(isoNow())),
            ("source", .string(source)),
            ("audio", .string("audio/\(audioDir.lastPathComponent)/\(name)")),
            ("start", .double(pyRound(startSeconds, 2))),
            ("seconds", .double(pyRound(Double(audio.count) / Double(sampleRate), 2))),
            ("text", .string(reading.text)),
            ("plain", .string(reading.plain)),
            ("boosted", .string(reading.boosted)),
            ("polished", JSON(polished)),
            ("corrected", .null),
        ])
        try appendLine(record.text, to: dataDir.appendingPathComponent("log.jsonl"))
        return url
    }

    /// 録音1回分の音声をまるごと保存する
    func saveFull(_ audio: [Float], threshold: Double) throws -> JSON {
        guard EngineVault.key != nil else { throw VaultError.noKey }
        try makeFolder(audioDir)
        let name = "\(clock)_full.flac"
        try writeSealedFLAC(audio, to: audioDir.appendingPathComponent(name + EngineVault.fileSuffix))
        return .object([
            ("path", .string("audio/\(audioDir.lastPathComponent)/\(name)")),
            ("seconds", .double(pyRound(Double(audio.count) / Double(sampleRate), 2))),
            ("silence_rms", .double(pyRound(threshold, 4))),
        ])
    }

    func saveSession(raw: String, text: String, mode: String, instruction: String?, style: String, audio: JSON?, target: String?,
                     timing: JSON?, llm: String?, screenWords: Int?, language: String, version: String?) throws {
        let record: JSON = .object([
            ("session", .string(session)),
            ("time", .string(isoNow())),
            ("phrases", .int(count)),
            ("raw", .string(raw)),
            ("text", .string(text)),
            ("mode", .string(mode)),
            ("style", .string(style)),
            ("instruction", JSON(instruction)),
            ("target", JSON(target)),
            ("full_audio", audio ?? .null),
            ("timing", timing ?? .null),
            ("corrected", .null),
            ("llm", JSON(llm)),
            ("screen_words", screenWords.map { .int($0) } ?? .null),
            ("language", .string(language)),
            ("version", JSON(version)),
        ])
        try makeFolder(dataDir)
        writeGuide(dataDir)
        try appendLine(record.text, to: dataDir.appendingPathComponent("sessions.jsonl"))
    }
}

/// 記録の1行を封じて書き足す。鍵が無ければ書かない
func appendLine(_ line: String, to url: URL) throws {
    guard let sealed = EngineVault.sealLine(line) else { throw VaultError.noKey }
    let data = Data((sealed + "\n").utf8)
    if let handle = try? FileHandle(forWritingTo: url) {
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    } else {
        try data.write(to: url)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

let logNames = ["log.jsonl", "sessions.jsonl"]

/// 保存先のフォルダに、中身の説明（README.md）を置く。内容が変わっていれば書き直す
func writeGuide(_ dataDir: URL) {
    let url = dataDir.appendingPathComponent("README.md")
    if (try? String(contentsOf: url, encoding: .utf8)) != dataGuide {
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try? dataGuide.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// days 日より前の録音と認識結果を消す。消した音声フォルダと記録の行の数を返す
@discardableResult
func prune(days: Int, dataDir: URL, now: Date = Date()) -> Int {
    if days <= 0 { return 0 }
    let cutoff = now.addingTimeInterval(-Double(days) * 86400)
    let day = DateFormatter()
    day.locale = Locale(identifier: "en_US_POSIX")
    day.dateFormat = "yyyy-MM-dd"
    let cutoffDay = day.string(from: cutoff)
    var removed = 0
    let audio = dataDir.appendingPathComponent("audio")
    if let folders = try? FileManager.default.contentsOfDirectory(at: audio, includingPropertiesForKeys: [.isDirectoryKey]) {
        for folder in folders {
            // 知らない名前のものは触らない（2026-11-26 の形だけ）
            guard let date = day.date(from: folder.lastPathComponent), day.string(from: date) == folder.lastPathComponent else { continue }
            var isDir: ObjCBool = false
            if folder.lastPathComponent < cutoffDay, FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue {
                try? FileManager.default.removeItem(at: folder)
                removed += 1
            }
        }
    }
    let limit = isoNow(cutoff)
    for name in logNames {
        let url = dataDir.appendingPathComponent(name)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
        let lines = Py.splitlines(text)
        let kept = lines.filter { line in
            let time = EngineVault.openLine(line).flatMap { try? JSON.parse($0) }?["time"]?.string ?? ""
            return time.isEmpty || !Py.less(time.scalars, limit.scalars)
        }
        if kept.count != lines.count {
            removed += lines.count - kept.count
            let temporary = url.deletingPathExtension().appendingPathExtension("tmp")
            try? kept.map { $0 + "\n" }.joined().write(to: temporary, atomically: false, encoding: .utf8)
            _ = try? FileManager.default.replaceItemAt(url, withItemAt: temporary)
        }
    }
    return removed
}

/// 録音と認識結果をすべて消す（設定の「今すぐ全部消す」）
func wipe(_ dataDir: URL) {
    try? FileManager.default.removeItem(at: dataDir.appendingPathComponent("audio"))
    for name in logNames { try? FileManager.default.removeItem(at: dataDir.appendingPathComponent(name)) }
}

let dataGuide = """
# このフォルダについて

KoeSama（音声入力アプリ）が、設定の「開発者向け」→「録音と認識結果を保存する」がオンの間に保存した記録です。
この Mac の外へは送っていません。消したいときは、設定の「今すぐ全部消す」か、このフォルダを消してください。
自分で、または AI に読ませて、「設定を変える前と後でどう変わったか」「どんな聞き違いが多いか」を調べるのに使えます。

2.0.0b10 から、音声（`.flac.ksv`）と記録の各行（`S1:` で始まる）は暗号化してあります（チャットと同じ鍵）。
読むときは、設定の「開発者向け: 録音の保存」→「書き出す…」で、選んだフォルダに平文で書き出してください。
書き出した先は、下の形（`.flac` と平文の JSON の行）になります。

## 中身

- `audio/2026-12-01/` … その日の音声（FLAC、16kHz、モノラル）
  - `093012_001.flac` … 9時30分12秒に始めた録音の、1つ目のフレーズ（無音で区切った1区間）
  - `093012_full.flac` … その録音のまるごと（キーを押してから離すまで）
- `sessions.jsonl` … 1行が録音1回（JSON）
- `log.jsonl` … 1行がフレーズ1つ（JSON）

## sessions.jsonl の項目（録音1回）

| 項目 | 中身 |
|---|---|
| `session` | 録音の名前（`2026-12-01_093012`）。`log.jsonl` の `id` の先頭と同じ |
| `time` | 終わった日時 |
| `phrases` | フレーズの数 |
| `raw` | 音声認識がそのまま出した全文（句読点なし、整える前） |
| `text` | 入力欄に入れた文章（整えた後。指示を実行したときはその結果） |
| `mode` | `raw`（整えていない）/ `polish`（整えた）/ `command`（合言葉や数字キーの指示を実行）/ `instruct`（話した言葉を指示として実行） |
| `style` | 整え方（`punct` は句読点と明らかな誤りだけ） |
| `instruction` | 実行した指示（無ければ null） |
| `target` | 指示の対象にした、もとの文章（無ければ null） |
| `full_audio` | まるごとの音声: `path`（このフォルダからの場所）、`seconds`（長さ）、`silence_rms`（無音と見なした大きさ） |
| `timing` | 終わりの処理にかかった時間。`whole` は全文の整え直し。`chars` 字数、`seconds` 実際の秒、`estimate` 見積もり |
| `llm` | 整えに使ったモデルの名前（例 `gemma-4-12B-it-4bit`。設定の 梅・竹・松 のどれか） |
| `language` | 聞いた言語（`ja` / `en`。英語は整えを通さないので `mode` は `raw`） |
| `screen_words` | その録音で、画面から拾って使える状態だった言葉の数（画面の語がオフなら 0） |
| `version` | アプリの版 |
| `corrected` | 正しい文章を後から手で書き込むための欄（アプリは書かない。最初は null） |

古い行には `llm`、`screen_words`、`language`、`version` がありません（2026-12-01 に足した項目）。

## log.jsonl の項目（フレーズ1つ）

| 項目 | 中身 |
|---|---|
| `id` | `2026-12-01_093012_001`（録音の名前＋フレーズの番号） |
| `time` | 確定した日時 |
| `source` | `app`（アプリから）/ `mic`・`simulate`（開発用のコマンドから） |
| `audio` | そのフレーズの音声の場所 |
| `start` / `seconds` | 録音の中での始まりの秒／長さ |
| `text` | 音声認識の結果（単語帳の置き換えをした後） |
| `plain` | 単語帳を使わなかったときの結果 |
| `boosted` | 単語帳の語を聞き取りやすくした結果（置き換えの前） |
| `polished` | 整えた後の文章 |
| `corrected` | 正しい文章を後から手で書き込むための欄（最初は null） |

## 調べ方の例

- 設定を変えた前後を比べる: `sessions.jsonl` を `time` で分け、`llm` や `version` ごとに `raw` と `text` の違いを見る
- モデルを比べる: `raw` を別のモデルで整え直して、`text` と比べる（音声認識は同じなので、音声を流し直す必要はない）
- 聞き違いを探す: `raw` の中の、文として通らない言葉を拾う。正しい文章を `corrected` に書いておくと、後で正解として使える

"""
