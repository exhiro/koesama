// koesama-engine transcribe-stream [--tier 段|none] [--vocab vocab.txt] [--no-vocab] [--resources 部品] [--style punct|clean]
// 録音の文字起こし（2.0.0b10）: 音声も文字も、ディスクに書かない。
// 機密の高い録音（会議・面談）を扱う前提で、平文の音声・途中の文章・結果のファイルを作らない（transcribe-file は WAV と JSON を書く）。
//
// 標準入力: 枠を並べる。枠 = 種類（1バイト）＋長さ（4バイト、リトルエンディアン）＋中身
//   'A' 音声: トラック（1バイト。0 = 自分、1 = 相手）＋始まりの秒（Float64、リトルエンディアン）＋16kHz・モノラル・16bit の PCM
//   'E' 終わり（標準入力が閉じても終わり）
// 標準出力: 1行ずつの JSON
//   {"type":"ready"}  読み込みが済んだ
//   {"type":"piece","seq":n,"track":t,"start":秒,"seconds":長さ,"raw":認識,"text":整えた文,"accepted":真偽}
//   {"type":"done"}
// 標準エラーには数だけを書き、文章は書かない（ログに残さない）
import Darwin
import Foundation
import KoeSamaEngine
import MLX

/// 標準入力から n バイトちょうどを読む。途中で閉じたら nil
private func readExactly(_ n: Int) -> Data? {
    var data = Data()
    while data.count < n {
        guard let chunk = try? FileHandle.standardInput.read(upToCount: n - data.count), !chunk.isEmpty else { return nil }
        data.append(chunk)
    }
    return data
}

/// 枠の中身の上限（10分の PCM でも 19MB。それを大きく超えるものは壊れた入力とみなす）
private let maxFrameBytes = 64 * 1_048_576

struct StreamPiece {
    let track: Int
    let start: Double
    let audio: [Float]
}

/// 'A' の中身を読む。形が合わなければ nil
func parseStreamAudio(_ payload: Data) -> StreamPiece? {
    guard payload.count >= 9, (payload.count - 9) % 2 == 0 else { return nil }
    return payload.withUnsafeBytes { raw -> StreamPiece in
        let track = Int(raw.load(fromByteOffset: 0, as: UInt8.self))
        let start = Double(bitPattern: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 1, as: UInt64.self)))
        let count = (payload.count - 9) / 2
        var audio = [Float](repeating: 0, count: count)
        for i in 0 ..< count {
            audio[i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: 9 + 2 * i, as: Int16.self))) / 32768
        }
        return StreamPiece(track: track, start: start, audio: audio)
    }
}

func transcribeStream(_ args: ArraySlice<String>) throws -> Int32 {
    var rest = Array(args)
    var tier = "auto"
    var resources: URL?
    var style = "punct"
    var vocabURL: URL? = koesamaHome.appendingPathComponent("vocab.txt")
    while !rest.isEmpty {
        let name = rest.removeFirst()
        func value() throws -> String {
            guard !rest.isEmpty else { throw ArgumentError(message: "\(name) の値がありません") }
            return rest.removeFirst()
        }
        switch name {
        case "--tier": tier = try value()
        case "--vocab": vocabURL = URL(fileURLWithPath: try value())
        case "--no-vocab": vocabURL = nil
        case "--resources": resources = URL(fileURLWithPath: try value())
        case "--style": style = try value()
        default: throw ArgumentError(message: "知らない引数: \(name)")
        }
    }
    // 標準出力は JSON 専用（部品が何か書いても混ざらないよう、ファイル記述子1を標準エラーへ向ける）
    let jsonFD = dup(1)
    dup2(2, 1)
    let out = FileHandle(fileDescriptor: jsonFD, closeOnDealloc: true)
    func emit(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        out.write(data + Data("\n".utf8))
    }
    // 外部の LLM は使わない（録音の文字起こしは、すべてこの Mac の中）
    if tier.hasPrefix("remote:") { tier = "auto" }
    let folders = resourceFolders(resources)
    guard let metallib = findResource(nil, env: "KOESAMA_METALLIB", names: metallibNames(), folders: folders) else {
        say("mlx.metallib がありません")
        return 1
    }
    GPU.metallib = metallib
    var sudachi: Sudachi?
    if let dic = findResource(nil, env: "KOESAMA_SUDACHI_DICT", names: ["system.dic", "sudachidict/system.dic"], folders: folders) {
        sudachi = Sudachi(dictionary: dic)
    }
    let readings = Readings(sudachi)
    let vocabulary = try vocabURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? try loadVocabulary($0, extra: [], alpha: 2.0) : nil }
    let words = FileJob.words(vocabulary)
    let recognizer = try Recognizer(modelDirectory: modelPath("Haas-ja-v1.0-mlx"), vocabulary: vocabulary)
    recognizer.warmUp()
    var polisher: Polisher?
    if tier != "none" {
        if let llm = LLMTier.model(for: tier), FileManager.default.fileExists(atPath: llm.appendingPathComponent("config.json").path) {
            polisher = try Polisher(modelDirectory: llm, readings: readings)
            try polisher?.warmUp()
        } else {
            say("整えのモデルがありません（\(tier)）。認識のままで書き起こします")
        }
    }
    emit(["type": "ready", "polish": polisher != nil])

    var seq = 0
    var lastText: [Int: String] = [:]  // トラックごとの直前の文（整えの「直前」に渡す）
    while let head = readExactly(5) {
        let kind = head[head.startIndex]
        let length = head.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 1, as: UInt32.self))) }
        if kind == UInt8(ascii: "E") { break }
        guard length <= maxFrameBytes, var payload = readExactly(length) else {
            say("入力が途中で切れたか、大きすぎます")
            break
        }
        defer { payload.resetBytes(in: 0 ..< payload.count) }  // 読み終えた音声はメモリでも消しておく
        guard kind == UInt8(ascii: "A") else {
            say("知らない枠: \(kind)")
            continue
        }
        guard var piece = parseStreamAudio(payload) else {
            say("音声の枠の形が合いません")
            continue
        }
        let seconds = Double(piece.audio.count) / Double(sampleRate)
        let raw = recognizer.read(piece.audio).text.trimmingCharacters(in: .whitespacesAndNewlines)
        piece = StreamPiece(track: piece.track, start: piece.start, audio: [])
        var text = raw
        var accepted = false
        if let polisher, !raw.isEmpty {
            let context = FileJob.tailText(lastText[piece.track] ?? "", sentences: 2, limit: 120)
            if let result = try? polisher.polish(raw, style: style, words: words, context: context), result.accepted {
                text = result.text
                accepted = true
            }
        }
        if !text.isEmpty { lastText[piece.track] = text }
        emit(["type": "piece", "seq": seq, "track": piece.track, "start": piece.start, "seconds": seconds,
              "raw": raw, "text": text, "accepted": accepted])
        say(String(format: "区間 %d（%.1f秒）", seq, seconds))
        seq += 1
    }
    emit(["type": "done"])
    return 0
}
