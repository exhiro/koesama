// アプリ本体の子プロセスとして動く受け口。標準入出力で1行1JSONをやりとりする（Python の serve.py を写したもの。取り決めは serve.py の冒頭）。
// ネットワークのポートは開かない。標準出力には JSON だけを書く（それ以外は標準エラーへ）。
import CoreImage
import Foundation
import MLX
import MLXLMCommon

let frameLength = 480  // 30ms。届いた音声はこの長さに切りそろえてから区切りの判定にかける

/// 部屋の雑音の大きさを見積もり、「無音」と判定する線を決める（serve.NoiseFloor）。
/// 直近約12秒のフレームの静かな側（下位10%）を雑音とみなし、その2.5倍を線にする。録音をまたいで覚えておく
final class NoiseFloor {
    static let low = 0.004, high = 0.012, start = 0.008
    private var recent: [Double] = []
    private let keep = 400

    func add(_ frame: ArraySlice<Float>) {
        recent.append(Double(npRMS(frame)))
        if recent.count > keep { recent.removeFirst(recent.count - keep) }
    }

    func threshold() -> Double {
        if recent.count < 30 { return NoiseFloor.start }
        return min(max(percentile(recent, 10) * 2.5, NoiseFloor.low), NoiseFloor.high)
    }
}

/// numpy の percentile（既定の linear）と同じ計算
func percentile(_ values: [Double], _ q: Double) -> Double {
    let a = values.sorted()
    let index = Double(a.count - 1) * (q / 100)
    let j = Int(index.rounded(.down))
    let g = index - Double(j)
    if j + 1 >= a.count { return a[a.count - 1] }
    let lo = a[j], hi = a[j + 1], diff = hi - lo
    // numpy の _lerp: t < 0.5 は lo + diff*t、t >= 0.5 は hi - diff*(1-t)
    return g >= 0.5 ? hi - diff * (1 - g) : lo + diff * g
}

func commonPrefix(_ a: String, _ b: String) -> Int {
    var n = 0
    for (x, y) in zip(a.unicodeScalars, b.unicodeScalars) {
        if x != y { break }
        n += 1
    }
    return n
}


public final class Server {
    public struct Options {
        public var vocabPath: URL?
        public var extraWords: [String] = []
        public var alpha = 2.0
        public var style = "punct"
        public var wallClock = true
        public var commandsPath: URL?
        public var modelsPath: URL?
        public var dataDir: URL?  // 録音と認識結果の置き場（None なら保存も削除もしない）
        public var englishModel: URL?
        public var llmLoader: ((String) -> Polisher?)?
        public init() {}
    }

    let options: Options
    let engine: Recognizer
    let readings: Readings
    let out: (String) -> Void
    var polisher: Polisher?
    /// 整えに使う段階（auto / ume / take / matsu / none / remote:名前）。外部の LLM の時は、reload で作り直す
    var tier = "auto"
    var commands = OrderedDict<String, String>()
    var keyword: [String] = []
    var routes: [String: Remote] = [:]
    var keys: [String: String] = [:]
    let estimator: Estimator
    let screen: ScreenWords
    var english: English?
    var language = "ja"
    var saving = false, keepDays = 0, prunedOn = ""
    var learnedAt = 0.0
    var typed: [String] = []  // 直近に入力した文章（メモリの中だけ。5つまで）
    var timing: [(String, JSON)] = []
    var trial = false
    var heard: [String] = []
    var session: LiveSession?
    var store: Store?
    var settled: [String] = []
    var raw: [String] = []
    var previous = ""
    let noise = NoiseFloor()
    var pendingPCM: [Float] = []
    var full: [Float] = []
    /// 声かどうかの判定（0.12.9）。区切りに声が無ければ、認識の結果を捨てる
    public var voice: VoiceDetector?
    /// 作っている途中のチャットの返事（2.0）。録音中と整えの間は進めない
    var chat: ChatJob?
    /// 今の頼みの段取り（要約 → 画像を1枚ずつ → 返事）
    var plan: ChatPlan?
    let monotonic = { ProcessInfo.processInfo.systemUptime }

    public init(engine: Recognizer, readings: Readings, polisher: Polisher?, screen: ScreenWords, estimator: Estimator, options: Options, out: @escaping (String) -> Void) {
        self.engine = engine
        self.readings = readings
        self.polisher = polisher
        self.screen = screen
        self.estimator = estimator
        self.options = options
        self.out = out
        loadConfig()
    }

    // MARK: 送る

    func send(_ fields: [(String, JSON)]) { out(JSON.object(fields).text) }

    func sendError(_ message: String) { send([("type", "error"), ("message", .string(message))]) }

    /// base64 の画像を、ファイルにせずメモリの中で開く（2.0.0b10）
    static func memoryImage(_ base64: String) -> UserInput.Image? {
        guard let data = Data(base64Encoded: base64), let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
        return .ciImage(image)
    }

    func ready() {
        var list: [JSON] = []
        for (t, i) in commands.items where polisher != nil || routes[t] != nil {
            var item: [(String, JSON)] = [("trigger", .string(t)), ("instruction", .string(i))]
            if let r = routes[t] { item.append(("model", .string(r.name))) }
            list.append(.object(item))
        }
        send([("type", "ready"), ("words", .int(engine.vocabulary?.words.count ?? 0)), ("commands", .array(list)), ("llm", .string(polisher?.name ?? ""))])
    }

    /// commands.txt と models.txt を読み直す（cli の load_config）
    func loadConfig() {
        let set = loadCommands(options.commandsPath)
        let remotes = loadRemotes(options.modelsPath)
        commands = set.commands
        keyword = set.keyword
        routes = [:]
        for (t, n) in set.routes { if let r = remotes[n] { routes[t] = r } }
        for n in Set(set.routes.values).filter({ remotes[$0] == nil }).sorted() {
            logLine("commands.txt の @\(n) が models.txt にありません（手元のLLMで実行します）")
        }
    }

    // MARK: 録音の流れ

    func spotted(_ text: String) -> [(String, JSON)] {
        guard polisher != nil, !text.isEmpty else { return [] }
        let (body, instruction) = PolishRules.splitCommand(text, commands, keyword)
        if let instruction, let trigger = commands.items.first(where: { $0.1 == instruction })?.0 {
            return [("command", .string(trigger)), ("body", .string(body))]
        }
        guard let parts = PolishRules.splitKeyword(text, keyword) else { return [] }
        return [("command", .string(parts.1)), ("body", .string(parts.0)), ("free", true)]
    }

    func onPending(_ text: String, _ seconds: Double) {
        if trial { return }
        if text.isEmpty {
            previous = ""
            return
        }
        let stable = commonPrefix(previous, text)
        previous = text
        let s = settled.joined()
        send([("type", "update"), ("settled", .string(s)), ("pending", .string(text)), ("stable", .int(stable)),
              ("model_ms", .int(Int((seconds * 1000).rounded(.toNearestOrEven))))] + spotted(s + text))
    }

    func hintWords() -> [String] {
        let words = engine.vocabulary?.words.keys ?? []
        return words + screen.hints().filter { !words.contains($0) }
    }

    func onSettled(_ s: Settled) {
        var raw = s.reading.text, text = raw
        // 話していないのに入る結果を捨てる（0.12.9）。
        // 区切りの音で、声らしい（0.5 超え）32ms が2つ未満なら声なし。保存した区切り 2,896個で、誤って入っていた46件のうち42件を捨て、
        // 長い文（9字以上）で捨てたのは2件（どちらも周りの人やテレビの声らしい）
        if !trial, let voice, !raw.isEmpty, voice.voicedChunks(s.audio) < 2 {
            logLine("声の無い区切りを捨てた（\(raw.pyCount)字）")
            previous = ""
            let all = settled.joined()  // 途中の表示に出ていた文を消す
            send([("type", "update"), ("settled", .string(all)), ("pending", ""), ("stable", .int(0)), ("model_ms", .int(0))] + spotted(all))
            return
        }
        if trial {
            heard.append(s.reading.plain)
            settled.append(text)
            return
        }
        if language == "en" {
            // 英語: 句読点と大文字は音声認識が付けるので、整えない。フレーズは空白でつなぐ
            raw = (!settled.isEmpty && !text.isEmpty ? " " : "") + text
            text = raw
        } else if let polisher, polisher.isRemote {
            // 外部の LLM（0.8.4）: 区切りごとには頼まず、話し終わった後に全文で1回だけ頼む。
            // 1回に数秒かかるサーバーだと、区切りの数だけ待ちが重なり、次の録音の結果もその後ろに並んでしまうため
            text = screen.fix(text)
        } else if let polisher {
            // 区切り（間）ごとに1回だけ整える。整えた区切りは、話している間はもう変えない。
            // 0.14.1 でやめたが、小窓に句読点が一切出なくなった（音声認識は句読点をほぼ付けない）ので、0.14.2 で戻した
            do {
                text = try polisher.polish(raw, style: options.style, words: hintWords(), context: settled.joined()).text
            } catch {
                sendError("polish failed: \(error)")
            }
            text = screen.fix(text)
        }
        self.raw.append(raw)
        settled.append(text)
        previous = ""
        if let store {
            do { try store.save(s.audio, s.reading, startSeconds: s.startSeconds, polished: text) } catch { logLine("保存できません: \(error)") }
        }
        let all = settled.joined()
        send([("type", "update"), ("settled", .string(all)), ("pending", ""), ("stable", .int(0)),
              ("model_ms", .int(Int((s.reading.seconds * 1000).rounded(.toNearestOrEven))))] + spotted(all))
    }

    /// この録音を聞く音声認識。英語のモデルが使えなければ、知らせて日本語で聞く
    func listener(_ language: String) -> Listener {
        self.language = "ja"
        guard language == "en", let model = options.englishModel else { return engine }
        if english == nil {
            do { english = try English(modelDirectory: model) } catch {
                sendError("英語のモデルを読み込めません: \(error)")
                return engine
            }
        }
        self.language = "en"
        return english!
    }

    func start(trial: Bool, language: String) {
        let l = listener(trial ? "ja" : language)
        settled = []; raw = []; previous = ""
        screen.clear()  // 画面の語は録音ごと。アプリが "screen" で渡し直す
        timing = []
        self.trial = trial
        heard = []
        store = (trial || !saving) ? nil : options.dataDir.map { Store(dataDir: $0, source: "app") }
        prune()
        pendingPCM = []
        full = []
        // ホットキーで録音範囲を決めるので、短い一言や小声も捨てない側に倒す
        var config = SegmenterConfig()
        config.silenceRMS = noise.threshold()
        config.minAudioSeconds = 0.5
        config.minSpeechSeconds = 0.15
        session = LiveSession(l, config: config, wallClock: options.wallClock,
                              onPending: { [unowned self] in self.onPending($0, $1) },
                              onSettled: { [unowned self] in self.onSettled($0) })
        session?.voice = trial ? nil : voice
    }

    func prune() {
        let today = String(isoNow().prefix(10))
        guard let dir = options.dataDir, saving, keepDays > 0, prunedOn != today else { return }
        prunedOn = today
        _ = KoeSamaEngine.prune(days: keepDays, dataDir: dir)
    }

    func push(_ audio: [Float]) {
        guard let session else { return }
        full += audio
        let data = pendingPCM + audio
        let whole = data.count / frameLength * frameLength
        var i = 0
        while i < whole {
            let frame = data[i ..< i + frameLength]
            noise.add(frame)
            session.push(Array(frame))
            i += frameLength
        }
        pendingPCM = Array(data[whole...])
    }

    /// 外部の LLM の途中の答えを、アプリへ送る（0.8.5。ポップアップに前から順に出す）。送りすぎないよう、0.1秒に1回まで
    var progressSender: Remote.Progress {
        var last = 0.0
        let clock = monotonic
        // 通信の糸から呼ばれる。send（標準出力）は鍵をかけて書くので、ほかの出力と混ざらない
        return { [weak self] text, thinking in
            let now = clock()
            guard now - last >= 0.1 else { return }
            last = now
            self?.send([("type", "progress"), ("text", .string(text)), ("thinking", .int(thinking))])
        }
    }

    /// 外部の LLM で整えている時は、その名前を polishing に付ける（アプリが「考え中」に名前を出す）
    var remoteModel: [(String, JSON)] { polisher?.remoteName.map { [("model", .string($0))] } ?? [] }

    /// 整えに使うものを決めて読み込む（0.8.1: none と remote:名前 を足した）。
    /// 先に今のものを手放して、2つ分のメモリを同時に使わないようにする
    public func useTier(_ wanted: String) {
        tier = wanted.isEmpty ? "auto" : wanted
        polisher = nil
        MLX.GPU.clearCache()
        if tier == "none" {
            logLine("整え: 使わない")
            return
        }
        if tier.hasPrefix("remote:") {
            let name = String(tier.dropFirst("remote:".count))
            guard let remote = loadRemotes(options.modelsPath)[name] else {
                logLine("整え: models.txt に \(name) がありません（整えずに動かします）")
                return
            }
            polisher = Polisher(remote: remote, readings: readings, key: { [weak self] in self?.keys[name] })
            logLine("整え: 外部の LLM \(remote.name)（\(remote.model)、\(remote.local ? "この Mac の中" : "Mac の外")）")
            return
        }
        polisher = options.llmLoader?(tier)
    }

    func route(_ instruction: String, _ trigger: String?) -> Remote? {
        if let trigger { return routes[trigger] }
        return commands.items.first(where: { $0.1 == instruction && routes[$0.0] != nil }).flatMap { routes[$0.0] }
    }

    func instruct(_ body: String, _ instruction: String, _ raw: String, _ trigger: String? = nil) throws -> Polished {
        let remote = route(instruction, trigger)
        let kind = remote == nil ? "instruct" : "remote"
        let n = body.pyCount
        let estimate = estimator.estimate(kind, n)
        let began = monotonic()
        let result: Polished
        if let remote {
            send([("type", "polishing"), ("text", .string(raw)), ("command", .string(instruction)), ("model", .string(remote.name)), ("estimate", .double(estimate))])
            result = try remote.ask(body, instruction, key: keys[remote.name], progress: progressSender)
        } else {
            send([("type", "polishing"), ("text", .string(raw)), ("command", .string(instruction)), ("estimate", .double(estimate))] + remoteModel)
            guard let polisher else { throw ServerError.noLLM }
            polisher.onProgress = progressSender
            defer { polisher.onProgress = nil }
            result = try polisher.instruct(body, instruction)
        }
        timed(kind, n, monotonic() - began, estimate)
        return result
    }

    enum ServerError: Error, CustomStringConvertible {
        case noLLM
        var description: String { "指示の実行にはLLMが必要です" }
    }

    func timed(_ kind: String, _ chars: Int, _ seconds: Double, _ estimate: Double) {
        estimator.add(kind, chars, seconds)
        timing.removeAll { $0.0 == kind }
        timing.append((kind, .object([("chars", .int(chars)), ("seconds", .double(pyRound(seconds, 2))), ("estimate", .double(estimate))])))
    }

    func stopTrial(keep: Bool) {
        if let session, keep {
            if !pendingPCM.isEmpty { session.push(pendingPCM) }
            session.finish(keepShort: true)
        }
        session = nil
        trial = false
        func clean(_ parts: [String]) -> String { String(parts.joined().unicodeScalars.filter { !punctuation.contains($0) }) }
        send([("type", "heard"), ("plain", .string(keep ? clean(heard) : "")), ("text", .string(keep ? clean(settled) : ""))])
    }

    func stop(keep: Bool, target: String? = nil, preset: String? = nil, trigger: String? = nil, edit: Bool = false) {
        if trial {
            stopTrial(keep: keep)
            return
        }
        var fullAudio: JSON?
        if let session, keep {
            if !pendingPCM.isEmpty { session.push(pendingPCM) }
            let threshold = session.segmenter.config.silenceRMS
            session.finish(keepShort: true)
            if let store, !full.isEmpty {
                do { fullAudio = try store.saveFull(full, threshold: threshold) } catch { logLine("保存できません: \(error)") }
            }
        }
        session = nil
        // 話していないのに入る短い結果（「うん。」や人の名前など）を捨てる（0.12.8）
        if keep, voice == nil, quietShort(self.raw.joined(), full) {
            logLine("小さな音だけの短い結果を捨てた（\(self.raw.joined().pyCount)字）")
            self.raw = []
            settled = []
        }
        let raw = self.raw.joined()
        var text = settled.joined()  // フレーズごとに整え済み
        if keep, let polisher, self.raw.count >= 2 || (polisher.isRemote && !raw.isEmpty), language != "en" {
            // 2フレーズ以上なら、話し終わった後に全文をまとめて整え直す。前後の文脈で、誤変換の直しが増える。
            // 外部の LLM では、区切りごとに整えていないので、1フレーズでもここで1回だけ整える
            do {
                let words = hintWords()
                let n = raw.pyCount
                let estimate = estimator.estimate("whole", n)
                send([("type", "polishing"), ("text", .string(raw)), ("command", .null), ("estimate", .double(estimate))] + remoteModel)
                let began = monotonic()
                polisher.onProgress = progressSender
                defer { polisher.onProgress = nil }
                let whole = try polisher.polish(raw, style: options.style, words: words)
                timed("whole", n, monotonic() - began, estimate)
                if whole.accepted { text = screen.fix(whole.text) }
            } catch {
                sendError("polish failed: \(error)")
            }
        }
        var mode = polisher != nil && language != "en" ? "polish" : "raw"
        var instruction: String?
        var onTarget = false
        if let preset, edit, let target {
            // 編集モード（0.11.0）: 数字キーの指示を、いつも target（選択中か直前の文章）に実行する。
            // 話した言葉があれば、指示に付け足す（例: 「短くして」＋「3行で」）
            let spoken = String(Py.strip(raw.scalars, punctuation))
            instruction = spoken.isEmpty ? preset : preset + "\n\n追加の指示: " + spoken
            onTarget = true
            text = ""
            mode = "command"
            if !target.isEmpty && (polisher != nil || route(preset, trigger) != nil) {
                do {
                    let result = try instruct(target, instruction ?? preset, raw, trigger)
                    text = result.accepted ? result.text : ""
                } catch {
                    sendError("command failed: \(error)")
                }
            } else if polisher == nil && route(preset, trigger) == nil {
                sendError("指示の実行にはLLMが必要です")
            }
        } else if let preset {
            // 数字キーで選んだ指示: 話した文章に実行する。何も話していなければ target に実行する
            instruction = preset
            onTarget = raw.isEmpty
            let body = onTarget ? (target ?? "") : text
            if onTarget { text = "" }
            if !body.isEmpty && (polisher != nil || route(preset, trigger) != nil) {
                do {
                    let result = try instruct(body, preset, raw, trigger)
                    if result.accepted { text = result.text; mode = "command" }
                } catch {
                    sendError("command failed: \(error)")
                }
            }
        } else if let target {
            // 指示のキー: 話した言葉そのものが指示。入力欄に入れるのは target を書き換えた結果だけ
            let spoken = String(Py.strip(raw.scalars, punctuation))
            instruction = spoken
            text = ""
            mode = "instruct"
            if !spoken.isEmpty && !target.isEmpty && polisher != nil {
                do {
                    let result = try instruct(target, spoken, raw)
                    text = result.accepted ? result.text : ""
                } catch {
                    sendError("command failed: \(error)")
                }
            } else if polisher == nil {
                sendError("指示の実行にはLLMが必要です")
            }
        } else if !raw.isEmpty && polisher != nil {
            let (body, found) = PolishRules.splitCommand(text, commands, keyword)
            instruction = found
            if let found {
                do {
                    let result = try instruct(body, found, raw)
                    if result.accepted { text = result.text; mode = "command" }
                } catch {
                    sendError("command failed: \(error)")
                }
            }
        }
        if (!raw.isEmpty || onTarget), let store {
            do {
                try store.saveSession(raw: raw, text: text, mode: mode, instruction: instruction, style: options.style, audio: fullAudio, target: target,
                                      timing: timing.isEmpty ? nil : .object(timing), llm: polisher?.name, screenWords: screen.usable().count,
                                      language: language, version: engineVersion)
            } catch { logLine("保存できません: \(error)") }
        }
        if keep && !text.isEmpty && language != "en" {
            typed.append(text)  // メモリの中だけ。次の録音の開始時に、画面と見比べて利用者の直しを拾う
            if typed.count > 5 { typed.removeFirst(typed.count - 5) }
        }
        send([("type", "stopped"), ("text", .string(text)), ("raw", .string(raw)), ("phrases", .int(settled.count)), ("mode", .string(mode)), ("on_target", .bool(onTarget))])
    }

    // MARK: 1行の処理

    /// 1行を処理する。終了すべきなら false
    public func handle(_ line: String) -> Bool {
        let line = Py.strip(line)
        if line.isEmpty { return true }
        guard let message = try? JSON.parse(line) else {
            sendError("bad message: JSON として読めません")
            return true
        }
        var kind: String?
        if case .object = message { kind = message["type"]?.string }
        switch kind {
        case "audio":
            guard session != nil else { return true }  // 録音の外で届いた音は捨てる
            guard let data = Data(base64Encoded: message["pcm"]?.string ?? "") else {
                sendError("bad message: 音声（base64）を読めません")
                return true
            }
            var audio = [Float](repeating: 0, count: data.count / 2)
            data.withUnsafeBytes { raw in
                for i in 0 ..< audio.count {
                    let v = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: 2 * i, as: Int16.self))
                    audio[i] = Float(v) / 32768
                }
            }
            push(audio)
        case "start":
            start(trial: message["trial"] == .bool(true), language: message["language"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? "ja")
        case "screen":
            if session != nil, !trial, let text = message["text"]?.string {
                screen.notice(typed, text)  // 前に入力した文章と見比べて、利用者の直しを拾う
                screen.see(text)  // 語だけを抜く。文字そのものはここで手放す
            }
        case "stop":
            func text(_ key: String) -> String? { message[key]?.string }
            stop(keep: true, target: text("target"), preset: text("instruction").flatMap { $0.isEmpty ? nil : $0 },
                 trigger: text("command").flatMap { $0.isEmpty ? nil : $0 }, edit: message["edit"] == .bool(true))
        case "cancel":
            stop(keep: false)
        case "repolish":
            // もう一度整える（0.10.0）: 直前に入力した文章の、整える前の形を、今の整えの設定で整え直す。録音中は受けない
            let raw = message["text"]?.string ?? ""
            var text = raw
            if session == nil, let polisher, !raw.isEmpty, language != "en" {
                do {
                    let whole = try polisher.polish(raw, style: options.style, words: hintWords())
                    if whole.accepted { text = screen.fix(whole.text) }
                } catch {
                    sendError("polish failed: \(error)")
                }
            }
            send([("type", "repolished"), ("text", .string(text))])
        case "instruct":
            // 直前に入力した文章に、数字キーの指示を実行する（0.12.8。送った後の印のメニューから）。録音中は受けない
            let body = message["text"]?.string ?? ""
            let instruction = message["instruction"]?.string ?? ""
            var text = ""
            if session == nil, !body.isEmpty, !instruction.isEmpty {
                do {
                    let result = try instruct(body, instruction, body, message["command"]?.string)
                    if result.accepted { text = result.text }
                } catch {
                    sendError("\(error)")
                }
            }
            send([("type", "instructed"), ("text", .string(text))])
        case "reload":
            RemoteMemory.forget()  // 足す項目を直したかもしれないので、受け付けなかった記憶を消す
            do {
                try engine.setVocabulary(loadVocabulary(options.vocabPath, extra: options.extraWords, alpha: options.alpha))
            } catch {
                session = nil
                sendError("\(error)")
                return true
            }
            loadConfig()
            if tier.hasPrefix("remote:") { useTier(tier) }  // models.txt の URL などが変わったかもしれない
            screen.load()
            ready()
        case "llm":
            if options.llmLoader != nil {
                useTier(message["tier"]?.string ?? "auto")
            }
            ready()
        case "saving":
            saving = message["on"] == .bool(true)
            // 封じる鍵（2.0.0b10）。保存がオンの時だけアプリが渡す。無ければ保存しない
            EngineVault.setKey(base64: saving ? message["key"]?.string : nil)
            if let dir = options.dataDir, EngineVault.key != nil, session == nil {
                let sealed = sealOldData(dir)
                if sealed > 0 { logLine("録音の保存: 平文の記録と音声 \(sealed)件を封じた") }
            }
            if case .int(let days)? = message["days"], days > 0 { keepDays = days } else { keepDays = 0 }
            prunedOn = ""
            prune()
        case "recordings_delete":
            if let dir = options.dataDir, session == nil { wipe(dir) }
        case "screen_forget":
            screen.forget()
            typed.removeAll()
        case "keys":
            keys = [:]
            if case .object(let items)? = message["keys"] {
                for (k, v) in items {
                    switch v {
                    case .string(let s) where !s.isEmpty: keys[k] = s
                    case .null, .bool(false), .string: break
                    default: keys[k] = v.text
                    }
                }
            }
        case "chat":
            // チャット（2.0）: {"type":"chat","id":"…","messages":[{"role":"user","content":"…"}],"max_tokens":2048}
            // 返事は chat_delta（増えた文字）で少しずつ返し、終わったら chat_done。新しい chat が来たら、前のは打ち切る
            let id = message["id"]?.string ?? ""
            if let old = chat { send([("type", "chat_done"), ("id", .string(old.id)), ("text", .string(old.isSummary ? "" : old.text)), ("cancelled", .bool(true))]) }
            chat = nil
            var messages: [[String: String]] = []
            // 最後のメッセージに付いた画像（2.0）。{"role":"user","content":"…","images":["/path"]}
            // 2.0.0b10: "image_data":["base64"] でも受ける（アプリは暗号化して置いた画像を、平文のファイルにせずに渡す）
            var images: [UserInput.Image] = []
            if case .array(let items)? = message["messages"] {
                images = []
                for item in items {
                    if let role = item["role"]?.string, let content = item["content"]?.string {
                        messages.append(["role": role, "content": content])
                        images = []
                        if case .array(let paths)? = item["images"] { images = paths.compactMap(\.string).map { .url(URL(fileURLWithPath: $0)) } }
                        if case .array(let blobs)? = item["image_data"] { images += blobs.compactMap(\.string).compactMap(Self.memoryImage) }
                    }
                }
            }
            guard let polisher, !messages.isEmpty else {
                send([("type", "chat_error"), ("id", .string(id)), ("message", .string(polisher == nil ? "\(ChatError.noLocalModel)" : "メッセージが空です"))])
                return true
            }
            var limit = 2048
            if case .int(let n)? = message["max_tokens"], n > 0 { limit = min(n, 8192) }
            // 自動の要約: 会話が context_tokens（アプリが Mac のメモリから決める）を超えそうなら、古い部分を先に要約する
            var budget = 8192
            if case .int(let n)? = message["context_tokens"], n > 0 { budget = n }
            plan = ChatPlan(id: id, messages: messages, images: images, limit: limit)
            send([("type", "chat_started"), ("id", .string(id))])
            do {
                if let split = ChatJob.splitForSummary(polisher: polisher, messages: messages, budget: budget, reserve: limit) {
                    logLine("チャット: 会話が長いので、古い\(split.older.count)件を要約する（約\(split.tokens)語、上限 \(budget)語）")
                    chat = try ChatJob(id: id, polisher: polisher, messages: ChatJob.summaryRequest(split.older), maxTokens: 600)
                    chat?.kind = .summary
                    plan?.messages = split.recent
                    plan?.summaryCount = split.older.count
                    send([("type", "chat_compacting"), ("id", .string(id))])
                } else {
                    try nextStage(polisher)
                }
            } catch {
                send([("type", "chat_error"), ("id", .string(id)), ("message", .string("\(error)"))])
                chat = nil
                plan = nil
            }
        case "agent_plan":
            // エージェント（2.0）: フォルダの整理の計画。{"type":"agent_plan","id":"…","instruction":"…","files":[{"name","kind","size","modified"}],"folders":["…"]}
            // 返す: agent_progress（書いた語の数）→ agent_plan（text に JSON）。チャットと同じ仕事の枠を使うので、作りかけのチャットは打ち切る
            let id = message["id"]?.string ?? ""
            if let old = chat { send([("type", "chat_done"), ("id", .string(old.id)), ("text", .string(old.isSummary ? "" : old.text)), ("cancelled", .bool(true))]) }
            chat = nil
            plan = nil
            var files: [[String: String]] = []
            if case .array(let items)? = message["files"] {
                for item in items {
                    var f: [String: String] = [:]
                    for key in ["name", "kind", "size", "modified"] { f[key] = item[key]?.string ?? "" }
                    if !(f["name"] ?? "").isEmpty { files.append(f) }
                }
            }
            var folders: [String] = []
            if case .array(let items)? = message["folders"] { folders = items.compactMap(\.string) }
            guard let polisher, !files.isEmpty else {
                send([("type", "agent_error"), ("id", .string(id)), ("message", .string(polisher == nil ? "\(ChatError.noLocalModel)" : "整理するファイルがありません"))])
                return true
            }
            do {
                let request = AgentFiles.planRequest(instruction: message["instruction"]?.string ?? "種類ごとに整理して", files: files, existing: folders)
                chat = try ChatJob(id: id, polisher: polisher, messages: request, maxTokens: 6000)
                chat?.kind = .agent
            } catch {
                send([("type", "agent_error"), ("id", .string(id)), ("message", .string("\(error)"))])
            }
        case "agent_ask":
            // エージェント（2.0）: 1件のファイルの中身を読む。{"type":"agent_ask","id":"…","task":"rename|extract|summary","name":"…","instruction":"…","text":"…","image":"/path"}
            // 返す: agent_plan（text に答え）。アプリが1件ずつ順に送る（画像は1枚ずつの方が速く、メモリも少ない）
            let id = message["id"]?.string ?? ""
            if let old = chat { send([("type", "chat_done"), ("id", .string(old.id)), ("text", .string(old.isSummary ? "" : old.text)), ("cancelled", .bool(true))]) }
            chat = nil
            plan = nil
            // 画像は "image"（パス）か "image_data"（base64。2.0.0b10、PDF のページの絵を平文のファイルにしないため）
            let image: UserInput.Image? = message["image_data"]?.string.flatMap(Self.memoryImage)
                ?? message["image"]?.string.flatMap { $0.isEmpty ? nil : .url(URL(fileURLWithPath: $0)) }
            let text = message["text"]?.string ?? ""
            guard let polisher,
                let request = AgentFiles.askRequest(task: message["task"]?.string ?? "", name: message["name"]?.string ?? "",
                                                    instruction: message["instruction"]?.string ?? "", text: text, hasImage: image != nil)
            else {
                send([("type", "agent_error"), ("id", .string(id)), ("message", .string(polisher == nil ? "\(ChatError.noLocalModel)" : "知らない仕事です"))])
                return true
            }
            do {
                chat = try ChatJob(id: id, polisher: polisher, messages: request.messages, images: image.map { [$0] } ?? [], maxTokens: request.maxTokens)
                chat?.kind = .agent
            } catch {
                send([("type", "agent_error"), ("id", .string(id)), ("message", .string("\(error)"))])
            }
        case "chat_cancel":
            if let job = chat, message["id"]?.string == nil || message["id"]?.string == job.id {
                send([("type", "chat_done"), ("id", .string(job.id)), ("text", .string(job.isSummary ? "" : job.text)), ("cancelled", .bool(true))])
                chat = nil
                plan = nil
            }
        case "quit":
            return false
        default:
            sendError("unknown message type: \(kind.map { "'\($0)'" } ?? "None")")
        }
        return true
    }

    /// 届いている仕事が無い時に呼ばれる。画面の語の読みを1語だけ聞く。何かしたら true。
    /// 入力の処理が最優先なので、1回に1語（0.25秒ほど）だけ。録音中は、続けて聞かずに0.5秒あける
    @discardableResult
    public func idle() -> Bool {
        // 外部の LLM の時は聞かない（0.8.5）。1語ごとに外へ問い合わせることになり、待つ間はエンジンが止まり、
        // 画面の語の数だけ問い合わせ（Claude API なら料金）が増えるため
        guard let polisher, !polisher.isRemote, screen.waiting else { return false }
        if session != nil && monotonic() - learnedAt < 0.5 { return false }
        defer { learnedAt = monotonic() }
        do {
            return try screen.learnOne(polisher)
        } catch {
            screen.clearWork()
            sendError("screen words failed: \(error)")
            return false
        }
    }

    var waiting: Bool { polisher.map { !$0.isRemote } == true && screen.waiting }

    /// チャットの返事を少し進める（2.0）。録音中は進めない。進めたら true
    @discardableResult
    /// 段取りの次の段の仕事を作る: 画像が残っていれば次の1枚のメモ、無ければ返事
    func nextStage(_ polisher: Polisher) throws {
        guard let plan else { return }
        if !plan.queue.isEmpty {
            let image = plan.queue.removeFirst()
            let index = plan.total - plan.queue.count
            send([("type", "chat_reading"), ("id", .string(plan.id)), ("index", .int(index)), ("total", .int(plan.total))])
            chat = try ChatJob(id: plan.id, polisher: polisher, messages: ChatJob.noteRequest(question: plan.question, index: index, total: plan.total),
                               images: [image], maxTokens: 900)
            chat?.kind = .note
            return
        }
        let messages = plan.notes.isEmpty ? plan.messages : ChatJob.withNotes(plan.messages, plan.notes)
        chat = try ChatJob(id: plan.id, polisher: polisher, messages: messages, images: plan.answerImages, maxTokens: plan.limit)
    }

    func advanceChat() -> Bool {
        guard let job = chat, session == nil else { return false }
        let delta = job.step(4)  // 4語ずつ（約0.1〜0.2秒）。合間に届いた行を先に処理する
        if job.kind == .agent {
            if job.tokens.count % 40 < 4 { send([("type", "agent_progress"), ("id", .string(job.id)), ("tokens", .int(job.tokens.count))]) }
            if job.finished {
                send([("type", "agent_plan"), ("id", .string(job.id)), ("text", .string(job.text)), ("seconds", .double((job.seconds * 100).rounded() / 100))])
                chat = nil
            }
            return true
        }
        if job.kind != .answer {
            // 要約と画像のメモは送らずに作り、できたら次の段へ
            guard job.finished, let plan, let polisher else { return true }
            let text = job.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if job.kind == .summary {
                send([("type", "chat_compacted"), ("id", .string(job.id)), ("summary", .string(text)), ("count", .int(plan.summaryCount))])
                plan.messages = ChatJob.withSummary(text, plan.messages)
            } else {
                plan.notes.append(text.isEmpty ? "（読めなかった）" : text)
            }
            do {
                try nextStage(polisher)
            } catch {
                send([("type", "chat_error"), ("id", .string(job.id)), ("message", .string("\(error)"))])
                chat = nil
                self.plan = nil
            }
            return true
        }
        if !delta.isEmpty { send([("type", "chat_delta"), ("id", .string(job.id)), ("text", .string(delta))]) }
        if job.finished {
            let seconds = plan?.started.map { ProcessInfo.processInfo.systemUptime - $0 } ?? job.seconds
            send([("type", "chat_done"), ("id", .string(job.id)), ("text", .string(job.text)), ("tokens", .int(job.tokens.count)),
                  ("seconds", .double((seconds * 100).rounded() / 100)), ("model", .string(polisher?.name ?? ""))])
            chat = nil
            plan = nil
        }
        return true
    }

    /// 比べ合わせ用: 行を順に処理し、録音の外にいる時は、画面の語の読みを聞くものが無くなるまで聞く
    public func replay(_ lines: [String]) {
        ready()
        for line in lines {
            if !handle(line) { break }
            while session == nil && advanceChat() {}  // チャットは、次の行の前に返事を作り終える（試験用）
            while session == nil && idle() {}
        }
    }

    /// 1行ずつ処理する。行は別のスレッドで受け取り、届いている行が無い時だけ idle() の仕事をする
    public func run(_ input: FileHandle = .standardInput) {
        ready()
        let inbox = Inbox()
        Thread.detachNewThread {
            while let line = readLine(strippingNewline: true) { inbox.put(line) }
            inbox.put(nil)  // 入力が閉じた
        }
        while true {
            // 聞く読みが残っている間だけ、短く待って idle の仕事をする。無ければ、次の行が来るまで何もせず眠る（電池を使わない）
            // チャットの返事を作っている間は待たずに見て、行が無ければ返事を少し進める（2.0）
            let chatting = chat != nil && session == nil
            guard let item = inbox.get(timeout: chatting ? 0 : waiting ? 0.1 : nil) else {
                if !advanceChat() { idle() }
                continue
            }
            guard let line = item, handle(line) else { break }
        }
    }
}

/// 行の受け渡し（queue.Queue の代わり）
final class Inbox: @unchecked Sendable {
    private var items: [String?] = []
    private let condition = NSCondition()

    func put(_ item: String?) {
        condition.lock()
        items.append(item)
        condition.signal()
        condition.unlock()
    }

    /// 次の行。timeout までに無ければ nil（外側の Optional が nil）。入力が閉じたら .some(nil)
    func get(timeout: Double?) -> String?? {
        condition.lock()
        defer { condition.unlock() }
        let deadline = timeout.map { Date().addingTimeInterval($0) }
        while items.isEmpty {
            if let deadline {
                if !condition.wait(until: deadline) && items.isEmpty { return nil }
            } else {
                condition.wait()
            }
        }
        return .some(items.removeFirst())
    }
}

func logLine(_ message: String) {
    FileHandle.standardError.write(Data("koesama: \(message)\n".utf8))
}
