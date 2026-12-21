import AVFoundation
import CryptoKit
import AppKit

// haas2me-app                    メニューバーに常駐（右Optionで録音）
// haas2me-app --selftest a.wav   マイクも画面も使わず、ファイルをエンジンに流して結果を表示（配線の確認用）

// エンジンへのパイプが閉じていても落ちない（書いた側にエラーで返す）。文字起こしの音声をパイプで流すため（2.0.0b10）
signal(SIGPIPE, SIG_IGN)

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
    // 試験の鍵（KOESAMA_CHAT_KEY=test）の時は、本物の書き起こしの置き場を使わない（古い平文を試験の鍵で封じてしまわないように）
    if ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY"] == "test" {
        FileTranscriber.folderOverride = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("koesama-filecheck-\(getpid())", isDirectory: true)
    }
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
        let raw = (try? Data(contentsOf: first.url)) ?? Data()
        print("残した: \(first.name)（\(first.url.lastPathComponent)、封じてある: \(ChatVault.isSealed(raw))）")
        print(Transcript.read(first.url).map { String($0.markdown.prefix(600)) } ?? "（開けない）")
        try? FileManager.default.removeItem(at: first.url)
    }
    if let folder = FileTranscriber.folderOverride { try? FileManager.default.removeItem(at: folder) }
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

if let index = arguments.firstIndex(of: "--agentcheck"), index + 3 < arguments.count {
    // --agentcheck 作業用のフォルダ files.json 計画の文: フォルダの整理を、本物のファイルで実行して元に戻す（2.0）
    let root = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    AgentModel.recordFolder = root.appendingPathComponent(".records", isDirectory: true)
    let manager = FileManager.default
    try? manager.removeItem(at: root)
    try! manager.createDirectory(at: root.appendingPathComponent("仕事"), withIntermediateDirectories: true)
    let listed = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: arguments[index + 2]))) as! [[String: String]]
    let names = listed.map { $0["name"]! }
    for name in names { try! Data(name.utf8).write(to: root.appendingPathComponent(name)) }
    // 同じ名前が移し先に先にある時（上書きしないか）
    try! manager.createDirectory(at: root.appendingPathComponent("写真"), withIntermediateDirectories: true)
    try! Data("先にあった".utf8).write(to: root.appendingPathComponent("写真/IMG_4821.HEIC"))
    let before = Set(try! manager.contentsOfDirectory(atPath: root.path))
    let text = try! String(contentsOfFile: arguments[index + 3], encoding: .utf8)
    guard let plan = AgentModel.parse(text, files: names) else { print("NG 計画を読めない"); exit(1) }
    print("計画: \(plan.moves.count)件、\(Set(plan.moves.map(\.folder)).count)フォルダ")
    print("移し先の掃除: \(AgentModel.cleanFolder("../外へ") ?? "nil")、\(AgentModel.cleanFolder("/a/b/c") ?? "nil")、\(AgentModel.cleanFolder(".隠し") ?? "nil")")
    let agent = AgentModel.shared
    var moves = plan.moves
    moves[0].include = false  // 外したものは動かさない
    agent.preview(folder: root, summary: plan.summary, moves: moves, stage: .review)
    agent.run()
    var ok = true
    let record = agent.last!
    let stayed = manager.fileExists(atPath: root.appendingPathComponent(moves[0].name).path)
    print("\(stayed ? "OK" : "NG") 外したファイルは元の場所: \(moves[0].name)")
    ok = ok && stayed
    print("\(record.moved.count == moves.count - 1 ? "OK" : "NG") 移した数 \(record.moved.count)／\(moves.count - 1)")
    ok = ok && record.moved.count == moves.count - 1
    let kept = (try? String(contentsOfFile: root.appendingPathComponent("写真/IMG_4821.HEIC").path, encoding: .utf8)) == "先にあった"
    let renamed = manager.fileExists(atPath: root.appendingPathComponent("写真/IMG_4821 2.HEIC").path)
    print("\(kept && renamed ? "OK" : "NG") 同じ名前は上書きせず「IMG_4821 2.HEIC」に")
    ok = ok && kept && renamed
    agent.undo()
    let after = Set(try! manager.contentsOfDirectory(atPath: root.path)).subtracting([".records"])
    let back = after == before
    print("\(back ? "OK" : "NG") 元に戻すと、最初と同じ（作ったフォルダも片付く）: \(after.symmetricDifference(before).sorted())")
    ok = ok && back
    let photo = (try? String(contentsOfFile: root.appendingPathComponent("写真/IMG_4821.HEIC").path, encoding: .utf8)) == "先にあった"
    print("\(photo ? "OK" : "NG") 先にあったファイルは残る")
    exit(ok && photo ? 0 : 1)
}
if let index = arguments.firstIndex(of: "--agentrun"), index + 3 < arguments.count {
    // --agentrun 仕事 フォルダ 出力.json [頼み] [--execute] [--undo]: エージェントを本物のエンジンで最後まで動かす（2.0.0b6、確かめ用）。
    // エンジンは KOESAMA_ENGINE（実行ファイル）と KOESAMA_ENGINE_ARGS（空白区切り）で起動する。画面は出さない
    guard let task = AgentTask(rawValue: arguments[index + 1]) else { print("知らない仕事"); exit(2) }
    let folder = URL(fileURLWithPath: arguments[index + 2], isDirectory: true)
    let output = URL(fileURLWithPath: arguments[index + 3])
    let rest = Array(arguments[(index + 4)...])
    let wish = rest.first { !$0.hasPrefix("--") } ?? task.defaultInstruction
    let env = ProcessInfo.processInfo.environment
    AgentModel.recordFolder = output.deletingLastPathComponent().appendingPathComponent(".agent-records", isDirectory: true)
    let agent = AgentModel.shared
    var timings: [[String: Any]] = []
    var asked: [String: (Date, String)] = [:]
    var engineReady = task == .duplicates
    let process = Process()
    let input = Pipe(), outputPipe = Pipe()
    func send(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(10)
        input.fileHandleForWriting.write(data)
    }
    if task != .duplicates {
        guard let engine = env["KOESAMA_ENGINE"] else { print("KOESAMA_ENGINE が要ります"); exit(2) }
        process.executableURL = URL(fileURLWithPath: engine)
        process.arguments = (env["KOESAMA_ENGINE_ARGS"] ?? "").split(separator: " ").map(String.init)
        process.standardInput = input
        process.standardOutput = outputPipe
        process.standardError = FileHandle(forWritingAtPath: "/dev/null")
        try! process.run()
        Thread.detachNewThread {
            var buffer = Data()
            while true {
                let chunk = outputPipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 10) {
                    let line = buffer[buffer.startIndex ..< newline]
                    buffer.removeSubrange(buffer.startIndex ... newline)
                    guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let type = object["type"] as? String else { continue }
                    DispatchQueue.main.async {
                        let id = object["id"] as? String ?? ""
                        switch type {
                        case "ready":
                            engineReady = true
                            LLMName.shared.current = object["llm"] as? String ?? ""
                        case "agent_progress": agent.progress(id: id, tokens: object["tokens"] as? Int ?? 0)
                        case "agent_plan":
                            if let (start, name) = asked[id] {
                                timings.append(["name": name, "seconds": Date().timeIntervalSince(start), "answer": object["text"] as? String ?? ""])
                            }
                            agent.planned(id: id, text: object["text"] as? String ?? "", seconds: (object["seconds"] as? NSNumber)?.doubleValue)
                        case "agent_error": agent.failed(id: id, message: object["message"] as? String ?? "")
                        case "chat_done": agent.interrupted(id: id)
                        default: break
                        }
                    }
                }
            }
        }
    }
    agent.sendToEngine = { id, instruction, files, folders in
        asked[id] = (Date(), "（計画）")
        send(["type": "agent_plan", "id": id, "instruction": instruction, "files": files, "folders": folders])
    }
    agent.askEngine = { id, task, name, instruction, text, image in
        asked[id] = (Date(), name)
        var message: [String: Any] = ["type": "agent_ask", "id": id, "task": task, "name": name, "instruction": instruction, "text": text]
        if let image { let field = AgentModel.imageField(image); message[field.key] = field.value }
        send(message)
    }
    agent.cancelInEngine = { id in send(["type": "chat_cancel", "id": id]) }
    let loadStart = Date()
    while !engineReady, Date().timeIntervalSince(loadStart) < 300 { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
    guard engineReady else { print("エンジンが準備できません"); exit(1) }
    let started = Date()
    agent.task = task
    agent.folder = folder
    agent.instruction = wish
    agent.start()
    while agent.planning, Date().timeIntervalSince(started) < 3600 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    var result: [String: Any] = [
        "task": task.rawValue, "instruction": wish, "model": LLMName.shared.current, "load_seconds": started.timeIntervalSince(loadStart),
        "seconds": Date().timeIntervalSince(started), "summary": agent.summary, "error": agent.error ?? "", "stage": "\(agent.stage)",
        "file_count": agent.fileCount, "timings": timings,
        "moves": agent.moves.map { ["name": $0.name, "folder": $0.folder, "keep": $0.keep ?? "", "include": $0.include] },
        "items": agent.items.map { ["name": $0.name, "text": $0.text, "kind": $0.kind, "date": $0.date, "party": $0.party, "total": $0.total,
                                    "currency": $0.currency, "note": $0.note, "line": $0.line, "include": $0.include] },
    ]
    if rest.contains("--execute"), agent.stage == .review {
        agent.run()
        result["executed"] = ["error": agent.error ?? "", "moved": agent.last?.moved.map { ["from": $0.from, "to": $0.to] } ?? [],
                              "created": agent.last?.createdFiles ?? []]
        if rest.contains("--undo") {
            agent.undo()
            result["undone"] = agent.error ?? "ok"
        }
    }
    if task != .duplicates {
        send(["type": "quit"])
        process.waitUntilExit()
    }
    let data = try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
    try! data.write(to: output)
    print("\(task.rawValue): \(agent.stage) \(String(format: "%.1f", Date().timeIntervalSince(started)))秒 \(agent.summary) \(agent.error ?? "")")
    exit(0)
}
if let index = arguments.firstIndex(of: "--previewcheck"), index + 2 < arguments.count {
    // 付けたファイルを見る窓の中身を写す: --previewcheck 出力.png 元のファイル（2.0.0b10）
    exit(renderPreviewCheck(out: arguments[index + 1], source: URL(fileURLWithPath: arguments[index + 2])) ? 0 : 1)
}
if let index = arguments.firstIndex(of: "--vaultsheetcheck"), index + 2 < arguments.count {
    guard ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY"] == "test" else { print("KOESAMA_CHAT_KEY=test を付けてください"); exit(2) }
    if let home = ProcessInfo.processInfo.environment["KOESAMA_HOME"] { ChatModel.file = URL(fileURLWithPath: home).appendingPathComponent("chat.json") }
    exit(renderVaultSheetCheck(out: arguments[index + 1], mode: arguments[index + 2]) ? 0 : 1)
}
if let index = arguments.firstIndex(of: "--chatdoccheck"), index + 2 < arguments.count {
    // --chatdoccheck 作業用のフォルダ 書類のフォルダ: 書類を付ける（PDF・Word・Excel・PowerPoint）と iCloud に置く（2.0.0b8）。KOESAMA_CHAT_KEY=test で
    guard ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY"] == "test" else { print("KOESAMA_CHAT_KEY=test を付けてください"); exit(2) }
    let root = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    let docs = URL(fileURLWithPath: arguments[index + 2], isDirectory: true)
    let manager = FileManager.default
    try? manager.removeItem(at: root)
    try! manager.createDirectory(at: root.appendingPathComponent("local"), withIntermediateDirectories: true)
    var ok = true
    func expect(_ good: Bool, _ label: String) {
        print("\(good ? "OK" : "NG") \(label)")
        ok = ok && good
    }
    // 取り出し
    func text(_ name: String) -> String { (try? DocText.read(docs.appendingPathComponent(name)).get()) ?? "" }
    let sheet = text("家計.xlsx")
    expect(sheet.contains("## 11月") && sheet.contains("| 家賃 |  | 98000 |") && sheet.contains("## 12月") && sheet.contains("| メモ | TRUE |"),
           "Excel: シート名、空いた列、共有文字（ふりがなは除く）、文字の直書き、真偽")
    expect(!sheet.contains("ヤチン"), "Excel: ふりがなは入れない")
    let slides = text("説明.pptx")
    expect(slides.contains("## スライド 1") && slides.contains("月額 980円") && slides.contains("## スライド 2"), "PowerPoint: スライドごとの段落")
    expect(text("議事.docx").contains("19,800円"), "Word: 本文")
    expect(text("請求.pdf").contains("8,432"), "PDF: 文字のある PDF")
    expect(DocText.read(docs.appendingPathComponent("スキャン.pdf")) == .failure(.empty), "PDF: 文字の無い PDF は empty（画像にする）")
    if case .failure(.unsupported(let message)) = DocText.read(docs.appendingPathComponent("古い.xls")) { expect(message.contains(".xlsx"), "古い .xls は理由つきで断る") } else { expect(false, "古い .xls は理由つきで断る") }
    // チャットに付ける
    ChatModel.file = root.appendingPathComponent("local/chat.json")
    ChatModel.iCloudRoot = root.appendingPathComponent("iCloud/KoeSama", isDirectory: true)
    let chat = ChatModel.shared
    for name in ["家計.xlsx", "議事.docx", "請求.pdf"] { chat.attach(file: docs.appendingPathComponent(name)) }
    expect(chat.fileAttachments.map(\.name) == ["家計.xlsx", "議事.docx", "請求.pdf"], "付けた書類 3件（\(chat.fileAttachments.map(\.name))）")
    let stored = chat.fileAttachments.flatMap { [$0.textFile, $0.original] }.compactMap { try? Data(contentsOf: ChatModel.imageURL($0)) }
    expect(stored.count == 6 && stored.allSatisfy(ChatVault.isSealed) && !stored.contains { $0.range(of: Data("98000".utf8)) != nil }, "書類の文字と元のファイルは封じて置く（平文が残らない）")
    let note = ChatModel.documentText(chat.fileAttachments)
    expect(note.contains("【付けたファイル「家計.xlsx」の中身】") && note.contains("98000") && note.contains("19,800円"), "モデルに渡す文に書類の中身")
    let opened = ChatVault.openFile(ChatModel.imageURL(chat.fileAttachments[1].original))
    expect(opened != nil && opened == (try? Data(contentsOf: docs.appendingPathComponent("議事.docx"))), "開く時はメモリの中で元のファイルに戻る（平文の写しを作らない）")
    chat.attach(file: docs.appendingPathComponent("スキャン.pdf"))
    expect(chat.attachments.count >= 1, "文字の無い PDF はページを画像にして付ける（\(chat.attachments.count)枚）")
    chat.attach(file: docs.appendingPathComponent("古い.xls"))
    expect(chat.error?.contains(".xlsx") ?? false, "読めない形は理由を出す")
    // 送ったことにして保存（エンジンは使わない）
    var sentMessages: [[String: Any]] = []
    chat.sendToEngine = { _, messages in sentMessages = messages }
    try? manager.removeItem(at: ChatVault.tempFolder)
    chat.draft = "家賃はいくら？"
    chat.send()
    let blobs = sentMessages.last?["image_data"] as? [String] ?? []
    expect(!blobs.isEmpty && blobs.allSatisfy { Data(base64Encoded: $0).flatMap(NSImage.init(data:)) != nil } && sentMessages.last?["images"] == nil,
           "エンジンには画像を base64 で渡す（\(blobs.count)枚。パスは渡さない）")
    expect(!manager.fileExists(atPath: ChatVault.tempFolder.path), "送る時に平文の一時ファイルを作らない")
    chat.done(id: chat.messages.last!.id.uuidString, text: "98,000円です。", seconds: 1, cancelled: false)
    Thread.sleep(forTimeInterval: 1.0)
    let saved = chat.conversations.first
    expect(saved?.messages.first?.files.count == 3, "書類は会話に残る")
    // iCloud に置く
    try! manager.createDirectory(at: root.appendingPathComponent("iCloud"), withIntermediateDirectories: true)
    let localChats = root.appendingPathComponent("local/chats")
    let notice = chat.setICloud(true)
    let moved = (try? manager.contentsOfDirectory(atPath: ChatModel.iCloudRoot.appendingPathComponent("chats").path)) ?? []
    expect(notice.contains("iCloud") && moved.count == 1 && ((try? manager.contentsOfDirectory(atPath: localChats.path)) ?? []).isEmpty, "オンにすると iCloud のフォルダへ移す（この Mac には残さない）")
    let cloudImages = (try? manager.contentsOfDirectory(atPath: ChatModel.iCloudRoot.appendingPathComponent("chat-images").path)) ?? []
    expect(cloudImages.count >= 7, "画像と書類も移す（\(cloudImages.count)件）")
    expect(chat.conversations.count == 1 && chat.messages.count == 2, "移した後も会話が開いている")
    // ほかの Mac が同じ会話に書いた（iCloud がぶつけて「… 2.json」を作った）
    var theirs = saved!
    theirs.messages.append(ChatMessage(role: "user", text: "ほかの Mac から: 電気代は？"))
    theirs.updated = Date().addingTimeInterval(60)
    try! ChatVault.seal(try! JSONEncoder().encode(theirs))!.write(to: ChatModel.iCloudRoot.appendingPathComponent("chats/\(theirs.id.uuidString) 2.json"))
    try! Data().write(to: ChatModel.iCloudRoot.appendingPathComponent("chats/.ABC.json.icloud"))  // まだ降りてきていない会話
    chat.refreshFromDisk()
    let names = ((try? manager.contentsOfDirectory(atPath: ChatModel.iCloudRoot.appendingPathComponent("chats").path)) ?? []).filter { !$0.hasPrefix(".") }
    expect(chat.messages.count == 3 && names == [theirs.id.uuidString + ".json"], "ぶつかった写しは新しい方を残し、正しい名前に1つにまとめる（\(names)）")
    expect(chat.pendingDownloads == 1, "降りてきていない会話を数える")
    // オフ: この Mac に戻し、iCloud の写しは残す
    let back = chat.setICloud(false)
    expect(back.contains("戻しました") && ((try? manager.contentsOfDirectory(atPath: localChats.path)) ?? []).contains(theirs.id.uuidString + ".json"), "オフにするとこの Mac に戻す")
    expect(manager.fileExists(atPath: ChatModel.iCloudRoot.appendingPathComponent("chats/\(theirs.id.uuidString).json").path), "iCloud の写しはほかの Mac のために残す")
    expect(chat.messages.count == 3 && chat.messages.first?.files.count == 3, "戻した後も書類つきの会話が開く")
    exit(ok ? 0 : 1)
}
if let index = arguments.firstIndex(of: "--meetingcheck"), index + 3 < arguments.count {
    // --meetingcheck 作業のフォルダ 自分.wav 相手.wav: 会議の録音を、マイクと Mac の音の代わりに WAV を流して最後まで通す（2.0.0b11）。KOESAMA_CHAT_KEY=test で
    guard ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY"] == "test" else { print("KOESAMA_CHAT_KEY=test を付けてください"); exit(2) }
    let root = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    let manager = FileManager.default
    try? manager.removeItem(at: root)
    MeetingStore.folderOverride = root
    var failures = 0
    func expect(_ ok: Bool, _ what: String) { print((ok ? "OK " : "NG ") + what); if !ok { failures += 1 } }
    func wav(_ path: String) -> Data { (try? Data(contentsOf: URL(fileURLWithPath: path))).map { Data($0.dropFirst(44)) } ?? Data() }
    let micPCM = wav(arguments[index + 2]), sysPCM = wav(arguments[index + 3])
    let meeting = MeetingRecorder.shared
    meeting.places = Places.find()
    meeting.tier = { ProcessInfo.processInfo.environment["TIER"] ?? "auto" }
    meeting.log = { print($0) }
    meeting.testSources = (micPCM, sysPCM)
    MeetingPanel.shared.show()  // 始める前に作った小窓が、録音中に閉じていないこと
    meeting.start(title: "面談の試験")
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    expect(MeetingPanel.shared.visible, "録音を始めると小窓が出ている")
    let panelSize = MeetingPanel.shared.size
    let began = Date()
    while meeting.phase == .recording, Date().timeIntervalSince(began) < 120 {
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        if Double((meeting.session?.seconds ?? 0)) * 32000 >= Double(max(micPCM.count, sysPCM.count)) - 3200 { break }
    }
    while meeting.latest.count < 2, Date().timeIntervalSince(began) < 300 { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    if let snap = ProcessInfo.processInfo.environment["MEETING_SNAP"] { MeetingPanel.shared.snapshot(snap + "/real-panel.png") }
    expect(MeetingPanel.shared.contentFits, "小窓の中身が窓に収まっている")
    expect(!meeting.latest.isEmpty && MeetingPanel.shared.size == panelSize, "文字起こしが出ても小窓の大きさは同じ（\(panelSize) → \(MeetingPanel.shared.size)、\(meeting.latest.count)区間）")
    let snap = ProcessInfo.processInfo.environment["MEETING_SNAP"]
    if let snap { renderMeetingPanelSnapshot(meeting, out: snap + "/panel.png") }
    print("流した: \(meeting.session?.seconds ?? 0)秒 警告: \(meeting.warnings)")
    meeting.stop()
    while meeting.phase != .idle, Date().timeIntervalSince(began) < 600 { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
    guard let session = meeting.session else { print("NG 録音が無い"); exit(1) }
    let files = (try? manager.contentsOfDirectory(atPath: MeetingStore.directory(session.id).path)) ?? []
    print("ファイル: \(files.sorted())")
    expect(files.contains("session.kss") && files.contains("mic-000.ksa") && files.contains("sys-000.ksa"), "録音のファイルができた")
    let raw = files.compactMap { try? Data(contentsOf: MeetingStore.directory(session.id).appendingPathComponent($0)) }
    expect(!raw.contains { $0.range(of: Data("caff".utf8)) != nil || $0.range(of: Data("面談".utf8)) != nil }, "音声も題名も平文で置いていない")
    if let snap {
        MeetingPageModel.shared.selected = session.id
        renderMeetingSnapshot(MeetingPage { _ in }, size: NSSize(width: 760, height: 900), out: snap + "/page.png")
        MeetingPageModel.shared.selected = nil
    }
    let micBack = KSAFile.track(MeetingStore.audioFiles(session.id, track: 0))
    expect(abs(micBack.count - micPCM.count) < 32000, "自分のトラックを戻すと元の長さ（\(micBack.count / 32000)秒 / \(micPCM.count / 32000)秒）")
    let text = MeetingRecorder.transcript(session)
    print(text)
    let mine = session.segments.filter { $0.track == 0 }.map(\.text).joined(), theirs = session.segments.filter { $0.track == 1 }.map(\.text).joined()
    expect(mine.contains("睡眠") && !mine.contains("目が覚め"), "自分の声は「自分」に")
    expect(theirs.contains("目が覚め") && !theirs.contains("睡眠"), "相手の声は「相手」に")
    expect(session.ended != nil && !session.interrupted, "終わりの印がある")
    let m4a = root.appendingPathComponent("out.m4a")
    expect(MeetingRecorder.writeM4A(session, to: m4a) && ((try? AVAudioFile(forReading: m4a)).map { $0.length > 16000 } ?? false), "m4a に書き出せる")
    // アプリの中で聞く: 開きながら混ぜた音が、まとめて戻した音と同じ
    let player = MeetingPlayer.shared
    player.open(session)
    while !player.testReady, Date().timeIntervalSince(began) < 900 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    let whole = MeetingRecorder.mixed(session)
    var worst: Float = 0
    for from in [0, 3 * 16000 + 123, 33 * 16000] {
        let part = player.testMixed(from: from, count: 4 * 16000)
        whole.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0 ..< part.count where from + i < s.count { worst = max(worst, abs(part[i] - Float(s[from + i]) / 32768)) }
        }
    }
    expect(worst < 0.001, "開きながら混ぜた音が、まとめて戻した音と同じ（差 \(worst)）")
    let created = Date()
    player.close()
    expect(((try? manager.contentsOfDirectory(atPath: MeetingStore.directory(session.id).path)) ?? []).count == files.count
           && !((try? manager.contentsOfDirectory(at: manager.temporaryDirectory, includingPropertiesForKeys: [.creationDateKey])) ?? [])
               .contains { !$0.hasDirectoryPath && ((try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) > began && ((try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) < created.addingTimeInterval(1) },
           "聞いてもファイルを作らない")
    // 途中で止まった録音として文字起こしし直す
    var broken = session
    broken.ended = nil
    broken.segments = []
    MeetingStore.save(broken)
    meeting.reload()
    expect(meeting.sessions.first?.interrupted == true, "終わりの印が無いと「途中で止まった録音」")
    meeting.retranscribe(broken)
    while meeting.phase != .idle, Date().timeIntervalSince(began) < 900 { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
    let again = MeetingStore.load(session.id)
    expect((again?.segments.count ?? 0) >= 2 && again?.interrupted == false, "残った音声から文字起こしし直せる（\(again?.segments.count ?? 0)区間）")
    // 音声の保持
    MeetingStore.keepDays = 30
    expect(MeetingStore.prune(now: Date().addingTimeInterval(31 * 86400)) == 1 && MeetingStore.audioFiles(session.id, track: 0).isEmpty
           && MeetingStore.load(session.id)?.segments.isEmpty == false, "30日を過ぎると音声だけ消し、文字起こしは残す")
    UserDefaults.standard.removeObject(forKey: MeetingStore.keepDaysKey)
    print(failures == 0 ? "すべて OK" : "NG \(failures)件")
    exit(failures == 0 ? 0 : 1)
}

if let index = arguments.firstIndex(of: "--tapcheck"), index + 1 < arguments.count {
    // --tapcheck 秒: この Mac から出る音を録って、1秒ごとの大きさを出す（2.0.0b11、プロセスタップの確かめ）
    guard #available(macOS 14.2, *) else { print("macOS 14.2 以降が要ります"); exit(2) }
    let seconds = Double(arguments[index + 1]) ?? 5
    let tap = SystemAudioTap()
    let lock = NSLock()
    var pcm = Data()
    tap.onAudio = { data in lock.lock(); pcm.append(data); lock.unlock() }
    do { try tap.start() } catch { print("始められません: \(error.localizedDescription)"); exit(1) }
    let began = Date()
    var shown = 0
    while Date().timeIntervalSince(began) < seconds {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        lock.lock(); let have = pcm; lock.unlock()
        while (shown + 1) * 32000 <= have.count {
            let slice = have[(have.startIndex + shown * 32000) ..< (have.startIndex + (shown + 1) * 32000)]
            let rms = slice.withUnsafeBytes { raw -> Double in
                let s = raw.bindMemory(to: Int16.self); return (s.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(s.count)).squareRoot() / 32768
            }
            print(String(format: "%2d秒: %.4f", shown + 1, rms))
            shown += 1
        }
    }
    tap.stop()
    print("合計 \(pcm.count / 32000) 秒分")
    exit(0)
}

if let index = arguments.firstIndex(of: "--storebench"), index + 2 < arguments.count {
    // --storebench 作業のフォルダ 件数: 封じた履歴と平文の履歴の読み込みの時間、書き起こしの一覧の時間を測る（2.0.0b10）。KOESAMA_CHAT_KEY=test で
    guard ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY"] == "test" else { print("KOESAMA_CHAT_KEY=test を付けてください"); exit(2) }
    let root = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    let n = Int(arguments[index + 2]) ?? 10000
    let manager = FileManager.default
    try? manager.removeItem(at: root)
    func time(_ label: String, _ repeatCount: Int = 5, _ body: () -> Void) {
        var best = Double.infinity
        for _ in 0 ..< repeatCount { let t = Date(); body(); best = min(best, Date().timeIntervalSince(t)) }
        print(String(format: "%@: %.1fms", label, best * 1000))
    }
    let sample = #"{"app":"メモ","app_id":"com.example.notes","chars":42,"mode":"polish","raw":"きょうはあさからかいぎがあってそのあとしりょうをまとめました","seconds":6.2,"text":"今日は朝から会議があって、その後に資料をまとめました。次は来週の予定を確認します。","time":"2026-11-02T10:00:00","version":"2.0.0b10"}"#
    for (label, sealed) in [("平文", false), ("封じた", true)] {
        History.folder = root.appendingPathComponent(label, isDirectory: true)
        try! manager.createDirectory(at: History.folder, withIntermediateDirectories: true)
        var lines: [String] = []
        for i in 0 ..< n {
            let line = sample.replacingOccurrences(of: "10:00:00", with: String(format: "%02d:%02d:%02d", (i / 3600) % 24, (i / 60) % 60, i % 60))
            lines.append(sealed ? History.seal(line)! : line)
        }
        try! (lines.joined(separator: "\n") + "\n").write(to: History.folder.appendingPathComponent("2026-11.jsonl"), atomically: true, encoding: .utf8)
        time("履歴 \(n)件の最初の読み込み（\(label)）", 1) { _ = History.load() }
        History.enabled = true
        time("1件書き足して読み直す（入力のたび、\(label)）") {
            History.append(HistoryEntry(time: Date(), text: "書き足し", raw: "", seconds: 1, appID: nil, appName: nil, mode: "polish",
                                        instruction: nil, language: "ja", llm: nil, version: nil))
            _ = History.load()
        }
        let stats = HistoryStats(entries: History.load())
        time("ダッシュボード1回分の数え（\(label)）") {
            _ = stats.totalChars; _ = stats.chars(since: stats.startOfToday); _ = stats.chars(since: stats.startOfWeek)
            _ = stats.series(.day, count: 14); _ = stats.series(.weekOfYear, count: 12); _ = stats.byApp; _ = stats.averageChars
        }
    }
    FileTranscriber.folderOverride = root.appendingPathComponent("transcripts", isDirectory: true)
    try! manager.createDirectory(at: FileTranscriber.folder, withIntermediateDirectories: true)
    let long = String(repeating: "[00:00:00] 今日は朝から会議があって、その後に資料をまとめました。次は来週の予定を確認します。\n\n", count: 400)  // 約2万字
    for i in 0 ..< 50 {
        _ = Transcript.write(Transcript.Stored(title: "面談 \(i)", created: Date(), markdown: "# 面談 \(i)\n\n" + long),
                             to: FileTranscriber.folder.appendingPathComponent(UUID().uuidString + ".kst"))
    }
    time("書き起こし50件（各約2万字）の一覧") { FileTranscriber.shared.reloadSaved() }
    let image = Data(count: 4_000_000).map { _ in UInt8.random(in: 0 ... 255) }
    let sealedImage = ChatVault.seal(Data(image))!
    time("4MB の画像を開いて base64 に") { _ = ChatVault.open(sealedImage)!.base64EncodedString() }
    exit(0)
}

if let index = arguments.firstIndex(of: "--storecheck"), index + 1 < arguments.count {
    // --storecheck 作業のフォルダ: 履歴・エージェントの記録・ファイルの書き起こしを封じて置くか（2.0.0b10）。KOESAMA_CHAT_KEY=test で
    guard ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY"] == "test" else { print("KOESAMA_CHAT_KEY=test を付けてください"); exit(2) }
    let root = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    let manager = FileManager.default
    try? manager.removeItem(at: root)
    try! manager.createDirectory(at: root, withIntermediateDirectories: true)
    var failures = 0
    func expect(_ ok: Bool, _ what: String) { print((ok ? "OK " : "NG ") + what); if !ok { failures += 1 } }
    func plainIn(_ folder: URL, _ needle: String) -> Bool {
        let files = (manager.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
        return files.contains { (try? Data(contentsOf: $0))?.range(of: Data(needle.utf8)) != nil }
    }
    // 履歴
    History.folder = root.appendingPathComponent("history", isDirectory: true)
    History.enabled = true
    try! manager.createDirectory(at: History.folder, withIntermediateDirectories: true)
    try! Data(#"{"chars":5,"mode":"polish","raw":"古い平文","text":"古い平文です","time":"2026-11-02T10:00:00"}"#.utf8 + Data("\n".utf8))
        .write(to: History.folder.appendingPathComponent("2026-11.jsonl"))
    expect(History.load().map(\.text) == ["古い平文です"], "履歴: 2.0.0b9 までの平文の行を読める")
    expect(History.sealOldLines() == 1 && !plainIn(History.folder, "古い平文"), "履歴: 平文の行を封じて書き直す")
    expect(History.sealOldLines() == 0, "履歴: 2回目は何もしない")
    History.append(HistoryEntry(time: Date(), text: "新しい入力の文", raw: "あたらしいにゅうりょく", seconds: 2.5, appID: "com.example.notes", appName: "メモ",
                                mode: "polish", instruction: nil, language: "ja", llm: nil, version: "2.0.0b10"))
    var entries = History.load()
    expect(entries.map(\.text) == ["古い平文です", "新しい入力の文"] && entries.last?.appName == "メモ", "履歴: 書き足した行も読める（\(entries.map(\.text))）")
    let lines = ((try? manager.contentsOfDirectory(at: History.folder, includingPropertiesForKeys: nil)) ?? [])
        .flatMap { ((try? String(contentsOf: $0, encoding: .utf8)) ?? "").split(separator: "\n") }
    expect(lines.count == 2 && lines.allSatisfy { $0.hasPrefix(History.sealedPrefix) } && !plainIn(History.folder, "新しい入力") && !plainIn(History.folder, "メモ"),
           "履歴: ファイルの行はすべて封じてあり、文もアプリ名も平文で無い")
    History.delete(entries[0])
    entries = History.load()
    expect(entries.map(\.text) == ["新しい入力の文"], "履歴: 1件消せる")
    let sessions = root.appendingPathComponent("sessions.jsonl")
    try! Data(#"{"time":"2026-11-03T09:00:00","raw":"とりこみ","text":"取り込みの文","mode":"polish"}"#.utf8).write(to: sessions)
    expect(History.importSessions(from: sessions) == 1 && History.load().count == 2 && !plainIn(History.folder, "取り込み"), "履歴: 記録から取り込んだ行も封じる")
    History.deleteAll()
    expect(History.load().isEmpty && !manager.fileExists(atPath: History.folder.path), "履歴: 全部消す（統計のリセット）")
    // エージェントの記録
    AgentModel.recordFolder = root.appendingPathComponent("agent", isDirectory: true)
    try! manager.createDirectory(at: AgentModel.recordFolder, withIntermediateDirectories: true)
    var record = AgentRecord(root: "/Volumes/Work/書類", task: "organize")
    record.time = Date(timeIntervalSince1970: 1_800_000_000)
    try! JSONEncoder().encode(record).write(to: AgentModel.recordFolder.appendingPathComponent("2027-01-15T08-00-00Z.json"))
    let agent = AgentModel()
    expect(agent.last?.root == "/Volumes/Work/書類", "記録: 2.0.0b9 までの平文の記録を読める")
    expect(!plainIn(AgentModel.recordFolder, "someone"), "記録: 読んだ時に封じて書き直す")
    // ファイルの書き起こし
    FileTranscriber.folderOverride = root.appendingPathComponent("transcripts", isDirectory: true)
    try! manager.createDirectory(at: FileTranscriber.folder, withIntermediateDirectories: true)
    try! "# 面談の録音\n\n- 元のファイル: 面談の録音.m4a\n\n[00:00:00] 睡眠について話した。".write(
        to: FileTranscriber.folder.appendingPathComponent("2026-12-01 1000 面談の録音.md"), atomically: true, encoding: .utf8)
    let job = FileTranscriber.shared
    job.reloadSaved()
    let names = (try? manager.contentsOfDirectory(atPath: FileTranscriber.folder.path)) ?? []
    expect(job.saved.map(\.name) == ["面談の録音"], "書き起こし: 平文の Markdown を封じて一覧に出す（\(job.saved.map(\.name))）")
    expect(names.count == 1 && names[0].hasSuffix(".kst") && !names[0].contains("面談") && !plainIn(FileTranscriber.folder, "睡眠"),
           "書き起こし: ファイル名にも中身にも平文が無い（\(names)）")
    expect(job.saved.first.map(FileTranscriber.body(of:)) == "睡眠について話した。", "書き起こし: 本文を開ける")
    if let first = job.saved.first { job.delete(first) }
    expect(job.saved.isEmpty, "書き起こし: 消せる")
    print(failures == 0 ? "すべて OK" : "NG \(failures)件")
    exit(failures == 0 ? 0 : 1)
}

if let index = arguments.firstIndex(of: "--recexportcheck"), index + 2 < arguments.count {
    // --recexportcheck <エンジンが書いた data> <書き出す先>: 開発者向けの録音を平文で書き出せるか（2.0.0b10）。KOESAMA_CHAT_KEY=test で
    guard ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY"] == "test" else { print("KOESAMA_CHAT_KEY=test を付けてください"); exit(2) }
    if arguments.contains("--printkey") { print(ChatVault.key!.withUnsafeBytes { Data($0) }.base64EncodedString()); exit(0) }
    let out = URL(fileURLWithPath: arguments[index + 2], isDirectory: true)
    try? FileManager.default.removeItem(at: out)
    let result = RecordingsExport.export(from: URL(fileURLWithPath: arguments[index + 1], isDirectory: true), to: out)
    print("行 \(result.lines) 音声 \(result.audio) 開けない \(result.unreadable)")
    exit(result.unreadable == 0 && result.audio > 0 ? 0 : 1)
}

if arguments.contains("--chatkeycheck") {
    // --chatkeycheck: 本物のキーチェーンで鍵を作って読み直す（KOESAMA_CHAT_KEY_SERVICE に試験用の名前を付けて。終わったら security で消す）
    guard let service = ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY_SERVICE"], service.contains("test") else { print("KOESAMA_CHAT_KEY_SERVICE に test を含む名前を"); exit(2) }
    let sealed = ChatVault.seal(Data("鍵の試し".utf8))
    print(sealed != nil ? "OK キーチェーンに鍵を作って封じた" : "NG 鍵を作れず、保存しなかった")
    if let key = ChatVault.key {
        let other = SymmetricKey(size: .bits256)
        let swapped = ChatVault.replaceKey(other) && ChatVault.replaceKey(key)
        print(swapped ? "OK 鍵を書き換えて戻せた（SecItemUpdate）" : "NG 鍵を書き換えられない")
    }
    exit(sealed != nil ? 0 : 1)
}
if let index = arguments.firstIndex(of: "--chatvaultcheck"), index + 1 < arguments.count {
    // --chatvaultcheck 作業用のフォルダ: 会話の暗号化と平文からの移し替え、過去の会話の参照（2.0.0b6）。KOESAMA_CHAT_KEY=test で動かす
    guard ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY"] == "test" else { print("KOESAMA_CHAT_KEY=test を付けてください（本物のキーチェーンに触らないため）"); exit(2) }
    let root = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    let manager = FileManager.default
    try? manager.removeItem(at: root)
    try! manager.createDirectory(at: root.appendingPathComponent("chats"), withIntermediateDirectories: true)
    try! manager.createDirectory(at: root.appendingPathComponent("chat-images"), withIntermediateDirectories: true)
    // 鍵の切り替えで封じ直す、チャット以外の置き場も作業用のフォルダに（本物の置き場に触らない）
    VaultRekey.supportOverride = root
    History.folder = root.appendingPathComponent("history", isDirectory: true)
    AgentModel.recordFolder = root.appendingPathComponent("agent", isDirectory: true)
    var ok = true
    func expect(_ good: Bool, _ label: String) {
        print("\(good ? "OK" : "NG") \(label)")
        ok = ok && good
    }
    // 封じて開く
    let secret = Data("口座番号 1234567 のメモ".utf8)
    let sealed = ChatVault.seal(secret)!
    expect(ChatVault.isSealed(sealed) && sealed.range(of: Data("1234567".utf8)) == nil, "封じたファイルに平文が残らない")
    expect(ChatVault.open(sealed) == secret, "開くと元どおり")
    var broken = sealed
    broken[broken.count - 1] ^= 0xFF
    expect(ChatVault.open(broken) == nil, "1バイトでも書き換えられたら開かない（改ざんを見つける）")
    expect(ChatVault.open(Data("{\"plain\":1}".utf8)) == Data("{\"plain\":1}".utf8), "頭の無いファイルは平文として読む")
    // 2.0.0b5 までの平文の会話と画像を置き、読み込むと封じ直す
    let old = ChatConversation(updated: Date().addingTimeInterval(-86400), messages: [
        ChatMessage(role: "user", text: "引っ越し先の候補は三軒茶屋と下北沢。家賃は12万円まで"),
        ChatMessage(role: "assistant", text: "三軒茶屋と下北沢で、家賃12万円までですね。"),
    ])
    let other = ChatConversation(updated: Date().addingTimeInterval(-7200), messages: [
        ChatMessage(role: "user", text: "カレーのレシピを教えて"), ChatMessage(role: "assistant", text: "玉ねぎを炒めて…"),
    ])
    try! JSONEncoder().encode(old).write(to: root.appendingPathComponent("chats/\(old.id.uuidString).json"))
    try! JSONEncoder().encode(other).write(to: root.appendingPathComponent("chats/\(other.id.uuidString).json"))
    try! Data("PNGDATA-plain".utf8).write(to: root.appendingPathComponent("chat-images/a.png"))
    try! ChatVault.seal(Data("{}".utf8))!.write(to: root.appendingPathComponent("chats/broken.json"))  // 読めない会話の代わり
    var junk = try! Data(contentsOf: root.appendingPathComponent("chats/broken.json"))
    junk[junk.count - 1] ^= 0xFF
    try! junk.write(to: root.appendingPathComponent("chats/broken.json"))
    ChatModel.file = root.appendingPathComponent("chat.json")
    let chat = ChatModel.shared
    expect(chat.conversations.count == 2, "平文の会話を2つ読めた")
    expect(chat.unreadable == 1, "開けない会話は数えて、消さずに残す")
    Thread.sleep(forTimeInterval: 1.0)
    let raw = try! Data(contentsOf: root.appendingPathComponent("chats/\(old.id.uuidString).json"))
    expect(ChatVault.isSealed(raw) && raw.range(of: Data("三軒茶屋".utf8)) == nil, "読み込んだ平文の会話は封じて書き直す")
    let image = try! Data(contentsOf: root.appendingPathComponent("chat-images/a.png"))
    expect(ChatVault.isSealed(image), "平文の画像も封じる")
    expect(ChatVault.openFile(root.appendingPathComponent("chat-images/a.png")) == Data("PNGDATA-plain".utf8), "封じた画像をメモリの中で開ける")
    try? manager.createDirectory(at: ChatVault.tempFolder, withIntermediateDirectories: true)
    ChatVault.clearTemp()
    expect(!manager.fileExists(atPath: ChatVault.tempFolder.path), "古い版の平文の写しの置き場は消える")
    expect(manager.fileExists(atPath: root.appendingPathComponent("chats/broken.json").path), "開けない会話のファイルは残っている")
    // 過去の会話の参照
    let hits = ChatRecall.find(question: "前に話した引っ越しの家賃の上限っていくらだっけ？", in: chat.conversations, excluding: UUID())
    expect(hits.first?.conversation.id == old.id && hits.count == 1, "参照: 引っ越しの会話だけを選ぶ（\(hits.map(\.conversation.title))）")
    expect(hits.first?.excerpt.contains("12万円") ?? false, "参照: 抜粋に家賃が入っている")
    expect(ChatRecall.find(question: "明日の天気は？", in: chat.conversations, excluding: UUID()).isEmpty, "参照: 関係の無い問いでは何も渡さない")
    expect(ChatRecall.find(question: "前回の続きをお願い", in: chat.conversations, excluding: UUID()).first?.conversation.id == other.id, "参照: 「前回」は新しい会話を渡す")
    expect(ChatRecall.find(question: "カレーの作り方", in: chat.conversations, excluding: other.id).isEmpty, "参照: 開いている会話自身は渡さない")
    // 回復キー（2.0.0b7）
    let current = ChatVault.key!
    let code = ChatVault.recoveryCode(for: current)
    expect(code.count == 65 && code.split(separator: "-").count == 11, "回復キー: 5文字ずつ11組（\(code.prefix(11))…）")
    expect(ChatVault.key(fromRecovery: code).map { ChatVault.sameKey($0, current) } ?? false, "回復キー: 読み直すと同じ鍵")
    expect(ChatVault.key(fromRecovery: code.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "0", with: "o")).map { ChatVault.sameKey($0, current) } ?? false,
           "回復キー: 小文字・空白・O と 0 の違いは問わない")
    var typo = Array(code)
    let at = typo.firstIndex { $0 != "-" && $0 != "A" }!
    typo[at] = "A"
    expect(ChatVault.key(fromRecovery: String(typo)) == nil, "回復キー: 1文字の打ち間違いを見つける")
    expect(ChatVault.key(fromRecovery: String(code.dropLast(3))) == nil, "回復キー: 足りないと受け付けない")
    // 書き出しと読み込み（同じ鍵）
    let archive = root.appendingPathComponent("export.koesamachat")
    let exported = try! chat.exportArchive(to: archive)
    let archived = try! Data(contentsOf: archive)
    expect(exported == 2 && archived.prefix(4) == Data("KSX1".utf8) && archived.range(of: Data("三軒茶屋".utf8)) == nil, "書き出し: 2件、ファイルに平文が残らない")
    expect(chat.importArchive(from: archive) == .done(added: 0, updated: 0, same: 2), "読み込み: 同じ会話は重ねない")
    // ほかの Mac の鍵で書き出したファイル（鍵を切り替えて作る）
    let otherKey = SymmetricKey(size: .bits256)
    let foreign = ChatModel.Archive(conversations: [ChatConversation(messages: [ChatMessage(role: "user", text: "前の Mac のメモ: 合言葉は青い傘")])], images: ["b.png": Data("PNG-b".utf8)])
    try! (ChatModel.archiveMagic + ChatVault.seal(try! JSONEncoder().encode(foreign), with: otherKey)!).write(to: root.appendingPathComponent("foreign.koesamachat"))
    expect(chat.importArchive(from: root.appendingPathComponent("foreign.koesamachat")) == .needKey, "読み込み: 別の鍵のファイルは回復キーを聞く")
    expect(chat.importArchive(from: root.appendingPathComponent("foreign.koesamachat"), key: SymmetricKey(size: .bits256)) == .failed("回復キーが合いません。書き出した Mac の回復キーを入れてください"), "読み込み: 違う回復キーは断る")
    let otherCode = ChatVault.recoveryCode(for: otherKey)
    expect(chat.importArchive(from: root.appendingPathComponent("foreign.koesamachat"), key: ChatVault.key(fromRecovery: otherCode)) == .done(added: 1, updated: 0, same: 0), "読み込み: 正しい回復キーで1件足す")
    expect(chat.conversations.count == 3, "読み込み: 一覧に3件")
    let imported = try! Data(contentsOf: root.appendingPathComponent("chat-images/b.png"))
    expect(ChatVault.open(imported) == Data("PNG-b".utf8), "読み込み: 画像はこの Mac の鍵で封じ直す")
    // 回復キーで鍵を切り替える: 今読める会話は封じ直し、前の鍵で読めなかった会話が開く
    try! ChatVault.seal(try! JSONEncoder().encode(ChatConversation(messages: [ChatMessage(role: "user", text: "前の鍵の会話")])), with: otherKey)!
        .write(to: root.appendingPathComponent("chats/old-key.json"))
    // チャット以外の封じたもの（履歴・書き起こし・記録・録音）を今の鍵で置いておく
    let current0 = ChatVault.key!
    for folder in ["history", "transcripts", "agent", "data/audio/2026-12-01"] { try! manager.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true) }
    try! (History.seal(#"{"text":"鍵を替える前の入力","time":"2026-12-01T09:00:00","chars":9,"mode":"polish","raw":""}"#)! + "\n").write(to: History.folder.appendingPathComponent("2026-12.jsonl"), atomically: true, encoding: .utf8)
    _ = Transcript.write(Transcript.Stored(title: "前の鍵の書き起こし", created: Date(), markdown: "# 前の鍵の書き起こし"), to: root.appendingPathComponent("transcripts/a.kst"))
    try! ChatVault.seal(Data("{}".utf8))!.write(to: root.appendingPathComponent("agent/r.json"))
    try! (History.seal(#"{"time":"2026-12-01T09:00:00","text":"録音の記録"}"#)! + "\n").write(to: root.appendingPathComponent("data/sessions.jsonl"), atomically: true, encoding: .utf8)
    try! ChatVault.seal(Data("caff-audio".utf8))!.write(to: root.appendingPathComponent("data/audio/2026-12-01/090000_full.flac.ksv"))
    let opened = chat.adoptKey(otherKey)
    func opensWithNew(_ path: String) -> Bool { (try? Data(contentsOf: root.appendingPathComponent(path))).flatMap { ChatVault.open($0, with: otherKey) } != nil }
    func lineOpensWithNew(_ path: String) -> Bool {
        let line = ((try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? "").split(separator: "\n").first ?? ""
        return Data(base64Encoded: String(line.dropFirst(History.sealedPrefix.count))).flatMap { ChatVault.open($0, with: otherKey) } != nil
    }
    expect(lineOpensWithNew("history/2026-12.jsonl") && History.load().map(\.text) == ["鍵を替える前の入力"], "鍵の切り替え: 履歴も新しい鍵で封じ直す")
    expect(opensWithNew("transcripts/a.kst") && opensWithNew("agent/r.json"), "鍵の切り替え: 書き起こしと記録も新しい鍵で")
    expect(lineOpensWithNew("data/sessions.jsonl") && opensWithNew("data/audio/2026-12-01/090000_full.flac.ksv"), "鍵の切り替え: 録音の記録と音声も新しい鍵で")
    expect(ChatVault.open(try! Data(contentsOf: root.appendingPathComponent("transcripts/a.kst")), with: current0) == nil, "鍵の切り替え: 前の鍵では開かない（封じ直してある）")
    expect(opened == 1 && chat.conversations.count == 4, "鍵の切り替え: 前の鍵の会話が開いた（\(opened ?? -1)件、一覧 \(chat.conversations.count)件）")
    expect(ChatVault.open(try! Data(contentsOf: root.appendingPathComponent("chats/\(old.id.uuidString).json")), with: otherKey) != nil, "鍵の切り替え: 前から読めた会話も新しい鍵で開く")
    expect(ChatVault.open(try! Data(contentsOf: root.appendingPathComponent("chat-images/a.png")), with: otherKey) == Data("PNGDATA-plain".utf8), "鍵の切り替え: 画像も新しい鍵で開く")
    _ = ChatVault.replaceKey(current)
    // Markdown（2.0.0b6、利用者のスクリーンショットで崩れていた形）
    let blocks = ChatMarkdown.blocks("### 見出し\n*   **「強調」の意味：**\n    続きの行\n1. 一つ目\n| a | b |\n|---|---|\n| 1 | 2 |\n```\ncode\n```")
    expect(blocks.count == 5, "Markdown: 見出し・箇条書き・番号・表・コードの5つに分ける（\(blocks.count)）")
    if case .bullet(_, let text)? = blocks.dropFirst().first { expect(text.contains("続きの行"), "Markdown: 字下げした次の行は箇条書きの続き") }
    if case .table(let rows)? = blocks.dropFirst(3).first { expect(rows == [["a", "b"], ["1", "2"]], "Markdown: 表の区切りの行は飛ばす") }
    let bold = ChatMarkdown.inline("これは**「どん底の曲」**です")
    let strong = bold.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }.map { String(bold[$0.range].characters) }
    expect(strong == ["「どん底の曲」"], "Markdown: かっこの前後の ** も太字（\(strong)）")
    expect(String(ChatMarkdown.inline("2 * 3 * 4").characters) == "2 * 3 * 4", "Markdown: 空白で囲まれた * は斜体にしない")
    expect(ChatMarkdown.blocks("```\n作りかけ").first == .code("作りかけ"), "Markdown: 閉じていないコード（流れてくる途中）も出す")
    expect(ChatMarkdown.blocks("*   [ ] **家賃**").first == .bullet(0, "☐ **家賃**"), "Markdown: チェックリストは ☐")
    exit(ok ? 0 : 1)
}
if let index = arguments.firstIndex(of: "--agenttaskcheck"), index + 1 < arguments.count {
    // --agenttaskcheck 作業用のフォルダ: 重複・名前・表・まとめを、本物のファイルで実行して元に戻す（2.0.0b5）。AI は使わず、答えは手で与える
    let root = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    AgentModel.recordFolder = root.appendingPathComponent(".records", isDirectory: true)
    let manager = FileManager.default
    var ok = true
    func expect(_ good: Bool, _ label: String) {
        print("\(good ? "OK" : "NG") \(label)")
        ok = ok && good
    }
    func listing() -> [String] {
        var all: [String] = []
        let walker = manager.enumerator(atPath: root.path)!
        while let p = walker.nextObject() as? String { if !p.hasPrefix(".records") { all.append(p + ":" + ((try? String(contentsOfFile: root.appendingPathComponent(p).path, encoding: .utf8)) ?? "dir")) } }
        return all.sorted()
    }
    try? manager.removeItem(at: root)
    try! manager.createDirectory(at: root.appendingPathComponent("古い/写真"), withIntermediateDirectories: true)
    let files = ["a.txt": "同じ中身", "a のコピー.txt": "同じ中身", "古い/写真/a.txt": "同じ中身", "b.txt": "別の中身", "c.txt": "長さ同じx",
                 "d.txt": "長さ同じy", "IMG_0001.png": "画像1", "IMG_0002.png": "画像2", "メモ.txt": "会議は24日"]
    for (name, body) in files { try! Data(body.utf8).write(to: root.appendingPathComponent(name)) }
    let agent = AgentModel.shared
    // 重複
    let before = listing()
    let found = AgentModel.duplicates(in: root)
    expect(found.moves.count == 2 && Set(found.moves.compactMap(\.keep)) == ["a.txt"], "重複: a.txt を残し、ほか2件を移す案（\(found.moves.map(\.name))）")
    expect(found.scanned == files.count, "重複: 中のフォルダも含めて\(found.scanned)件を比べた")
    agent.preview(folder: root, summary: "", moves: found.moves, stage: .review, task: .duplicates)
    agent.run()
    let dupFolder = (try? manager.contentsOfDirectory(atPath: root.appendingPathComponent("重複").path).sorted()) ?? []
    expect(dupFolder == ["a のコピー.txt", "a.txt"], "重複: 「重複」フォルダに移った: \(dupFolder)")
    expect(AgentModel.duplicates(in: root).moves.isEmpty, "重複: 移した後にもう一度探しても、重複フォルダの中は数えない")
    agent.undo()
    expect(listing() == before, "重複: 元に戻すと最初と同じ")
    // 名前
    let renames = [AgentItem(name: "IMG_0001.png", text: "2026-12-19 パン屋のレシート"), AgentItem(name: "IMG_0002.png", text: "「エラー画面/保存.png」"),
                   AgentItem(name: "メモ.txt", text: "会議のメモ", include: false)]
    agent.preview(folder: root, summary: "", moves: [], stage: .review, task: .rename, items: renames)
    agent.run()
    let names = Set(try! manager.contentsOfDirectory(atPath: root.path))
    expect(names.contains("2026-12-19 パン屋のレシート.png") && names.contains("エラー画面・保存.png") && names.contains("メモ.txt"),
           "名前: 変えた（/ は・に、拡張子と引用符は外す）。外したものはそのまま")
    agent.undo()
    expect(listing() == before, "名前: 元に戻すと最初と同じ")
    // 表
    var row = AgentItem(name: "IMG_0001.png")
    row.kind = "レシート"; row.date = "2026-12-19"; row.party = "パン屋, 駅前店"; row.total = AgentModel.cleanAmount("2,010円"); row.currency = "JPY"
    agent.preview(folder: root, summary: "", moves: [], stage: .review, task: .extract, items: [row])
    agent.run()
    let csv = agent.last?.createdFiles?.first ?? ""
    let csvText = (try? String(contentsOfFile: csv, encoding: .utf8)) ?? ""
    expect(csvText.contains("IMG_0001.png,レシート,2026-12-19,\"パン屋, 駅前店\",2010,JPY,"), "表: CSV を作った（\(URL(fileURLWithPath: csv).lastPathComponent)）")
    agent.undo()
    expect(listing() == before && !manager.fileExists(atPath: csv), "表: 元に戻すと CSV はゴミ箱へ、ほかは最初と同じ")
    // まとめ
    agent.preview(folder: root, summary: "", moves: [], stage: .review, task: .summary, items: [AgentItem(name: "メモ.txt", text: "- 会議は24日")])
    agent.run()
    let md = agent.last?.createdFiles?.first ?? ""
    expect(((try? String(contentsOfFile: md, encoding: .utf8)) ?? "").contains("## メモ.txt\n\n- 会議は24日"), "まとめ: メモを作った")
    agent.undo()
    expect(listing() == before, "まとめ: 元に戻すと最初と同じ")
    // 実行の前に消えたファイル: 数えて知らせ、ほかは進める（2.0.0b6）
    agent.preview(folder: root, summary: "", moves: [], stage: .review, task: .rename,
                  items: [AgentItem(name: "もう無い.png", text: "新しい名前"), AgentItem(name: "IMG_0002.png", text: "残っている方")])
    agent.run()
    expect(agent.last?.moved.count == 1 && (agent.error ?? "").contains("1件"), "名前: 消えたファイルは1件として知らせ、残りは変える（\(agent.error ?? "")）")
    agent.undo()
    expect(listing() == before, "名前: 元に戻すと最初と同じ")
    // 同じ名前の案が2つ: 2つ目は「名前 2」
    agent.preview(folder: root, summary: "", moves: [], stage: .review, task: .rename,
                  items: [AgentItem(name: "IMG_0001.png", text: "レシート"), AgentItem(name: "IMG_0002.png", text: "レシート")])
    agent.run()
    let both = Set(try! manager.contentsOfDirectory(atPath: root.path))
    expect(both.contains("レシート.png") && both.contains("レシート 2.png"), "名前: 同じ案は「レシート 2.png」にずらす（上書きしない）")
    agent.undo()
    expect(listing() == before, "名前: 元に戻すと最初と同じ")
    // 黒塗りの「残して」
    expect(AgentRedact.keptKinds("電話番号は残して") == ["電話"], "黒塗り: 「電話番号は残して」は電話だけ（番号は塗る）")
    expect(AgentRedact.keptKinds("メールと住所以外を隠して") == ["メール", "住所"], "黒塗り: 「メールと住所以外」")
    expect(AgentRedact.keptKinds("会社名も隠して").isEmpty, "黒塗り: 「隠して」だけなら残すものは無し")
    expect(AgentRedact.narrow("０９０－１２３４－５６７８") == "090-1234-5678", "黒塗り: 全角の数字と記号を半角に（字数はそのまま）")
    // 崩れた計画（最後の } が無い）
    let broken = #"{"summary": "種類ごと", "moves": [{"n": 1, "to": "画像"}, {"n": 2, "to": "請求書"}]"#
    expect(AgentModel.parse(broken, files: ["a.png", "b.pdf"])?.moves.map(\.folder) == ["画像", "請求書"], "整理: 最後の } が抜けた計画も読む")
    let worse = #"説明: {"n": 2, "to": "請求書"} と {"n":"1","to":"画像"}"#
    expect(AgentModel.parse(worse, files: ["a.png", "b.pdf"])?.moves.count == 2, "整理: JSON でなくても移し先を1件ずつ拾う")
    // 名前の掃除と読み取り
    expect(AgentModel.cleanName("名前: 請求書.pdf\n説明", ext: "pdf") == "請求書", "名前の掃除: 「名前:」・拡張子・2行目を外す")
    expect(AgentModel.content(of: root.appendingPathComponent("メモ.txt"))?.text == "会議は24日", "中身: 文書は文として渡す")
    expect(AgentModel.content(of: root.appendingPathComponent("IMG_0001.png"))?.image != nil, "中身: 画像はそのまま渡す")
    exit(ok ? 0 : 1)
}
if let index = arguments.firstIndex(of: "--chatpastecheck"), index + 1 < arguments.count {
    // --chatpastecheck 画像.png: チャットの ⌘V の受け方を、自分専用のクリップボードで確かめる（2.0.0b2）
    ChatModel.file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("koesama-paste-check/chat.json")
    let chat = ChatModel.shared
    let url = URL(fileURLWithPath: arguments[index + 1])
    let board = NSPasteboard(name: NSPasteboard.Name("koesama-paste-check"))
    var ok = true
    func check(_ label: String, _ expected: Bool, _ fill: () -> Void) {
        board.clearContents()
        fill()
        chat.attachments = []
        let got = chat.attachFromPasteboard(board)
        print("\(got == expected ? "OK" : "NG") \(label): 画像として付けた=\(got)（\(chat.attachments.count)枚）")
        ok = ok && got == expected
    }
    let png = try! Data(contentsOf: url)
    check("スクリーンショット（PNG のデータ）", true) { board.setData(png, forType: .png) }
    check("ブラウザの「画像をコピー」（TIFF）", true) { board.setData(NSImage(data: png)!.tiffRepresentation, forType: .tiff) }
    check("Finder で画像ファイルをコピー（ファイル名の文字も付く）", true) { board.writeObjects([url as NSURL]); board.setString(url.lastPathComponent, forType: .string) }
    check("文字だけ", false) { board.setString("こんにちは", forType: .string) }
    check("文字と画像が両方（Word などの書式付き）", false) { board.setData(png, forType: .png); board.setString("表の文字", forType: .string) }
    board.releaseGlobally()
    exit(ok ? 0 : 1)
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
        case .ready(let words, let commands, _):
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
        case .heard, .repolished, .instructed, .chatDelta, .chatDone, .chatError, .chatCompacting, .chatCompacted, .chatReading, .agentProgress, .agentPlan, .agentError:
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
