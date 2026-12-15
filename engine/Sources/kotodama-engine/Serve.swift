// kotodama-engine serve: アプリ本体の子プロセスとして動く（Python の `haas2me serve` と同じ引数）
import Foundation
import KotodamaEngine
import MLX

struct ServeArguments {
    var model = modelPath("Haas-ja-v1.0-mlx")
    var vocab: URL? = kotodamaHome.appendingPathComponent("vocab.txt")
    var words: [String] = []
    var alpha = 2.0
    var noSave = false
    var llm: URL?
    var tier = "auto"
    var noLLM = false
    var style = "punct"
    var commands = kotodamaHome.appendingPathComponent("commands.txt")
    var models = kotodamaHome.appendingPathComponent("models.txt")
    var dictionary: URL?
    var metallib: URL?
    var resources: URL?
    var replay: URL?  // 比べ合わせ用: 標準入力の代わりにこのファイルの行を流す（録音の外にいる時だけ、画面の語の読みを聞き切る）
    var simulatedClock = false  // 比べ合わせ用: 読み直しの間隔を、届いた音声の長さで数える（Python の wall_clock=False）

    init(_ args: ArraySlice<String>) throws {
        var it = args.makeIterator()
        func value(_ name: String) throws -> String {
            guard let v = it.next() else { throw ArgumentError(message: "\(name) の値がありません") }
            return v
        }
        var pendingWords = false
        while let a = it.next() {
            if pendingWords && !a.hasPrefix("--") { words.append(a); continue }
            pendingWords = false
            switch a {
            case "--model": model = URL(fileURLWithPath: try value(a))
            case "--vocab": vocab = URL(fileURLWithPath: try value(a))
            case "--words": pendingWords = true
            case "--alpha":
                guard let v = Double(try value(a)) else { throw ArgumentError(message: "--alpha は数で") }
                alpha = v
            case "--no-vocab": vocab = nil
            case "--no-save": noSave = true
            case "--llm": llm = URL(fileURLWithPath: try value(a))
            case "--tier":
                tier = try value(a)
                guard ["auto", "ume", "take", "matsu", "none"].contains(tier) || (tier.hasPrefix("remote:") && tier.count > 7) else {
                    throw ArgumentError(message: "--tier は auto / ume / take / matsu / none / remote:名前")
                }
            case "--no-llm": noLLM = true
            case "--style":
                style = try value(a)
                guard ["punct", "clean"].contains(style) else { throw ArgumentError(message: "--style は punct / clean") }
            case "--commands": commands = URL(fileURLWithPath: try value(a))
            case "--models": models = URL(fileURLWithPath: try value(a))
            case "--dictionary": dictionary = URL(fileURLWithPath: try value(a))
            case "--metallib": metallib = URL(fileURLWithPath: try value(a))
            case "--resources": resources = URL(fileURLWithPath: try value(a))
            case "--simulated-clock": simulatedClock = true
            case "--replay": replay = URL(fileURLWithPath: try value(a)); simulatedClock = true
            default: throw ArgumentError(message: "知らない引数: \(a)")
            }
        }
    }
}

struct ArgumentError: Error, CustomStringConvertible { let message: String; var description: String { message } }

/// 同梱の部品の置き場（mlx.metallib と読みの辞書）を探す: 引数 → 環境変数 → 部品のフォルダ（--resources、KOTODAMA_ENGINE_RESOURCES、実行ファイルの隣）
/// 部品のフォルダには、そのまま置くか、metallib/macos<版>/mlx.metallib・sudachidict/system.dic の形で置く
func findResource(_ given: URL?, env: String, names: [String], folders: [URL]) -> URL? {
    if let given { return given }
    if let v = ProcessInfo.processInfo.environment[env], !v.isEmpty { return URL(fileURLWithPath: v) }
    for dir in folders {
        for name in names {
            let url = dir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
    }
    return nil
}

/// この Mac の macOS に合う mlx.metallib の置き場（mlx-metal の配布の分け方: 14〜25 は 14 用、26 は 26 用、27 以降は 27 用）
func metallibNames() -> [String] {
    let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    let os = major >= 27 ? 27 : major >= 26 ? 26 : 14
    return ["mlx.metallib", "metallib/macos\(os)/mlx.metallib"]
}

func resourceFolders(_ given: URL?) -> [URL] {
    var folders: [URL] = []
    if let given { folders.append(given) }
    if let v = ProcessInfo.processInfo.environment["KOTODAMA_ENGINE_RESOURCES"], !v.isEmpty { folders.append(URL(fileURLWithPath: v)) }
    folders.append(URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent())
    return folders
}

func say(_ message: String) { FileHandle.standardError.write(Data("kotodama: \(message)\n".utf8)) }

func serve(_ args: ArraySlice<String>) throws -> Int32 {
    let options = try ServeArguments(args)
    // 標準出力は JSON 専用にする。部品が何か書いても混ざらないよう、元の出力先を取っておいて、ファイル記述子1を標準エラーへ向ける
    let jsonFD = dup(1)
    dup2(2, 1)
    let out = FileHandle(fileDescriptor: jsonFD, closeOnDealloc: true)
    let writeLock = NSLock()
    func write(_ line: String) {
        writeLock.lock()
        out.write(Data((line + "\n").utf8))
        writeLock.unlock()
    }

    let folders = resourceFolders(options.resources)
    guard let metallib = findResource(options.metallib, env: "KOTODAMA_METALLIB", names: metallibNames(), folders: folders) else {
        say("mlx.metallib がありません")
        return 1
    }
    GPU.metallib = metallib
    guard FileManager.default.fileExists(atPath: options.model.appendingPathComponent("model.safetensors").path) else {
        say("モデルがありません: \(options.model.path)")
        return 1
    }
    // 読み（Sudachi）。辞書が無ければ、読みを使う直しをせずに動く（Python 版で SudachiPy が無いときと同じ）
    var sudachi: Sudachi?
    if let dic = findResource(options.dictionary, env: "KOTODAMA_SUDACHI_DICT", names: ["system.dic", "sudachidict/system.dic"], folders: folders) {
        sudachi = Sudachi(dictionary: dic)
    }
    if sudachi == nil { say("読みの辞書（system.dic）がありません（読みを使う直しをしません）") }
    let readings = Readings(sudachi)

    let vocabulary = try options.vocab.map { try loadVocabulary($0, extra: options.words, alpha: options.alpha) }
    let engine = try Recognizer(modelDirectory: options.model, vocabulary: vocabulary)
    engine.warmUp()

    func loadLLM(_ path: URL?) -> Polisher? {
        guard let path, FileManager.default.fileExists(atPath: path.appendingPathComponent("config.json").path) else {
            say("LLMがありません（整えずに動かします）")
            return nil
        }
        say("整え用LLM = \(path.lastPathComponent)")
        do {
            let p = try Polisher(modelDirectory: path, readings: readings)
            try p.warmUp()
            return p
        } catch {
            say("LLMを読み込めません: \(error)（整えずに動かします）")
            return nil
        }
    }
    // none（使わない）と remote:名前（外部の LLM）は、手元の Gemma を読まない。外部の LLM は Server が models.txt から作る
    let special = options.llm == nil && (options.tier == "none" || options.tier.hasPrefix("remote:"))
    let polisher = options.noLLM || special ? nil : loadLLM(options.llm ?? LLMTier.model(for: options.tier))

    var serverOptions = Server.Options()
    serverOptions.vocabPath = options.vocab
    serverOptions.extraWords = options.words
    serverOptions.alpha = options.alpha
    serverOptions.style = options.style
    serverOptions.wallClock = !options.simulatedClock
    serverOptions.commandsPath = options.commands
    serverOptions.modelsPath = options.models
    serverOptions.dataDir = options.noSave ? nil : kotodamaHome.appendingPathComponent("data")
    serverOptions.englishModel = modelPath("parakeet-tdt-0.6b-v2-mlx")
    if !options.noLLM { serverOptions.llmLoader = { tier in loadLLM(LLMTier.model(for: tier)) } }
    let server = Server(
        engine: engine, readings: readings, polisher: polisher,
        screen: ScreenWords(path: kotodamaHome.appendingPathComponent("screen_words.txt"), readings: readings),
        estimator: Estimator(sessions: kotodamaHome.appendingPathComponent("data/sessions.jsonl")),
        options: serverOptions, out: write)
    if special && !options.noLLM { server.useTier(options.tier) }
    // 声かどうかの判定（Silero VAD、0.12.9）。無ければ、今までどおり音の大きさだけで見る
    if let weights = findResource(nil, env: "KOTODAMA_SILERO_VAD", names: ["silero_vad_16k.bin", "silero/silero_vad_16k.bin"], folders: folders) {
        do { server.voice = try VoiceDetector(weights: weights) } catch { say("\(error)") }
    } else {
        say("silero_vad_16k.bin がありません（声かどうかの判定をしません）")
    }
    if let replay = options.replay {
        server.replay(try String(contentsOf: replay, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
    } else {
        server.run()
    }
    return 0
}
