import Foundation

/// 認識エンジン（Swift、`kotodama-engine serve`。engine/）を子プロセスとして起動し、標準入出力で1行1JSONをやりとりする。
/// 取り決めは src/haas2me/serve.py の冒頭を参照。
final class EngineProcess {
    enum Message {
        case ready(words: Int, commands: [Command])
        /// command と body は、いまの文章が合言葉で終わっているときだけ（合言葉と、その前の本文）
        case update(settled: String, pending: String, stable: Int, modelMs: Int, command: String?, body: String?)
        case polishing(text: String, command: String?, model: String?, estimate: Double?)
        /// 外部の LLM の途中の答え（0.8.5）。thinking は考えた部分の字数
        case progress(text: String, thinking: Int)
        case stopped(text: String, raw: String, phrases: Int, mode: String, onTarget: Bool)
        /// 試し聞きの結果: plain は語彙なしで認識した文字、text はいまの語彙で直した後
        case heard(plain: String, text: String)
        /// もう一度整えた結果（0.10.0）
        case repolished(text: String)
        /// 直前の文に指示を実行した結果（0.12.8）。空なら失敗
        case instructed(text: String)
        case error(String)
    }

    /// 数字キーに割り当てる指示。model は別のLLMで実行する場合の名前。
    struct Command {
        var trigger: String
        var instruction: String
        var model: String?
        /// 別のLLMへ送る指示は、名前を添えて見せる
        var title: String { model.map { "\(trigger)（\($0)）" } ?? trigger }
    }

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private let writeQueue = DispatchQueue(label: "haas2me.engine.write")
    /// メインスレッドで呼ばれる
    var onMessage: ((Message) -> Void)?
    var onExit: ((Int32) -> Void)?

    /// 開発の形で使う、作ったエンジン（./engine/build.sh）
    static func developmentEngine(_ root: URL) -> URL { root.appendingPathComponent("engine/.build/release/kotodama-engine") }

    /// プロジェクトのフォルダ（作ったエンジンがある所）を探す。
    /// 環境変数 HAAS2ME_ROOT、アプリ（.app）に書き込まれた場所、なければ実行ファイルと現在のフォルダから上へたどる。
    static func findRoot() -> URL? {
        let fm = FileManager.default
        func ok(_ url: URL) -> Bool {
            fm.fileExists(atPath: developmentEngine(url).path)
        }
        if let env = ProcessInfo.processInfo.environment["HAAS2ME_ROOT"] {
            let url = URL(fileURLWithPath: env)
            return ok(url) ? url : nil
        }
        // make-app.sh が Info.plist に書いたプロジェクトの場所（.app をどこへ動かしても動くように）
        if let path = Bundle.main.object(forInfoDictionaryKey: "Haas2meRoot") as? String {
            let url = URL(fileURLWithPath: path)
            if ok(url) { return url }
        }
        let starts = [
            URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent(),
            URL(fileURLWithPath: fm.currentDirectoryPath),
        ]
        for start in starts {
            var url = start
            for _ in 0..<8 {
                if ok(url) { return url }
                url = url.deletingLastPathComponent()
            }
        }
        return nil
    }

    /// エンジンの起動のしかた（配る形は同梱のもの、開発の形は作ったもの）。ファイルの文字起こしも同じ形で動かす（0.12.0）
    static func configure(_ process: Process, places: Places, command: String, arguments: [String]) {
        if let engine = places.engine {
            // 配る形: 同梱のエンジン。部品（mlx.metallib と読みの辞書）はエンジンの隣にある
            process.executableURL = engine.appendingPathComponent("kotodama-engine")
            process.arguments = [command] + arguments
            // 環境は必要な分だけ渡す（DYLD_* などを受け継がない）
            let inherited = ProcessInfo.processInfo.environment
            var environment: [String: String] = [
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "LANG": "ja_JP.UTF-8",
                "KOTODAMA_HOME": places.home.path,
            ]
            if let models = places.bundledModels { environment["KOTODAMA_BUNDLED_MODELS"] = models.path }
            for key in ["HOME", "USER", "LOGNAME", "TMPDIR"] { environment[key] = inherited[key] }
            process.environment = environment
        } else if let root = places.projectRoot {
            process.executableURL = developmentEngine(root)
            process.arguments = [command, "--resources", root.appendingPathComponent("engine/.deps").path] + arguments
            var environment = ProcessInfo.processInfo.environment
            environment["KOTODAMA_HOME"] = places.home.path
            process.environment = environment
        }
        process.currentDirectoryURL = places.home
    }

    func start(places: Places, extraArguments: [String] = []) throws {
        Self.configure(process, places: places, command: "serve", arguments: extraArguments)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            self.buffer.append(data)
            while let newline = self.buffer.firstIndex(of: 0x0A) {
                let line = self.buffer.subdata(in: self.buffer.startIndex..<newline)
                self.buffer.removeSubrange(self.buffer.startIndex...newline)
                if let message = Self.parse(line) {
                    DispatchQueue.main.async { self.onMessage?(message) }
                }
            }
        }
        process.terminationHandler = { [weak self] p in
            DispatchQueue.main.async { self?.onExit?(p.terminationStatus) }
        }
        try process.run()
    }

    static func parse(_ line: Data) -> Message? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            let type = object["type"] as? String
        else { return nil }
        switch type {
        case "ready":
            let list = object["commands"] as? [[String: String]] ?? []
            let commands = list.compactMap { item -> Command? in
                guard let trigger = item["trigger"], let instruction = item["instruction"] else { return nil }
                return Command(trigger: trigger, instruction: instruction, model: item["model"])
            }
            return .ready(words: object["words"] as? Int ?? 0, commands: commands)
        case "update":
            return .update(
                settled: object["settled"] as? String ?? "",
                pending: object["pending"] as? String ?? "",
                stable: object["stable"] as? Int ?? 0,
                modelMs: object["model_ms"] as? Int ?? 0,
                command: object["command"] as? String, body: object["body"] as? String)
        case "heard":
            return .heard(plain: object["plain"] as? String ?? "", text: object["text"] as? String ?? "")
        case "stopped":
            let text = object["text"] as? String ?? ""
            return .stopped(
                text: text, raw: object["raw"] as? String ?? text, phrases: object["phrases"] as? Int ?? 0,
                mode: object["mode"] as? String ?? "raw", onTarget: object["on_target"] as? Bool ?? false)
        case "polishing":
            return .polishing(
                text: object["text"] as? String ?? "", command: object["command"] as? String,
                model: object["model"] as? String, estimate: (object["estimate"] as? NSNumber)?.doubleValue)
        case "progress":
            return .progress(text: object["text"] as? String ?? "", thinking: object["thinking"] as? Int ?? 0)
        case "repolished":
            return .repolished(text: object["text"] as? String ?? "")
        case "instructed":
            return .instructed(text: object["text"] as? String ?? "")
        case "error":
            return .error(object["message"] as? String ?? "")
        default:
            return nil
        }
    }

    private func send(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(0x0A)
        let handle = input.fileHandleForWriting
        writeQueue.async {
            try? handle.write(contentsOf: data)
        }
    }

    func sendStart(language: Language = .ja) { send(["type": "start", "language": language.rawValue]) }
    func sendStop() { send(["type": "stop"]) }
    /// 録音中に1回: 入力先の窓に出ている文字（画面の語。エンジンは語だけを抜いて、文字は保存しない）
    func sendScreen(_ text: String) { send(["type": "screen", "text": text]) }
    /// 録音と認識結果を保存するか、何日残すか（0 は消さない）
    func sendSaving(on: Bool, days: Int) { send(["type": "saving", "on": on, "days": days]) }
    /// 保存してある録音と認識結果をすべて消させる
    func sendDeleteRecordings() { send(["type": "recordings_delete"]) }
    /// 画面の語をすべて忘れさせる（メモリも、ファイルも）
    func sendForgetScreenWords() { send(["type": "screen_forget"]) }
    /// 試し聞き（設定の「言ってみる」）。stop すると heard が返る
    func sendStartTrial() { send(["type": "start", "trial": true]) }
    /// 指示のキーで録音したとき: 今話した言葉を指示として target に実行させる
    func sendStop(target: String) { send(["type": "stop", "target": target]) }
    /// 録音中に数字キーで指示を選んだとき: 話した文章（何も話していなければ target）に instruction を実行させる
    func sendStop(command: Command, target: String?) {
        var message: [String: Any] = ["type": "stop", "instruction": command.instruction, "command": command.trigger]
        if let target { message["target"] = target }
        send(message)
    }
    /// 編集モード（0.11.0）で数字キーの指示を選んだ時: target に instruction を実行させる（話した言葉は指示に付け足す）
    func sendStop(edit command: Command, target: String) {
        send(["type": "stop", "instruction": command.instruction, "command": command.trigger, "target": target, "edit": true])
    }
    func sendCancel() { send(["type": "cancel"]) }
    /// 整える前の文章を、今の整えの設定でもう一度整えさせる（repolished が返る）
    func sendRepolish(_ raw: String) { send(["type": "repolish", "text": raw]) }
    /// 直前に入力した文章に、数字キーの指示を実行させる（instructed が返る）
    func sendInstruct(_ command: Command, text: String) {
        send(["type": "instruct", "text": text, "instruction": command.instruction, "command": command.trigger])
    }
    func sendReload() { send(["type": "reload"]) }
    /// 別のLLMのAPIキー（名前 → キー）
    /// 整え用LLMを入れ替える（"auto" / "ume" / "take" / "matsu"）
    func sendLLM(tier: String) { send(["type": "llm", "tier": tier]) }
    func sendKeys(_ keys: [String: String]) { send(["type": "keys", "keys": keys]) }
    /// 16kHz・モノラル・16bitリトルエンディアンのPCM
    func sendAudio(_ pcm: Data) { send(["type": "audio", "pcm": pcm.base64EncodedString()]) }

    func quit() {
        send(["type": "quit"])
        writeQueue.async { [input] in try? input.fileHandleForWriting.close() }
    }
}
