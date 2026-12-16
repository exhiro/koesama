import AppKit

// haas2me-app                    メニューバーに常駐（右Optionで録音）
// haas2me-app --selftest a.wav   マイクも画面も使わず、ファイルをエンジンに流して結果を表示（配線の確認用）

let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--makeicon"), index + 1 < arguments.count {
    // アプリのアイコン（1024px の PNG）を描いて書き出す。make-app.sh がここから .icns を作る
    exit(writeAppIcon(to: arguments[index + 1]) ? 0 : 1)
}
if arguments.contains("--uninstallcheck") {
    // 「取り除く」で消すものを表示するだけ（何も消さない）
    let id = Bundle.main.bundleIdentifier ?? "-"
    print("識別子: \(id) 形: \(Places.find()?.kind == .bundled ? "配る形（取り除ける）" : "開発の形（取り除かない）")")
    for url in Uninstaller.targets(id: id) { print("  \(url.path)") }
    print("  キーチェーン: \(Keychain.serviceName) の項目すべて / ログイン項目 / マイクとアクセシビリティの許可（tccutil） / アプリ本体（ゴミ箱へ）")
    exit(0)
}
if arguments.contains("--rootcheck") {
    // 置き場所を見つけられるかだけ表示する
    if let places = Places.find() {
        print("\(places.kind == .bundled ? "配る形" : "開発の形") データ: \(places.home.path) エンジン: \(places.engine?.path ?? "-")")
    } else {
        print("見つかりません")
    }
    exit(0)
}
if arguments.contains("--miccheck") {
    // マイクの一覧と、Mac の設定のマイク、選んだマイクを表示する（録音はしない）
    let system = Microphones.systemDefault()
    for device in Microphones.list() {
        print("\(device.uid == system?.uid ? "*" : " ") \(device.name)  [\(device.uid)]")
    }
    let uid = Microphones.preferredUID
    print("選んだマイク: \(uid.isEmpty ? "Mac の設定に従う" : uid)（使うのは: \(Microphones.preferred()?.name ?? system?.name ?? "-")）")
    exit(0)
}
// KoeSama からの改名（0.16.0）: 前のアプリを止め、初めての起動ならデータと設定を移す（ログを開く前に）
if !arguments.contains("--makeicon") { Migration.run() }
if Bundle.main.bundlePath.hasSuffix(".app"), isatty(2) == 0 {
    // Finder から起動したとき: ログ（エンジンの分も）を ~/Library/Application Support/KoeSama/Logs/koesama.log に書く
    LogFile.open()
}
if let index = arguments.firstIndex(of: "--selftest"), index + 1 < arguments.count {
    exit(runSelfTest(file: URL(fileURLWithPath: arguments[index + 1])))
}

if let index = arguments.firstIndex(of: "--iconcheck"), index + 1 < arguments.count {
    // メニューバーのアイコンを拡大して画像に書き出す（見た目の確認用）
    let variants: [(NSColor?, StatusIcon.Look)] = [
        (nil, .plain), (.systemRed, .filled(0.55)), (.systemPurple, .filled(0.95)), (nil, .sweep(0.45)), (nil, .dim),
    ]
    let scale: CGFloat = 10
    let cell = NSSize(width: StatusIcon.size.width * scale, height: StatusIcon.size.height * scale)
    let sheet = NSImage(size: NSSize(width: cell.width * CGFloat(variants.count), height: cell.height * 2))
    sheet.lockFocus()
    for (row, background) in [NSColor.white, NSColor(white: 0.15, alpha: 1)].enumerated() {
        background.setFill()
        NSRect(x: 0, y: CGFloat(row) * cell.height, width: sheet.size.width, height: cell.height).fill()
        for (i, (color, look)) in variants.enumerated() {
            let icon = StatusIcon.draw(look, color: color ?? (row == 0 ? .black : .white))
            icon.draw(in: NSRect(x: CGFloat(i) * cell.width, y: CGFloat(row) * cell.height, width: cell.width, height: cell.height))
        }
    }
    sheet.unlockFocus()
    let png = NSBitmapImageRep(data: sheet.tiffRepresentation!)!.representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: arguments[index + 1]))
    exit(0)
}

if let index = arguments.firstIndex(of: "--keepcheck"), index + 1 < arguments.count {
    // 入力先が無いときの札を画像にする
    _ = NSApplication.shared
    guard let image = KeepCard.snapshot("カーソルがない状態でこの入力を使った場合、入力がどこかへ飛びます。なので、そのまま消えないで浮かせておいてほしい。", note: "入力先が見つかりません"),
        let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
        let png = rep.representation(using: .png, properties: [:])
    else { exit(1) }
    try? png.write(to: URL(fileURLWithPath: arguments[index + 1]))
    exit(0)
}

if let index = arguments.firstIndex(of: "--thinkingcheck"), index + 1 < arguments.count {
    // 待ちの表示の1コマを画像にする
    let image = ThinkingBubble.snapshot(name: "qwen3-30b")
    guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
        let png = rep.representation(using: .png, properties: [:])
    else { exit(1) }
    try? png.write(to: URL(fileURLWithPath: arguments[index + 1]))
    exit(0)
}

if let index = arguments.firstIndex(of: "--configcheck"), index + 1 < arguments.count {
    // 設定ファイルの読み書きと、LLMサーバーへの問い合わせを確かめる: --configcheck <フォルダ> [URL]
    let files = ConfigFiles(root: URL(fileURLWithPath: arguments[index + 1]))
    let vocab = files.loadVocab()
    let (commands, keywords) = files.loadCommands()
    let models = files.loadModels()
    print("語彙 \(vocab.map { "\($0.text)=\($0.readings)" })")
    print("指示 \(commands.map { "\($0.trigger)@\($0.model)" }) 合言葉=\(keywords)")
    print("LLM \(models.map { "\($0.name) \($0.url) \($0.model)" })")
    do { try files.save(vocab: vocab, commands: commands, keywords: keywords, models: models) } catch { print("保存失敗 \(error)") }
    if index + 2 < arguments.count {
        let done = DispatchSemaphore(value: 0)
        Task {
            print("一覧 \(await ModelServer.listModels(url: arguments[index + 2], key: ""))")
            done.signal()
        }
        done.wait()
    }
    exit(0)
}

if let index = arguments.firstIndex(of: "--maincheck"), index + 3 < arguments.count {
    // --maincheck 設定の置き場 出力.png 画面[:番号] [履歴の置き場]
    let history = index + 4 < arguments.count ? arguments[index + 4] : nil
    exit(renderMainCheck(root: arguments[index + 1], out: arguments[index + 2], page: arguments[index + 3], history: history) ? 0 : 1)
}

if let index = arguments.firstIndex(of: "--markcheck"), index + 1 < arguments.count {
    // 送った後の印を出す位置を、今の前面のアプリで計算して出力（印は出さない）: --markcheck <入れた文として探す文字>
    let (center, screen) = Popup.markSpot(fallback: nil, typed: arguments[index + 1])
    if let app = ProcessInfo.processInfo.environment["MARK_APP"] {
        print("\(app): \(String(describing: Popup.terminalCaretCheck(bundleID: app, typed: arguments[index + 1])))")
    }
    print("前面: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") 位置: \(center) 画面: \(screen)")
    exit(0)
}

if let index = arguments.firstIndex(of: "--filecheck"), index + 1 < arguments.count {
    // ファイルの文字起こしを、画面を出さずに1本通す: --filecheck <音声か動画>（残した書き起こしは最後に消す）
    let job = FileTranscriber.shared
    job.places = Places.find()
    job.tier = { ProcessInfo.processInfo.environment["TIER"] ?? "auto" }
    job.log = { print($0) }
    job.start(URL(fileURLWithPath: arguments[index + 1]))
    var lastStage = ""
    let began = Date()
    let env = ProcessInfo.processInfo.environment
    let pauseAt = env["PAUSE_AT"].flatMap(Double.init), stopAt = env["STOP_AT"].flatMap(Double.init)
    var pausedOnce = false, resumed = false, stopped = false
    while job.busy {
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let t = Date().timeIntervalSince(began)
        if let pauseAt, t >= pauseAt, !pausedOnce { pausedOnce = true; job.pause(true); print("一時停止 \(job.done)/\(job.total)") }
        if let pauseAt, t >= pauseAt + 4, !resumed { resumed = true; print("再開前 \(job.done)/\(job.total)"); job.pause(false) }
        if let stopAt, t >= stopAt, !stopped { stopped = true; job.stop() }
        if job.stageTitle != lastStage { lastStage = job.stageTitle; print("段: \(lastStage) \(job.done)/\(job.total)") }
    }
    print("結果: \(job.phase) \(job.message) 字数 \(job.text.count) 長さ \(job.minutes)分")
    print(String(job.text.prefix(200)))
    if let first = job.saved.first, first.name.hasSuffix((arguments[index + 1] as NSString).lastPathComponent.components(separatedBy: ".").first ?? "") {
        print("残した: \(first.url.lastPathComponent)")
        print((try? String(contentsOf: first.url, encoding: .utf8)).map { String($0.prefix(600)) } ?? "")
        try? FileManager.default.removeItem(at: first.url)
    }
    exit(job.phase == .done ? 0 : 1)
}

if let index = arguments.firstIndex(of: "--settingscheck"), index + 2 < arguments.count {
    // 設定画面を画面には出さずに描いて画像にする: --settingscheck <フォルダ> out.png [commands|models|vocab]
    let tab = index + 3 < arguments.count ? arguments[index + 3] : ""
    exit(renderSettingsCheck(root: arguments[index + 1], out: arguments[index + 2], tab: tab) ? 0 : 1)
}

if let index = arguments.firstIndex(of: "--downloadcheck"), index + 1 < arguments.count {
    // 日本語の音声認識モデルを、アプリと同じ取得の処理で、指定の（空の）置き場に取る: --downloadcheck <置き場>
    // 取ってから SHA-256 を確かめ、そろったかを表示する。録音・キーの見張り・エンジンの起動はしない
    _ = NSApplication.shared
    let home = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let library = ModelLibrary(places: Places(kind: .bundled, home: home, projectRoot: nil, engine: nil, bundledModels: nil))
    print("取得前: \(library.hasJapanese ? "そろっている" : "無い")")
    library.download(ModelCatalog.japanese)
    var shown = -1
    let started = Date()
    while library.downloading != nil {
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let percent = Int(library.progress * 100) / 10 * 10
        if percent != shown { shown = percent; print("\(percent)%"); fflush(stdout) }
    }
    print(library.message)
    print("取得後: \(library.hasJapanese ? "そろっている" : "無い")（\(Int(Date().timeIntervalSince(started)))秒）")
    exit(library.hasJapanese ? 0 : 1)
}

if let index = arguments.firstIndex(of: "--onboardingcheck"), index + 1 < arguments.count {
    // 初めての案内の各段を、画面に出さずに描いて画像にする: --onboardingcheck out（out-0.png … out-4.png）
    // 設定や進み具合は書き換えない（読むだけ）。モデルの段は、空の置き場で描く
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("koesama-onboardingcheck-\(UUID().uuidString)")
    let settings = SettingsModel(files: ConfigFiles(root: home))
    settings.library = ModelLibrary(places: Places(kind: .development, home: home, projectRoot: nil, engine: nil, bundledModels: nil))
    var ok = true
    for step in OnboardingModel.Step.allCases {
        // 暗い表示は、この描き方では文字が写らない（窓の地を塗っても白くなる）ので、明るい表示だけ
        let out = URL(fileURLWithPath: "\(arguments[index + 1])-\(step.rawValue).png")
        ok = OnboardingWindow.snapshot(settings: settings, step: step, dark: false, out: out) && ok
    }
    // 取得中のモデルの段（0.18.2: 札を足して窓からはみ出したので、取得中の形も描いて確かめる）
    if let library = settings.library, let llm = ModelCatalog.downloadable.last(where: { $0.tier != nil }) {
        library.previewDownloading([ModelCatalog.japanese.id, llm.id], progress: [0.37, 0.01])
        let out = URL(fileURLWithPath: "\(arguments[index + 1])-models-busy.png")
        ok = OnboardingWindow.snapshot(settings: settings, step: .models, dark: false, out: out) && ok
    }
    try? FileManager.default.removeItem(at: home)
    exit(ok ? 0 : 1)
}

if let index = arguments.firstIndex(of: "--warmupcheck"), index + 1 < arguments.count {
    // 「話してみる」の段の待っている札（0.18.0）を、取得中・読み込み中・準備ができたの3つの形で画像にする:
    // --warmupcheck out（out-download.png、out-loading.png、out-ready.png）
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    KoeGlyph.register()
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("koesama-warmupcheck-\(UUID().uuidString)")
    let library = ModelLibrary(places: Places(kind: .development, home: home, projectRoot: nil, engine: nil, bundledModels: nil))
    let ok = WarmUpCard.snapshots(library: library, out: arguments[index + 1])
    try? FileManager.default.removeItem(at: home)
    exit(ok ? 0 : 1)
}

if let index = arguments.firstIndex(of: "--barcheck"), index + 1 < arguments.count {
    // 録音中の上の1行（0.10.0）と、送った後の印を画像にする: --barcheck out（out-listen.png、out-text.png、out-mark.png、out-mark-hover.png）
    _ = NSApplication.shared
    func write(_ image: NSImage?, _ name: String) {
        guard let tiff = image?.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { exit(1) }
        try? png.write(to: URL(fileURLWithPath: "\(arguments[index + 1])-\(name).png"))
    }
    let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Notes.app")
    let levels: [CGFloat] = (0..<40).map { CGFloat(max(0, 0.32 + 0.3 * sin(Double($0) * 0.45))) }
    let listen = Popup()
    listen.context = Popup.Context(icon: icon, text: "メモ  ·  音声入力  ·  整え: Gemma 4 12B")
    write(listen.waveSnapshot(tag: "日本語", levels: levels), "listen")
    let text = Popup()
    text.context = Popup.Context(icon: icon, text: "メモ  ·  音声入力  ·  指示: 短くして")
    write(text.snapshot("明日の会議は午後3時からです。資料は今日中に送ってください。", badge: "短くして"), "text")
    write(AfterMark.snapshot(hover: false), "mark")
    write(AfterMark.snapshot(hover: true), "mark-hover")
    exit(0)
}
if let index = arguments.firstIndex(of: "--badgecheck"), index + 1 < arguments.count {
    // 合言葉が通じたときの表示（本文＋指示の札）を画像にする: --badgecheck out.png
    _ = NSApplication.shared
    let popup = Popup()
    guard let image = popup.snapshot("明日の会議は午後3時からです。資料は今日中に送ってください。", badge: "英語にして"),
        let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    else { exit(1) }
    try? png.write(to: URL(fileURLWithPath: arguments[index + 1]))
    exit(0)
}

if let index = arguments.firstIndex(of: "--listcheck"), index + 1 < arguments.count {
    // 録音中に 0 を押している間の、指示の一覧を画像にする: --listcheck out.png
    _ = NSApplication.shared
    let names = ["英語にして", "丁寧にして", "箇条書きにして", "誤変換を直して", "書き言葉にして", "短くして", "メールにして",
                 "やわらかくして", "AIへの指示にして", "要約して", "やることにして", "数字を直して"]
    let items = names.enumerated().map { CommandList.Item(title: $1, model: $0 == 3 ? "外部のLLM" : nil) }
    guard let image = CommandList.snapshot(items, selected: 4),
        let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    else { exit(1) }
    try? png.write(to: URL(fileURLWithPath: arguments[index + 1]))
    exit(0)
}

if let index = arguments.firstIndex(of: "--wavecheck"), index + 1 < arguments.count {
    // 話し始める前の表示（言語の名前と波形）を画像にする: --wavecheck out（out-ja.png、out-en.png）
    _ = NSApplication.shared
    let levels: [CGFloat] = (0..<40).map { i in
        let t = Double(i)
        return CGFloat(max(0, 0.32 + 0.3 * sin(t * 0.45) + 0.18 * sin(t * 1.3)))  // 話している声の見本
    }
    for (name, tag) in [("ja", "日本語"), ("en", "English")] {
        let popup = Popup()
        guard let image = popup.waveSnapshot(tag: tag, levels: levels),
            let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { exit(1) }
        try? png.write(to: URL(fileURLWithPath: "\(arguments[index + 1])-\(name).png"))
    }
    exit(0)
}

if let index = arguments.firstIndex(of: "--dustcheck"), index + 1 < arguments.count {
    // 合言葉が塵になって消える途中を写す: --dustcheck out（out-1.png … out-4.png）
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let popup = Popup()
    let body = "明日の会議は午後3時からです"
    popup.show(body + "。ジャービスよ")
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    popup.show(body, badge: "", dust: (body + "。ジャービスよ", "ジャービスよ"))
    for (shot, wait) in [0.06, 0.12, 0.2, 0.3].enumerated() {
        RunLoop.main.run(until: Date().addingTimeInterval(wait))
        if let image = CGWindowListCreateImage(
            .null, .optionIncludingWindow, CGWindowID(popup.windowNumber), [.boundsIgnoreFraming, .bestResolution]),
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        {
            try? png.write(to: URL(fileURLWithPath: "\(arguments[index + 1])-\(shot + 1).png"))
        }
    }
    exit(0)
}

if arguments.contains("--popupcheck") {
    // 画面には出さず、長い文字がどう切られるかだけ表示する
    let popup = Popup()
    let unit = "これはポップアップの折り返しを確かめるための長い文です。"
    for count in [1, 3, 6, 12, 40] {
        let text = String(repeating: unit, count: count) + "ここが末尾"
        let (shown, size, lineHeight) = popup.fit(text)
        let lines = Int((size.height / lineHeight).rounded())
        print("\(text.count)字 → \(shown.count)字を\(lines)行で表示、末尾=\(shown.suffix(5))、先頭=\(shown.prefix(6))")
    }
    exit(0)
}

// ここまでのどの確認用の指定にも当たらなかった「--」付きの引数は、打ち間違いか、古い実行ファイルに新しい指定を渡したもの。
// そのままアプリとして立ち上がると、起動中のアプリと二重に録音・入力してしまうので、何もせず終わる
if let unknown = arguments.dropFirst().first(where: { $0.hasPrefix("--") }) {
    FileHandle.standardError.write(Data("知らない指定です: \(unknown)\n".utf8))
    exit(2)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

func runSelfTest(file: URL) -> Int32 {
    guard let places = Places.find() else {
        print("エンジンが見つかりません")
        return 1
    }
    let pcm: Data
    do {
        pcm = try loadPCM(file: file)
    } catch {
        print("音声を読めません: \(error.localizedDescription)")
        return 1
    }
    print("音声: \(pcm.count / 2) サンプル（\(String(format: "%.1f", Double(pcm.count) / 32000))秒）")
    let engine = EngineProcess()
    var result: Int32 = 1
    engine.onMessage = { message in
        switch message {
        case .ready(let words, let commands):
            print("ready（登録語 \(words)、数字キーの指示 \(commands.map { $0.trigger })）")
            engine.sendStart()
            let step = 960  // 30ms
            var offset = 0
            while offset < pcm.count {
                engine.sendAudio(pcm.subdata(in: offset..<min(offset + step, pcm.count)))
                offset += step
            }
            engine.sendStop()
        case .update(let settled, let pending, let stable, let modelMs, _, _):
            print("update settled=\(settled.count)字 stable=\(stable) \(modelMs)ms pending=\(pending)")
        case .polishing(_, let command, _, _):
            print("polishing（指示: \(command ?? "なし")）")
        case .progress(let text, let thinking):
            print("progress \(text.count)字（考え \(thinking)字）")
        case .stopped(let text, let raw, let phrases, let mode, _):
            print("認識（\(phrases)フレーズ）: \(raw)")
            print("stopped[\(mode)]: \(text)")
            result = text.isEmpty ? 1 : 0
            engine.quit()
        case .heard, .repolished, .instructed:
            break
        case .error(let message):
            print("error: \(message)")
        }
    }
    engine.onExit = { _ in CFRunLoopStop(CFRunLoopGetMain()) }
    do {
        try engine.start(places: places, extraArguments: ["--no-save"] + Array(arguments.dropFirst(3)))
    } catch {
        print("認識エンジンを起動できません: \(error.localizedDescription)")
        return 1
    }
    CFRunLoopRun()
    return result
}
