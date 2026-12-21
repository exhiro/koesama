import Foundation
import KoeSamaEngine
import MLX

// M5 などの GPU で、float32 の行列積が TF32 に落ちないようにする（Python の haas_ja_local と同じ。設定済みなら変えない）
setenv("MLX_ENABLE_TF32", "0", 0)

let arguments = CommandLine.arguments
switch arguments.count > 1 ? arguments[1] : "" {
case "logits-compare":
    let a = Array(CommandLine.arguments.dropFirst(2))
    GPU.metallib = findResource(nil, env: "KOESAMA_METALLIB", names: metallibNames(), folders: resourceFolders(nil))
    try logitsCompare(URL(fileURLWithPath: a[0]), a[1])
case "polish-dump":
    // 2.0 の試し: koesama-engine polish-dump <LLM> <system.dic> <入力.json> <出力.json>
    let a = Array(CommandLine.arguments.dropFirst(2))
    GPU.metallib = findResource(nil, env: "KOESAMA_METALLIB", names: metallibNames(), folders: resourceFolders(nil))
    try polishDump(llm: URL(fileURLWithPath: a[0]), dictionary: URL(fileURLWithPath: a[1]), input: URL(fileURLWithPath: a[2]), output: URL(fileURLWithPath: a[3]))
case "memory-check":
    // 2.0 の試し: koesama-engine memory-check <モデル> text|vision [画像]
    let a = Array(CommandLine.arguments.dropFirst(2))
    GPU.metallib = findResource(nil, env: "KOESAMA_METALLIB", names: metallibNames(), folders: resourceFolders(nil))
    try memoryCheck(URL(fileURLWithPath: a[0]), vision: a[1] == "vision", image: a.count > 2 ? URL(fileURLWithPath: a[2]) : nil)
case "vision-check":
    // 2.0 の試し: koesama-engine vision-check <モデル> <画像> <質問>
    let a = Array(CommandLine.arguments.dropFirst(2))
    GPU.metallib = findResource(nil, env: "KOESAMA_METALLIB", names: metallibNames(), folders: resourceFolders(nil))
    try visionCheck(URL(fileURLWithPath: a[0]), URL(fileURLWithPath: a[1]), a[2])
case "glimmer-check":
    // 2.0 の試し: koesama-engine glimmer-check <モデル> <質問>
    let a = Array(CommandLine.arguments.dropFirst(2))
    let folders = resourceFolders(nil)
    GPU.metallib = findResource(nil, env: "KOESAMA_METALLIB", names: metallibNames(), folders: folders)
    try glimmerCheck(URL(fileURLWithPath: a[0]), a.count > 1 ? a[1] : "こんにちは")
case "serve":
    do { exit(try serve(arguments.dropFirst(2))) } catch {
        FileHandle.standardError.write(Data("koesama: \(error)\n".utf8))
        exit(2)
    }
case "parity-text":
    // koesama-engine parity-text <答え.json> <system.dic>
    let ok = try parityText(cases: URL(fileURLWithPath: arguments[2]), dictionary: URL(fileURLWithPath: arguments[3]))
    exit(ok ? 0 : 1)
case "parity-asr":
    // koesama-engine parity-asr <置き場> <モデル> <mlx.metallib>
    GPU.metallib = URL(fileURLWithPath: arguments[4])
    let ok = try parityASR(folder: URL(fileURLWithPath: arguments[2]), model: URL(fileURLWithPath: arguments[3]))
    exit(ok ? 0 : 1)
case "parity-polish":
    // koesama-engine parity-polish <置き場> <LLM> <system.dic> <mlx.metallib>
    GPU.metallib = URL(fileURLWithPath: arguments[5])
    let ok = try parityPolish(folder: URL(fileURLWithPath: arguments[2]), llm: URL(fileURLWithPath: arguments[3]), dictionary: URL(fileURLWithPath: arguments[4]))
    exit(ok ? 0 : 1)
case "parity-gemma-logits":
    GPU.metallib = URL(fileURLWithPath: arguments[7])
    try parityGemmaLogits(llm: URL(fileURLWithPath: arguments[2]), prompt: URL(fileURLWithPath: arguments[3]), prefix: URL(fileURLWithPath: arguments[4]), first: URL(fileURLWithPath: arguments[5]), later: URL(fileURLWithPath: arguments[6]))
case "parity-english":
    GPU.metallib = URL(fileURLWithPath: arguments[4])
    let ok = try parityEnglish(folder: URL(fileURLWithPath: arguments[2]), model: URL(fileURLWithPath: arguments[3]))
    exit(ok ? 0 : 1)
case "parity-english-stages":
    GPU.metallib = URL(fileURLWithPath: arguments[4])
    try parityEnglishStages(folder: URL(fileURLWithPath: arguments[2]), model: URL(fileURLWithPath: arguments[3]), names: Array(arguments[5...]))
case "parity-english-mel":
    GPU.metallib = URL(fileURLWithPath: arguments[4])
    try parityEnglishMelSteps(folder: URL(fileURLWithPath: arguments[2]), model: URL(fileURLWithPath: arguments[3]), name: arguments[5])
case "parity-mel":
    GPU.metallib = URL(fileURLWithPath: arguments[5])
    try parityMel(audio: URL(fileURLWithPath: arguments[2]), mel: URL(fileURLWithPath: arguments[3]), model: URL(fileURLWithPath: arguments[4]))
case "parity-sincos":
    try paritySinCos(input: URL(fileURLWithPath: arguments[2]), want: URL(fileURLWithPath: arguments[3]))
case "profile-asr":
    GPU.metallib = URL(fileURLWithPath: arguments[4])
    try profileASR(folder: URL(fileURLWithPath: arguments[2]), model: URL(fileURLWithPath: arguments[3]))
case "profile-step":
    GPU.metallib = URL(fileURLWithPath: arguments[3])
    try profileStep(model: URL(fileURLWithPath: arguments[2]))
case "vad":
    // 確かめ用: koesama-engine vad <silero_vad_16k.bin> <16kHz の WAV> → 32ms ごとの声らしさを1行ずつ
    let detector = try VoiceDetector(weights: URL(fileURLWithPath: arguments[2]))
    for p in detector.probabilities(try loadPCM16(URL(fileURLWithPath: arguments[3]))) { print(String(format: "%.6f", p)) }
case "store-check":
    exit(storeCheck(URL(fileURLWithPath: arguments[2], isDirectory: true)) ? 0 : 1)
case "transcribe-stream":
    do { exit(try transcribeStream(arguments.dropFirst(2))) } catch {
        FileHandle.standardError.write(Data("koesama: \(error)\n".utf8))
        exit(2)
    }
case "transcribe-file":
    do { exit(try transcribeFile(arguments.dropFirst(2))) } catch {
        FileHandle.standardError.write(Data("koesama: \(error)\n".utf8))
        exit(2)
    }
case "parity-fft":
    try parityFFT(input: URL(fileURLWithPath: arguments[2]), want: URL(fileURLWithPath: arguments[3]), n: Int(arguments[4])!)
default:
    FileHandle.standardError.write(Data("使い方: koesama-engine serve | parity-text\n".utf8))
    exit(2)
}
