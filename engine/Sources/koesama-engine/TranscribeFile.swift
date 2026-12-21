// koesama-engine transcribe-file <16kHz の WAV か PCM> <結果.json> [--tier 段|none] [--vocab vocab.txt] [--progress] [--resources 部品] [--style punct|clean]
// ファイルの文字起こし（FileJob）を1本通す。アプリは音声入力のエンジンとは別のプロセスとして動かす（0.12.0）:
// 止める時はプロセスを終わらせ、音声入力の間は一時停止させる（音声入力を待たせない）。
// --progress: 標準出力に、進み具合を1行の JSON で書く（{"type":"progress",...}、最後に {"type":"done"}）。
// 時間とメモリも結果に入れる（0.12.0 の測定にも使った）
// 音声に「-」: 標準入力から 16kHz・16bit の PCM を終わりまで読む。結果に「-」: 結果を標準出力に {"type":"result",...} の1行で書く（2.0.0b10）。
//   この時は途中の文章のファイル（.partial.txt）も書かず、進み具合の行に "partial" を入れる。平文の一時ファイルを作らないため
import Darwin
import Foundation
import KoeSamaEngine
import MLX

/// このプロセスが今使っているメモリ（アクティビティモニタの「メモリ」と同じ phys_footprint）
func footprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
}

func transcribeFile(_ args: ArraySlice<String>) throws -> Int32 {
    var rest = Array(args)
    var positional: [String] = []
    var tier = "auto"
    var progressLines = false
    var resources: URL?
    var style = "punct"
    var blockChars = 450
    var chunkSeconds = 30.0
    var vocabURL: URL? = koesamaHome.appendingPathComponent("vocab.txt")
    // 引数の順は問わない（アプリの開発の形は、先に --resources を付ける）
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
        case "--progress": progressLines = true
        case "--resources": resources = URL(fileURLWithPath: try value())
        case "--style": style = try value()
        case "--block": blockChars = Int(try value()) ?? blockChars
        case "--chunk": chunkSeconds = Double(try value()) ?? chunkSeconds
        default:
            guard !name.hasPrefix("--") else { throw ArgumentError(message: "知らない引数: \(name)") }
            positional.append(name)
        }
    }
    guard positional.count == 2 else {
        say("使い方: koesama-engine transcribe-file <音声> <結果.json> [--tier 段|none] [--vocab vocab.txt] [--progress]")
        return 2
    }
    let fromStdin = positional[0] == "-"
    let toStdout = positional[1] == "-"
    let input = URL(fileURLWithPath: positional[0])
    let output = URL(fileURLWithPath: positional[1])
    // 標準出力は進み具合の JSON 専用（部品が何か書いても混ざらないよう、ファイル記述子1を標準エラーへ向ける）
    let jsonFD = dup(1)
    dup2(2, 1)
    let out = FileHandle(fileDescriptor: jsonFD, closeOnDealloc: true)
    func emit(_ object: [String: Any]) {
        guard progressLines, let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        out.write(data + Data("\n".utf8))
    }
    // 外部の LLM は使わない（ファイルの文字起こしは、すべてこの Mac の中）。外部を選んでいる時は手元の段で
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
    let began = Date()
    let base = footprint()
    let vocabulary = try vocabURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? try loadVocabulary($0, extra: [], alpha: 2.0) : nil }
    let recognizer = try Recognizer(modelDirectory: modelPath("Haas-ja-v1.0-mlx"), vocabulary: vocabulary)
    recognizer.warmUp()
    var polisher: Polisher?
    emit(["type": "progress", "stage": "load", "done": 0, "total": 1, "latest": ""])
    if tier != "none" {
        if let llm = LLMTier.model(for: tier), FileManager.default.fileExists(atPath: llm.appendingPathComponent("config.json").path) {
            polisher = try Polisher(modelDirectory: llm, readings: readings)
            try polisher?.warmUp()
        } else {
            say("整えのモデルがありません（\(tier)）。認識のままで書き起こします")
        }
    }
    let loaded = Date().timeIntervalSince(began)
    let afterLoad = footprint()
    let audio: [Float]
    if fromStdin {
        var data = FileHandle.standardInput.readDataToEndOfFile()
        audio = pcm16(data)
        data.resetBytes(in: 0 ..< data.count)
    } else {
        audio = try loadPCM16(input)
    }
    let partial = output.deletingPathExtension().appendingPathExtension("partial.txt")
    let job = FileJob(audio: audio, recognizer: recognizer, polisher: polisher, words: FileJob.words(vocabulary), style: style,
                      blockChars: blockChars, chunkSeconds: chunkSeconds)
    say(String(format: "音声 %.1f分、区間 %d", job.seconds / 60, job.spans.count))
    var peak = footprint()
    var readPeak: UInt64 = 0
    let work = Date()
    var readDone: Double?
    while job.step() {
        peak = max(peak, footprint())
        if job.stage == .read { readPeak = max(readPeak, footprint()) }
        if job.stage != .read && readDone == nil { readDone = Date().timeIntervalSince(work) }
        let (done, total) = job.progress
        if done % 10 == 0 { say("\(done)/\(total)") }
        // 途中までの文章を毎回書いておく（アプリが止めた時に、そこまでを残す）
        if progressLines && !toStdout { try? job.partialText.write(to: partial, atomically: true, encoding: .utf8) }
        var line: [String: Any] = ["type": "progress", "stage": job.stage.rawValue, "done": done, "total": total, "latest": job.latest,
                                   "polish": polisher != nil]
        if toStdout { line["partial"] = job.partialText }
        emit(line)
    }
    peak = max(peak, footprint())
    let total = Date().timeIntervalSince(work)
    let readTime = readDone ?? total
    func mb(_ value: UInt64) -> Int { Int(value / 1_048_576) }
    let report: [String: Any] = [
        "audio_minutes": job.seconds / 60, "spans": job.spans.count, "paragraphs": job.paragraphs.count,
        "load_seconds": loaded, "read_seconds": readTime, "polish_seconds": total - readTime, "total_seconds": total,
        "realtime_factor": total / job.seconds,
        "memory_mb": ["before_load": mb(base), "after_load": mb(afterLoad), "peak_read": mb(readPeak), "peak": mb(peak),
                      "mlx_peak": Memory.peakMemory / 1_048_576],
        "rejected": job.paragraphs.filter { !$0.accepted }.count, "broken_ends": job.brokenEnds,
        "span_seconds": job.spans.map { Double($0.1 - $0.0) / 16000 },
        "read_step_seconds": job.readSeconds, "polish_step_seconds": job.polishSeconds,
        "parts": job.parts,
        "paragraphs_detail": job.paragraphs.map { ["start": $0.start, "raw": $0.raw, "text": $0.text, "accepted": $0.accepted] },
        "text": job.text,
    ]
    if toStdout {
        var line = report
        line["type"] = "result"
        let data = try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes])
        out.write(data + Data("\n".utf8))
    } else {
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: output)
    }
    emit(["type": "done"])
    say(String(format: "できました: %.0f秒（実時間の %.2f 倍）、メモリの最大 %dMB", total, total / job.seconds, mb(peak)))
    return 0
}
