import AVFoundation
import AppKit
import Combine

/// メニューバー常駐の本体。
///
/// 操作:
/// - 音声入力のキー（既定: 右Option）を押しながら話す: 話した言葉を入力欄に入れる
/// - その最中に数字キー（1〜9）を押す: commands.txt の N 番目の指示（英語にして 等）を、話した文章に実行する。
///   何も話さずに数字だけ押したときは、選択中の文章（なければ直前に入力した文章）に実行する。0 で取り消し
/// - 指示のキー（既定は「使わない」）: 話した言葉を自由な指示として、選択中か直前の文章を書き換える
///
/// Command キーは使わない（2026-11-26: 同時押しで録音が止まらなくなる不具合を出し、利用者の入力切り替えともぶつかるため廃止）
///
/// 差し込み方は「ポップアップのみ」: 途中経過はポップアップに出し、録音を終えた時点で入力欄へ入れる。
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Purpose { case dictate, command }

    /// 止めた録音1回分。結果（stopped）が届いたときに何をするかを覚えておく。
    private struct Job {
        var purpose: Purpose
        var replaceCount = 0  // 対象が直前に入力した文章のとき: 結果を入れる前に消す文字数
        var preset = false  // 数字キーで指示を選んだ録音か
        // 履歴（0.9.0）に残すこと
        var seconds: Double?
        var instruction: String?
        var language = "ja"
        // 直前の文の操作（0.10.0）に使うこと
        var original: String?  // 指示で書き換えた時の、書き換える前の文章
        var raw = ""
        var mode = "polish"
        // 録音を始めた時の前面のアプリ（0.15.3）。入れる時に前面が変わっていたら、入れずに札へ預ける
        var app: NSRunningApplication?
    }

    /// 直前に入力した文章。指示のキーで、選択がないときの対象になる。
    private struct LastInsert {
        var text: String
        var pid: pid_t
        var date: Date
        // 直前の文の操作（0.10.0）
        var raw = ""  // 整える前（自由な指示なら、話した指示）
        var mode = "polish"
        var original: String?  // 指示で書き換えた時の、書き換える前の文章
        var app = ""
    }

    private let engine = EngineProcess()
    private let recorder = Recorder()
    private let popup = Popup()
    private let dictateKey = Hotkey(key: AppDelegate.loadKey("dictateKey", fallback: .rightOption))
    private let commandKey = Hotkey(key: AppDelegate.loadKey("commandKey", fallback: nil))  // 既定は「使わない」
    private var statusItem: NSStatusItem!
    /// ファイルの文字起こしの進み具合（動いている間だけメニューに出す。0.12.1）
    private let fileItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var fileWatch: AnyCancellable?
    private var statusIcon: StatusIcon!
    private var stateItem: NSMenuItem!

    private var engineReady = false
    private var recording: Purpose?
    private var jobs: [Job] = []  // 止めたが、まだ結果が届いていない録音（古い順）
    private let keyTap = KeyTap()
    private var commands: [EngineProcess.Command] = []
    private var settings: SettingsWindow?
    private var mainWindow: MainWindow?
    private var onboarding: OnboardingWindow?
    private var llmTier = UserDefaults.standard.string(forKey: "llmTier") ?? "auto"
    private var files: ConfigFiles?
    private var places: Places?
    private var preset: EngineProcess.Command?  // この録音で数字キーにより選ばれた指示
    private var popupText = ""
    private var trial: ((String, String) -> Void)?  // 試し聞きの最中: 結果を渡す先
    private var spotted: (command: String, body: String)?  // いまの文章の終わりに聞き取れた合言葉
    private var watchdog: Timer?
    private let bubble = ThinkingBubble()
    private let commandList = CommandList()
    /// 外部の LLM の名前と、途中の答えをポップアップに出しているか（0.8.5）
    private var thinkingModel = ""
    private var showingProgress = false
    private var commandsMenu = NSMenu()
    private var commandTarget = ""
    private var commandReplaceCount = 0
    private var lastInsert: LastInsert?
    private let keepCard = KeepCard()
    private let afterMark = AfterMark()
    private var repolishing = false
    private let lastMenu = NSMenu()

    private var holdMode: Bool {
        get { UserDefaults.standard.object(forKey: "holdMode") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "holdMode") }
    }

    private static func loadKey(_ name: String, fallback: HotkeyKey?) -> HotkeyKey? {
        guard let raw = UserDefaults.standard.string(forKey: name) else { return fallback }
        return HotkeyKey(rawValue: raw)  // "none" など該当なしは「使わない」
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppAppearance.apply()
        setUpMenu()
        SettingsModel.enableLaunchAtLoginByDefault()
        guard let places = Places.find() else {
            fail("認識エンジンが見つかりません（開発の形では HAAS2ME_ROOT を設定するか、haas2me のフォルダ内から起動）")
            return
        }
        self.places = places
        let files = ConfigFiles(root: places.home)
        files.installTemplates()
        self.files = files
        settings = SettingsWindow(
            files: files, onSave: { [weak self] in self?.applySettings() },
            onPreview: { [weak self] style in self?.previewDismiss(style) })
        let library = ModelLibrary(places: places)
        library.onChange = { [weak self] in
            guard let self else { return }
            if !self.engineStarted {
                // 日本語の音声認識モデルの取得が終わった: ここで初めてエンジンを起動する
                if library.hasJapanese { self.startEngine() }
                return
            }
            // 案内の「話してみる」の段では、整えのモデルを読み終えるまで待ちの札を出す（エンジンは読み終えると ready を返す）
            if self.onboarding?.isVisible == true { self.onboarding?.model.engineReady = false }
            self.engine.sendLLM(tier: self.llmTier)  // 取得・削除したモデルを読み直す（無ければ整えずに動く）
        }
        library.onUninstall = { [weak self] in
            self?.engine.quit()
            Uninstaller.run(places: places)
        }
        settings?.model.library = library
        if let settingsModel = settings?.model {
            let main = MainWindow(settings: settingsModel)
            main.model.onOpenSettings = { [weak self] category in self?.settings?.show(category: category) }
            main.model.onOpenGuide = { [weak self] in self?.onboarding?.show() }
            settingsModel.onOpenMain = { [weak self] page in
                if page == .vocab, settingsModel.query.contains("覚え") { self?.mainWindow?.model.vocabTab = 1 }
                self?.mainWindow?.show(page: page)
            }
            mainWindow = main
        }
        // ファイルの文字起こし（0.12.0）: エンジンの置き場と、整えの段（設定の値）を渡す
        FileTranscriber.shared.places = places
        FileTranscriber.shared.tier = { [weak self] in self?.llmTier ?? "auto" }
        FileTranscriber.shared.log = { line in log(line) }
        // メインの窓・設定の窓・初めての案内が開いている間だけ、Dock にアイコンを出す（0.9.0、案内は 0.17.1）
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.async { self?.updateDock() }
        }
        History.sealOldLines()  // 2.0.0b9 までの平文の行を封じる
        // 会議の録音（2.0.0b11）
        let meeting = MeetingRecorder.shared
        meeting.places = places
        meeting.tier = { [weak self] in self?.llmTier ?? "auto" }
        meeting.log = { line in log(line) }
        MeetingStore.prune()
        meetingWatch = meeting.$phase.receive(on: DispatchQueue.main).sink { [weak self] phase in
            guard let self else { return }
            self.updateMeetingMenu(phase)
            DispatchQueue.main.async { self.setIcon() }
        }
        // 回復キーで鍵を替えたら、エンジンにも新しい鍵を渡す（録音の保存を新しい鍵で封じるため）
        NotificationCenter.default.addObserver(forName: VaultRekey.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.engineReady else { return }
            self.engine.sendSaving(on: Recordings.enabled, days: Recordings.days)
        }
        History.prune()
        if let settingsModel = settings?.model {
            onboarding = OnboardingWindow(settings: settingsModel)
            onboarding?.onShow = { [weak self] in self?.updateDock() }
            onboarding?.model.onFinished = { [weak self] in
                DispatchQueue.main.async { self?.mainWindow?.show(page: .dashboard) }
            }
        }
        settings?.model.onDeleteRecordings = { [weak self] in
            self?.engine.sendDeleteRecordings()
            LogFile.clear()  // ログにも、保存オンの間の認識結果が書かれている
        }
        settings?.model.onForgetScreenWords = { [weak self] in self?.engine.sendForgetScreenWords() }
        settings?.model.onHear = { [weak self] seconds, done in self?.hearOnce(seconds: seconds, done: done) ?? false }
        SettingsWindow.installMainMenu()
        engine.onMessage = { [weak self] message in self?.handle(message) }
        // チャット（2.0）: 画面からの送信をエンジンへ
        ChatModel.shared.sendToEngine = { [weak self] id, messages in
            self?.engine.sendChat(id: id, messages: messages, contextTokens: ChatModel.contextTokens)
        }
        ChatModel.shared.cancelInEngine = { [weak self] id in self?.engine.sendChatCancel(id: id) }
        // エージェント（2.0）: 計画づくりは、チャットと同じエンジンの仕事の枠を使う
        AgentModel.shared.sendToEngine = { [weak self] id, instruction, files, folders in
            self?.engine.sendAgentPlan(id: id, instruction: instruction, files: files, folders: folders)
        }
        AgentModel.shared.askEngine = { [weak self] id, task, name, instruction, text, image in
            self?.engine.sendAgentAsk(id: id, task: task, name: name, instruction: instruction, text: text, image: image)
        }
        AgentModel.shared.cancelInEngine = { [weak self] id in self?.engine.sendChatCancel(id: id) }
        engine.onExit = { [weak self] status in
            ChatModel.shared.engineRestarted()
            AgentModel.shared.engineRestarted()
            self?.engineReady = false
            self?.onboarding?.model.engineReady = false
            self?.setState("認識エンジンが終了しました（\(status)）")
        }
        if library.hasJapanese {
            startEngine()
        } else {
            // 日本語の音声認識モデルがまだ無い（初めての起動）: 取得が終わってから起動する
            setState("日本語の音声認識モデルを取得してください（「KoeSama を開く…」の「音声とモデル」）")
            log("日本語の音声認識モデルがまだありません。取得の後でエンジンを起動します")
        }
        recorder.onAudio = { [weak self] data in
            guard let self else { return }
            self.engine.sendAudio(data)
            if !self.firstAudioLogged {
                self.firstAudioLogged = true
                log("キーを押してから最初の音声が届くまで: \(Int(Date().timeIntervalSince(self.pressedAt) * 1000))ms")
            }
        }
        dictateKey.onPress = { [weak self] in self?.pressed(.dictate) }
        dictateKey.onRelease = { [weak self] in self?.released(.dictate) }
        commandKey.onPress = { [weak self] in self?.pressed(.command) }
        commandKey.onRelease = { [weak self] in self?.released(.command) }
        dictateKey.start()
        commandKey.start()
        keyTap.onDigit = { [weak self] digit in self?.digitPressed(digit) }
        keyTap.onZeroUp = { [weak self] in self?.commandList.hide() }
        keyTap.onLanguage = { [weak self] in
            guard let self, self.recording == .dictate else { return }
            self.switchLanguage(.dictate)
        }
        keyTap.onEscape = { [weak self] in self?.cancelRecording(reason: "Esc が押された") }
        // 許可が無いうちにキーの横取りを始めようとすると、Mac が確認の窓を出す。許可があるときだけ始める
        // （許可した後は起動し直すので、そのときに始まる）
        if Inserter.isTrusted(prompt: false) { keyTap.start() }
        // ホットキーを押している間に他のキーが押されたら、ショートカット（⌘C など）として使われたとみなして録音を取り消す
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !Inserter.isOwn(event), self.holdMode, self.recording != nil else { return }
            if self.keyTap.switchable, Int64(event.keyCode) == KeyTap.languageKey { return }  // E は言語の切り替え
            if self.keyTap.armed, [29, 18, 19, 20, 21, 23, 22, 26, 28, 25].contains(event.keyCode) { return }  // 数字は指示の選択
            if self.dictateKey.down || self.commandKey.down { self.cancelRecording(reason: "他のキーが押された") }
        }
        // Electron 製のアプリ（VS Code、Slack など）は、頼まれるまで文字カーソルの位置を外に出さない。
        // 前面に来たアプリに「出してほしい」と伝えておく（Electron 以外のアプリは無視する）
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Self.askForAccessibilityTree(pid: app.processIdentifier)
        }
        if let front = NSWorkspace.shared.frontmostApplication {
            Self.askForAccessibilityTree(pid: front.processIdentifier)
        }

        // 起動時には Mac の確認の窓を出さない（窓がいくつも重なるので）。足りなければ、設定の「アクセス許可」1つで案内する
        let trusted = Inserter.isTrusted(prompt: false)
        log("アクセシビリティの許可: \(trusted ? "あり" : "なし")")
        log("マイクの許可: \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)（0=未決定 1=制限 2=拒否 3=許可）")
        log("キー: 音声入力=\(dictateKey.key?.title ?? "なし") 指示=\(commandKey.key?.title ?? "なし")")
        if !trusted {
            setState("アクセシビリティの許可が必要です（設定…の「一般」から）")
        }
        let microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        if microphone != .authorized { setState("マイクの許可が必要です（設定…の「一般」から）") }
        if !OnboardingModel.isDone && !OnboardingModel.started && trusted && microphone == .authorized && library.hasJapanese && library.hasAnyLLM {
            // 案内を作る前から使っている人（許可もモデルもそろっている）には、自動では出さない（メニューから開ける）。
            // 案内の途中（許可を与えて起動し直した時）は除く。2.0.0b9 まで、モデルを残して設定だけ消すと、許可の後に案内が消えていた
            OnboardingModel.isDone = true
        }
        // KoeSama から引き継いだ後の1回だけ: 前のアプリを片づけるかを聞く（0.16.0）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Migration.offerCleanup() }
        if !OnboardingModel.isDone {
            // 初めての起動（または案内の途中）: 案内の窓を出す。アクセシビリティを許可して起動し直した時は、続きから出る
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.onboarding?.show() }
        } else if !library.hasJapanese {
            // 案内を閉じた後でも、日本語の音声認識モデルが無ければ音声入力ができない: 取得の画面を開く
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.mainWindow?.show(page: .voice) }
        } else if !trusted || microphone != .authorized {
            // 許可が足りない: 設定の「アクセス許可」を開いて案内する
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.settings?.show(category: .general) }
        } else if !library.hasAnyLLM,
            !UserDefaults.standard.bool(forKey: ModelLibrary.guideKey)
        {
            // 整えのモデルが無ければ、この Mac に合うものを勧める
            library.showGuide = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.mainWindow?.show(page: .voice) }
        }
    }

    private var engineStarted = false

    /// 認識エンジンを起動する（日本語の音声認識モデルがそろってから。1回だけ）
    private func startEngine() {
        guard !engineStarted, let places else { return }
        engineStarted = true
        setState("モデルを読み込み中…")
        do {
            try engine.start(places: places, extraArguments: ["--tier", llmTier])
        } catch {
            fail("認識エンジンを起動できません: \(error.localizedDescription)")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        recorder.stop()
        engine.quit()
    }

    private static func askForAccessibilityTree(pid: pid_t) {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.15)
        AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    private var meetingWatch: AnyCancellable?
    /// メニューから会議・面談を録音する（2.0.0b12）
    private let meetingItem = NSMenuItem(title: "会議・面談を録音…", action: nil, keyEquivalent: "")
    private let meetingStopItem = NSMenuItem(title: "録音を止める", action: nil, keyEquivalent: "")

    private func updateMeetingMenu(_ phase: MeetingRecorder.Phase) {
        switch phase {
        case .idle: meetingItem.title = "会議・面談を録音…"
        case .recording, .paused: meetingItem.title = "録音中 — 小窓を出す"
        case .finishing: meetingItem.title = "録音の文字起こしを仕上げています…"
        }
        meetingItem.isEnabled = phase != .finishing
        meetingStopItem.isHidden = !(phase == .recording || phase == .paused)
    }

    @objc private func meetingMenu() {
        let meeting = MeetingRecorder.shared
        guard meeting.phase == .idle else { MeetingPanel.shared.show(); return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "録音することについて、相手の同意を取りましたか？"
        alert.informativeText = "会議や面談を録音する時は、始める前に相手に伝えて、同意を取ってください。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "題名（空なら日時）"
        alert.accessoryView = field
        alert.addButton(withTitle: "録音を始める")
        alert.addButton(withTitle: "やめる")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let title = field.stringValue
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            meeting.start(title: title)
            if meeting.busy { MeetingPanel.shared.show() } else if !meeting.message.isEmpty { self.fail(meeting.message) }
        }
    }

    @objc private func stopMeeting() { MeetingRecorder.shared.stop() }

    // MARK: メニュー

    private func setUpMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusIcon = StatusIcon(button: statusItem.button)
        statusIcon.level = { [weak self] in CGFloat(self?.recorder.level ?? 0) }
        popup.level = { [weak self] in CGFloat(self?.recorder.level ?? 0) }
        let menu = NSMenu()
        stateItem = NSMenuItem(title: "モデルを読み込み中…", action: nil, keyEquivalent: "")
        menu.addItem(stateItem)
        fileItem.action = #selector(openTranscribe)
        fileItem.target = self
        fileItem.isHidden = true
        menu.addItem(fileItem)
        meetingItem.action = #selector(meetingMenu)
        meetingItem.target = self
        menu.addItem(meetingItem)
        meetingStopItem.action = #selector(stopMeeting)
        meetingStopItem.target = self
        meetingStopItem.isHidden = true
        menu.addItem(meetingStopItem)
        menu.addItem(.separator())
        let main = NSMenuItem(title: "\(AppInfo.name) を開く…", action: #selector(openMain), keyEquivalent: "")
        main.target = self
        menu.addItem(main)
        let open = NSMenuItem(title: "設定…", action: #selector(openSettings), keyEquivalent: ",")
        open.target = self
        menu.addItem(open)
        let guide = NSMenuItem(title: "はじめての案内…", action: #selector(openOnboarding), keyEquivalent: "")
        guide.target = self
        menu.addItem(guide)
        menu.addItem(.separator())
        let commandsRoot = NSMenuItem(title: "話しながら押す数字キー", action: nil, keyEquivalent: "")
        commandsRoot.submenu = commandsMenu
        menu.addItem(commandsRoot)
        let lastRoot = NSMenuItem(title: "直前の文", action: nil, keyEquivalent: "")
        lastMenu.delegate = self
        lastRoot.submenu = lastMenu
        menu.addItem(lastRoot)
        menu.addItem(.separator())
        let reload = NSMenuItem(title: "設定ファイルを読み直す", action: #selector(reloadVocabulary), keyEquivalent: "")
        reload.target = self
        menu.addItem(reload)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: AppInfo.title, action: nil, keyEquivalent: ""))  // 名前と版（押せない行）
        if AccessState.canRelaunch {  // アプリを作り直した後など、起動し直したいとき
            let relaunch = NSMenuItem(title: "再起動", action: #selector(relaunchApp), keyEquivalent: "r")
            relaunch.target = self
            menu.addItem(relaunch)
        }
        menu.addItem(NSMenuItem(title: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
        watchFileJob()
    }

    @objc private func openSettings() { settings?.show() }
    @objc private func openMain() { mainWindow?.show() }

    @objc private func openTranscribe() { mainWindow?.show(page: .transcribe) }

    /// ファイルの文字起こしの間、メニューバーのアイコンの横に割合を、メニューに段と割合を出す
    private func watchFileJob() {
        fileWatch = FileTranscriber.shared.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.showFileProgress() }
        }
    }

    private func showFileProgress() {
        let job = FileTranscriber.shared
        guard let button = statusItem?.button else { return }
        if job.busy {
            let percent = job.phase == .running && job.stage != "load" ? Int(Double(job.done) / Double(max(job.total, 1)) * 100) : 0
            fileItem.title = "ファイルの文字起こし: \(job.stageTitle)" + (percent > 0 ? "（\(percent)%）" : "") + "…"
            fileItem.isHidden = false
            button.attributedTitle = NSAttributedString(string: percent > 0 ? " \(percent)%" : " …", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            ])
            button.imagePosition = .imageLeading
        } else {
            fileItem.isHidden = true
            button.attributedTitle = NSAttributedString(string: "")
            button.imagePosition = .imageOnly
        }
    }

    private func updateDock() {
        // メインの窓・設定の窓・初めての案内のどれかが開いている間は、Dock にアイコン（案内は 0.17.1 から）
        let open = (mainWindow?.isVisible ?? false) || (settings?.isVisible ?? false) || (onboarding?.isVisible ?? false)
        NSApp.setActivationPolicy(open ? .regular : .accessory)
    }

    /// 履歴に残す、整えのモデルの名前
    private var historyLLM: String? {
        if llmTier == "none" { return nil }
        if llmTier.hasPrefix("remote:") { return String(llmTier.dropFirst("remote:".count)) }
        let id = llmTier == "auto" ? SettingsModel.autoTier : llmTier
        return SettingsModel.tiers.first { $0.id == id }?.name
    }
    @objc private func openOnboarding() { onboarding?.show() }

    @objc private func relaunchApp() {
        log("メニューから再起動")
        AccessState.relaunchApp()
    }

    /// 設定画面で保存された内容を反映する: キーを入れ替え、エンジンに設定ファイルを読み直させる。
    private func applySettings() {
        dictateKey.key = Self.loadKey("dictateKey", fallback: .rightOption)
        commandKey.key = Self.loadKey("commandKey", fallback: nil)
        if recording == nil { language = Language.main }
        log("設定を反映: 音声入力=\(dictateKey.key?.title ?? "なし") 指示=\(commandKey.key?.title ?? "なし")")
        let tier = UserDefaults.standard.string(forKey: "llmTier") ?? "auto"
        if tier != llmTier {
            llmTier = tier
            log("整え用LLMを入れ替え: \(tier)")
            engine.sendLLM(tier: tier)  // 読み込みに数秒かかる。終わると ready が返る
        }
        engine.sendSaving(on: Recordings.enabled, days: Recordings.days)
        engine.sendReload()
    }

    /// 設定画面の「試す」: 選んだ閉じ方をその場で見せる。
    private func previewDismiss(_ style: Popup.DismissStyle) {
        guard recording == nil else { return }
        popup.show("こんなふうに閉じます")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            if self?.recording == nil { self?.popup.dismiss(style) }
        }
    }

    /// 2桁の番号の1桁目を押した時刻（0.8.8）。この間に次の数字が来たら、2桁の番号として読む
    private var pendingTens: (digit: Int, at: Date)?
    /// 1桁目の後、2桁目を待つ秒数
    private static let tensWindow: TimeInterval = 0.8

    /// 録音中に数字キーが押された: N 番目の指示を選ぶ。0 は取り消し（押している間は一覧）。
    /// 10個目からは2桁で選ぶ（1 → 2 と続けて押すと12番）。1桁目を押した時点で1桁の番号を選んでおき、
    /// 0.8秒以内に2桁目が来たら選び直す。そのため1桁の指示も待たずに決まる
    private func digitPressed(_ digit: Int) {
        guard recording != nil else { return }
        let now = Date()
        if let tens = pendingTens, now.timeIntervalSince(tens.at) < Self.tensWindow {
            pendingTens = nil
            let number = tens.digit * 10 + digit
            if number <= commands.count {
                select(number, key: "\(tens.digit)→\(digit)")
                return
            }
        }
        pendingTens = nil
        if digit == 0 {
            select(0, key: "0")
            // 0 を押している間だけ、画面の中央に指示の一覧を出す（0.8.7）
            showCommandList()
            return
        }
        select(digit, key: "\(digit)")
        if digit * 10 <= commands.count { pendingTens = (digit, now) }
    }

    /// number 番目の指示を選ぶ（0 か、指示の数より大きければ取り消し）
    private func select(_ number: Int, key: String) {
        if number == 0 || number > commands.count {
            preset = nil
        } else {
            preset = commands[number - 1]
            // 何も話さずに使う場合に備えて、書き換える対象（選択中か直前の文章）もここで決めておく
            // 編集モードでは、録音を始めた時に決めてある
            if recording == .dictate, !resolveCommandTarget() {
                commandTarget = ""
                commandReplaceCount = 0
            }
        }
        log("数字キー \(key): \(preset?.title ?? "指示なし")")
        showPopup()
        if commandList.isVisible { showCommandList() }  // 一覧が出ている間に押した数字は、一覧の印も動かす
    }

    private func showCommandList() {
        let selected = preset.flatMap { chosen in commands.firstIndex { $0.trigger == chosen.trigger } }.map { $0 + 1 }
        commandList.show(commands.map { CommandList.Item(title: $0.trigger, model: $0.model) }, selected: selected)
    }

    /// 話している文章を出す。指示が決まっていれば（数字キー、または合言葉が通じた）、本文の下に指示の札を出す。
    /// 合言葉は本文から外す。dust は、通じた瞬間に合言葉の文字が塵になって消える演出。
    private func showPopup(dust: (full: String, word: String)? = nil) {
        guard let purpose = recording else { return }
        popup.context = context(purpose)
        if purpose == .dictate, popupText.isEmpty, preset == nil, spotted == nil {
            // 話し始める前: 文字の代わりに、聞いている言語と、声に合わせて動く波形を出す
            popup.showListening(tag: language.title)
            return
        }
        var text = popupText.isEmpty ? placeholder(purpose) : (purpose == .command ? "✦ " + popupText : popupText)
        var badge: String?
        if let preset {
            badge = preset.title
        } else if purpose == .dictate, let spotted {
            text = spotted.body
            badge = spotted.command
        }
        popup.show(text, badge: badge, dust: dust)
    }

    /// 待ちの見積もりがこの秒数以上なら「処理中」の演出を出す。これより短い待ちは、出すとかえって目障り
    static let thinkingThreshold = 0.7

    /// 返事を待つ間、文字を出していた場所に小さな「考え中」のカプセルを出す。model が空なら点だけ。
    private func startThinking(_ model: String) {
        guard recording == nil else { return }  // 次の録音が始まっていたら、そちらの表示を優先
        let mouse = NSEvent.mouseLocation
        bubble.show(name: model, topLeft: popup.lastTopLeft ?? NSPoint(x: mouse.x, y: mouse.y - 16))
    }

    private func stopThinking() { bubble.hide() }

    private func rebuildCommandsMenu() {
        commandsMenu.removeAllItems()
        if commands.isEmpty {
            commandsMenu.addItem(NSMenuItem(title: "（まだありません。設定…の「文章の整え」で足せます）", action: nil, keyEquivalent: ""))
        }
        for (index, command) in commands.prefix(99).enumerated() {
            commandsMenu.addItem(NSMenuItem(title: "\(index + 1)　\(command.title)", action: nil, keyEquivalent: ""))
        }
        commandsMenu.addItem(NSMenuItem(title: "0　取り消し", action: nil, keyEquivalent: ""))
    }

    /// 書き換える対象を決める: 選択中の文章、なければ直前に入力した文章。
    private func resolveCommandTarget() -> Bool {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if let selected = Inserter.selectedText() {
            commandTarget = selected
            commandReplaceCount = 0
            log("指示の対象: 選択中の文章（\(selected.count)字）")
            return true
        }
        if let last = lastInsert, last.pid == front, Date().timeIntervalSince(last.date) < 120 {
            commandTarget = last.text
            commandReplaceCount = last.text.count
            log("指示の対象: 直前に入力した文章（\(last.text.count)字）")
            return true
        }
        return false
    }

    private func showNoTarget() {
        popup.show("指示の対象がありません（文章を選択するか、音声入力の直後に使う）")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.recording == nil { self?.popup.dismiss() }
        }
    }

    @objc private func reloadVocabulary() { engine.sendReload() }

    private func setState(_ text: String) {
        stateItem.title = text
    }

    private func setIcon() {
        switch recording {
        case .dictate: statusIcon.set(.dictating)
        case .command: statusIcon.set(.commanding)
        case nil:
            if MeetingRecorder.shared.phase == .recording || MeetingRecorder.shared.phase == .paused { statusIcon.set(.meeting); return }
            statusIcon.set(!engineReady ? .loading : (jobs.isEmpty ? .idle : .working))
        }
    }

    private func fail(_ text: String) {
        log(text)
        setState(text)
    }

    // MARK: 録音

    /// キーを離してから実際に録音を止めるまでの猶予。語尾が切れないようにする。
    /// この間にもう一度押したら、同じ録音を続ける。
    private let tailGrace = 0.3
    private var pendingStop: DispatchWorkItem?
    private var pressedAt = Date()
    /// いま聞く言語。ふだんの言語から、録音中の E で切り替わる
    private var language = Language.main

    /// 録音をやり直して、もう一方の言語で聞く。
    private func switchLanguage(_ purpose: Purpose) {
        let next = language.other
        cancelRecording(reason: "言語を切り替え: \(next.title)")
        language = next
        startRecording(purpose)
    }
    private var firstAudioLogged = true

    private func pressed(_ purpose: Purpose) {
        if purpose == .dictate, let onboarding, onboarding.isVisible {
            onboarding.model.keyPressed = true  // 0.15.0: キーの段は「話してみる」にまとめたので、押したらそのまま録音する
        }
        if let pending = pendingStop, recording == purpose {
            pending.cancel()
            pendingStop = nil
            if holdMode { return }  // 離してすぐ押し直した: 同じ録音を続ける
        }
        if let current = recording {
            // 録音中: 同じキーなら（切り替え方式の）終了。別のキーは無視する
            if current == purpose, !holdMode { requestStop() }
            return
        }
        startRecording(purpose)
    }

    private func released(_ purpose: Purpose) {
        if holdMode, recording == purpose { requestStop() }
    }

    /// 録音が止まらなくなる事故を防ぐ見張り。長押し方式で、押しているはずのキーが実際には押されていなければ止める。
    private func startWatchdog() {
        watchdog?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, let purpose = self.recording, self.holdMode, self.pendingStop == nil else { return }
            guard let key = (purpose == .dictate ? self.dictateKey : self.commandKey).key else { return }
            if !CGEventSource.flagsState(.combinedSessionState).contains(key.generalFlag) {
                log("見張り: キーが離されているのに録音中だったので止める")
                self.requestStop()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func startRecording(_ purpose: Purpose) {
        // 前の録音の結果を待っている最中でも始められる（エンジンは届いた順に処理する）
        guard engineReady, recording == nil, trial == nil else { return }
        if purpose == .command, !resolveCommandTarget() {
            showNoTarget()
            return
        }
        let heard: Language = purpose == .command ? .ja : language  // 指示のキーは、いつも日本語で聞く
        engine.sendStart(language: heard)
        if heard != .ja { log("聞く言語: \(heard.title)") }
        if ScreenText.enabled, heard == .ja {
            // 画面の語: 入力先の窓の文字を読んで渡す。読むのに時間がかかるアプリでも録音を待たせないよう、別のスレッドで
            DispatchQueue.global(qos: .userInitiated).async { [engine] in
                if let text = ScreenText.frontWindowText() { engine.sendScreen(text) }
            }
        }
        pressedAt = Date()
        firstAudioLogged = false
        do {
            try recorder.start()
        } catch {
            engine.sendCancel()
            jobs.append(Job(purpose: .dictate))  // cancel にも stopped が返るので、数を合わせる
            fail(error.localizedDescription)
            // 何も出ないと、キーが効いていないように見えるので、カーソルの近くにも出す（0.7.2）
            popup.show("録音を始められません: \(error.localizedDescription)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                if self?.recording == nil { self?.popup.dismiss() }
            }
            return
        }
        recording = purpose
        // ファイルの文字起こしは、音声入力の間は一時停止（音声入力を待たせない）
        FileTranscriber.shared.pause(true)
        preset = nil
        pendingTens = nil
        spotted = nil
        popupText = ""
        keyTap.armed = !commands.isEmpty  // 編集モード（0.11.0）でも数字キーの指示を使う
        keyTap.recording = true
        keyTap.switchable = purpose == .dictate
        startWatchdog()
        setIcon()
        popup.hide()
        bubble.hide()
        commandList.hide()
        afterMark.hide(animated: false)
        recordingApp = NSWorkspace.shared.frontmostApplication
        showPopup()
    }

    /// 指示で書き換える対象の頭の部分と、次にできること（「待ち」の案内の代わり）
    private func targetPreview(_ hint: String) -> String {
        guard !commandTarget.isEmpty else { return hint + "（無ければ離す）" }
        let flat = commandTarget.replacingOccurrences(of: "\n", with: " ")
        let head = flat.count > 40 ? String(flat.prefix(40)) + "…" : flat
        return "「\(head)」を書き換えます。離すと実行（\(hint)）"
    }

    private func placeholder(_ purpose: Purpose) -> String {
        if purpose == .command {
            return preset == nil ? "✦ 指示をどうぞ（例: 英語にして）。数字キーでも選べます" : "✦ " + targetPreview("付け足す指示があれば話す")
        }
        // 音声入力のキーで数字を押し、まだ話していない: 何を書き換えるかを、押した瞬間に見せる（0.12.1）
        if preset != nil, !commandTarget.isEmpty { return targetPreview("話すと、その文を書き換え") }
        if language == .en { return "English…" }
        return language == Language.main ? "音声入力中…" : "日本語…"
    }

    private func requestStop() {
        guard recording != nil, pendingStop == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            self?.pendingStop = nil
            self?.stopRecording()
        }
        pendingStop = item
        DispatchQueue.main.asyncAfter(deadline: .now() + tailGrace, execute: item)
    }

    private func stopRecording() {
        guard let purpose = recording else { return }
        recorder.stop()
        recording = nil
        // 整えが終わる頃に、ファイルの文字起こしを再開する
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { FileTranscriber.shared.pause(false) }
        popup.context = nil  // 送った後の表示（外部の LLM の途中の答えなど）には、上の1行を出さない
        let seconds = Date().timeIntervalSince(pressedAt)
        let heardLanguage = purpose == .command ? "ja" : language.rawValue
        if !Language.keepSwitched { language = Language.main }  // 切り替えは、その録音の1回だけ
        keyTap.armed = false
        keyTap.recording = false
        keyTap.switchable = false
        watchdog?.invalidate()
        commandList.hide()  // 0 を押したまま録音が終わると、0 を離したことが届かないため
        if let preset, purpose == .dictate {
            jobs.append(Job(purpose: .dictate, replaceCount: commandReplaceCount, preset: true,
                            seconds: seconds, instruction: preset.trigger, language: heardLanguage,
                            original: commandTarget.isEmpty ? nil : commandTarget))
            engine.sendStop(command: preset, target: commandTarget.isEmpty ? nil : commandTarget)
        } else if let preset, purpose == .command {
            // 編集モードで数字キーの指示を選んだ: 対象に指示を実行（話した言葉は付け足し）
            jobs.append(Job(purpose: .command, replaceCount: commandReplaceCount,
                            seconds: seconds, instruction: preset.trigger, language: heardLanguage,
                            original: commandTarget))
            engine.sendStop(edit: preset, target: commandTarget)
        } else if purpose == .command {
            jobs.append(Job(purpose: .command, replaceCount: commandReplaceCount,
                            seconds: seconds, instruction: "自由な指示", language: heardLanguage,
                            original: commandTarget))
            engine.sendStop(target: commandTarget)
        } else {
            jobs.append(Job(purpose: .dictate, seconds: seconds, language: heardLanguage))
            engine.sendStop()
        }
        if !jobs.isEmpty { jobs[jobs.count - 1].app = recordingApp }
        setIcon()
        if let name = remoteName(purpose) {
            // 外部の LLM（0.8.6）: ポップアップを消さずに残し、届いた答えを同じ場所で前から順に入れ替え、終わったら1回だけ消す。
            // 消す → 点のカプセル → またポップアップ、と出し分けると、ちらついて見えるため
            thinkingModel = name
            showingProgress = true
            let text = popupText.isEmpty ? "" : (purpose == .command ? "✦ " + popupText : popupText)
            popup.show(text.isEmpty ? "…" : text, badge: name)
            return
        }
        popup.dismiss()  // 離したら（語尾の猶予の後）すぐ、選んだ消え方で消す。待ち中の印はメニューバーの「…」だけ
    }

    /// この録音の結果を外部の LLM に送るなら、その名前（数字キーの指示に割り当てた LLM か、整えに選んだ LLM）
    private func remoteName(_ purpose: Purpose) -> String? {
        if let model = preset?.model { return model }
        guard llmTier.hasPrefix("remote:") else { return nil }
        return String(llmTier.dropFirst("remote:".count))
    }

    private func cancelRecording(reason: String) {
        guard recording != nil else { return }
        log("録音を取り消し: \(reason)")
        if !Language.keepSwitched { language = Language.main }
        pendingStop?.cancel()
        pendingStop = nil
        recorder.stop()
        recording = nil
        FileTranscriber.shared.pause(false)
        popup.context = nil
        keyTap.armed = false
        keyTap.recording = false
        keyTap.switchable = false
        watchdog?.invalidate()
        commandList.hide()
        jobs.append(Job(purpose: .dictate))  // cancel にも空の stopped が返る
        engine.sendCancel()
        setIcon()
        popup.hide()
    }

    /// 設定の「言ってみる」: seconds 秒だけ録音して、認識がどう書いたかを done に渡す。始められなければ false。
    func hearOnce(seconds: Double, done: @escaping (String, String) -> Void) -> Bool {
        guard engineReady, recording == nil, trial == nil else { return false }
        engine.sendStartTrial()
        do {
            try recorder.start()
        } catch {
            engine.sendCancel()
            trial = { _, _ in }
            return false
        }
        trial = done
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.trial != nil else { return }
            self.recorder.stop()
            self.engine.sendStop()
        }
        return true
    }

    // MARK: エンジンからの知らせ

    private func handle(_ message: EngineProcess.Message) {
        switch message {
        case .chatDelta(let id, let text):
            ChatModel.shared.delta(id: id, text: text)
            return
        case .chatDone(let id, let text, let seconds, let cancelled, let model):
            ChatModel.shared.done(id: id, text: text, seconds: seconds, cancelled: cancelled, model: model)
            AgentModel.shared.interrupted(id: id)  // エージェントの計画づくりが打ち切られた時も chat_done が来る
            return
        case .agentProgress(let id, let tokens):
            AgentModel.shared.progress(id: id, tokens: tokens)
            return
        case .agentPlan(let id, let text, let seconds):
            AgentModel.shared.planned(id: id, text: text, seconds: seconds)
            return
        case .agentError(let id, let message):
            AgentModel.shared.failed(id: id, message: message)
            return
        case .chatError(let id, let message):
            ChatModel.shared.failed(id: id, message: message)
            return
        case .chatReading(let id, let index, let total):
            ChatModel.shared.reading(id: id, index: index, total: total)
            return
        case .chatCompacting(let id):
            ChatModel.shared.compacting(id: id)
            return
        case .chatCompacted(let id, let summary, let count):
            ChatModel.shared.compacted(id: id, summary: summary, count: count)
            return
        case .ready(let words, let list, let llm):
            LLMName.shared.current = llm
            log("エンジン準備完了（数字キーの指示: \(list.map { $0.title }.joined(separator: "、"))）")
            commands = list
            onboarding?.model.engineReady = true
            if let files { engine.sendKeys(files.keys()) }
            engine.sendSaving(on: Recordings.enabled, days: Recordings.days)
            rebuildCommandsMenu()
            engineReady = true
            setState("準備完了（登録語 \(words)）")
            setIcon()
        case .update(let settled, let pending, _, _, let command, let body):
            // 前の録音の結果待ちが残っている間に届く update は、前の録音のもの
            if recording != nil, jobs.isEmpty {
                popupText = settled + pending
                let before = spotted?.command
                spotted = command.map { (command: $0, body: body ?? "") }
                // 合言葉が通じた瞬間だけ、合言葉の文字を塵にして消す
                var dust: (full: String, word: String)?
                if let command, before == nil {
                    log("合言葉が通じた: \(command)")
                    var word = String(popupText.dropFirst((body ?? "").count))
                    if !command.isEmpty, let cut = word.range(of: command, options: .backwards) {
                        // 自由な指示: 合言葉の後ろにもう指示が続いていたら、合言葉の部分だけ
                        if !commands.contains(where: { $0.trigger == command }) { word = String(word[..<cut.lowerBound]) }
                    }
                    word = word.trimmingCharacters(in: CharacterSet(charactersIn: "、。？！，．,.?! 　"))
                    if !word.isEmpty { dust = (popupText, word) }
                }
                showPopup(dust: dust)
            }
        case .polishing(_, let command, let model, let estimate):
            let wait = estimate.map { String(format: "見積もり %.1f秒", $0) } ?? "見積もりなし"
            if let command {
                log("指示を実行中: \(command)\(model.map { "（\($0) へ送信）" } ?? "")（\(wait)）")
            } else {
                log("全文を整え直し中（\(wait)）")
            }
            // 別のLLMへ送るときは必ず、手元のLLMのときは待ちが長くなりそうなときだけ、「処理中」の演出を出す
            if showingProgress {
                // 離した時に出したポップアップを、そのまま使う（点のカプセルは出さない）
            } else if let model {
                thinkingModel = model
                startThinking(model)
            } else if let estimate, estimate >= Self.thinkingThreshold {
                startThinking("")
            }
        case .progress(let text, let thinking):
            // 外部の LLM の途中の答え（0.8.5）: 離した時に残したポップアップの中で、前から順に入れ替える（0.8.6）
            // 「考え中」は出さない（利用者の判断: 出力があればよい）。考えている間は、話した文章をそのまま出しておく
            guard recording == nil, showingProgress, !text.isEmpty else { break }
            _ = thinking
            popup.show(text, badge: thinkingModel)
        case .stopped(let text, let raw, _, let mode, let onTarget):
            if showingProgress {
                showingProgress = false
                // 入力する前に、選んだ消え方で1回だけ消す（いきなり消すと、ちらついて見える）
                if recording == nil { popup.dismiss() }
            }
            // 話した中身をログに書くのは、保存する設定（開発者向け）のときだけ
            if Recordings.enabled {
                log("認識結果[\(mode)]: \(raw)")
                if mode != "raw" { log("入力する文章: \(text)") }
            } else {
                log("認識結果[\(mode)]: \(raw.count)字 → 入力 \(text.count)字")
            }
            stopThinking()
            var job = jobs.isEmpty ? Job(purpose: .dictate) : jobs.removeFirst()
            // 数字キーの指示で、話した文章に実行した場合は、消すものはない
            if job.preset, !onTarget { job.replaceCount = 0; job.original = nil }
            job.raw = raw
            job.mode = job.purpose == .command || job.original != nil ? "command" : mode
            remember(text: text, raw: raw, mode: mode, job: job)
            finish(text, job: job)
        case .instructed(let text):
            repolishing = false
            guard let last = lastInsert else { break }
            if text.isEmpty {
                notice("指示を実行できませんでした")
            } else if text == last.text {
                notice("指示を実行しても、同じ文章でした")
            } else {
                // 書き換える前の文（今入っている文）を original に残し、「書き換える前に戻す」で戻せるように
                replaceLast(with: text, raw: last.raw, mode: "command", original: last.text)
            }
        case .repolished(let text):
            repolishing = false
            guard let last = lastInsert else { break }
            if text.isEmpty || text == last.text {
                notice("もう一度整えても、同じ文章でした")
            } else {
                replaceLast(with: text, raw: last.raw, mode: "polish", original: nil)
            }
        case .heard(let plain, let text):
            if Recordings.enabled { log("試し聞き: \(plain)\(text == plain ? "" : " → \(text)")") }
            trial?(plain, text)
            trial = nil
        case .error(let message):
            fail("認識エンジン: \(message)")
        }
    }

    // MARK: 録音中の表示と、直前の文の操作（0.10.0）

    private var recordingApp: NSRunningApplication?

    /// ライブ表示の上の1行: 入力先のアプリ、いまのモード、整えの設定
    private func context(_ purpose: Purpose) -> Popup.Context {
        let app = recordingApp
        var parts: [String] = []
        if let name = app?.localizedName { parts.append(name) }
        parts.append(purpose == .command ? "編集" : "音声入力")
        if purpose == .command {
            parts.append(commandReplaceCount > 0 ? "直前の文を書き換え" : "選択中の文を書き換え")
            if let preset { parts.append("実行: " + (preset.model ?? historyLLM ?? "なし")) }
        } else if let preset {
            // 指示の名前は本文の下の「> 指示」に出るので、ここは実行するモデル
            parts.append("指示を実行: " + (preset.model ?? historyLLM ?? "なし"))
        } else if language == .en {
            parts.append("英語（整えなし）")
        } else if llmTier == "none" {
            parts.append("整えなし")
        } else if let name = historyLLM {
            parts.append("整え: " + name)
        }
        return Popup.Context(icon: app?.icon, text: parts.joined(separator: "  ·  "))
    }

    /// 入れた文章の終わりのそばに、操作の印を出す（入力が画面に反映されるのを少し待ってから位置を取る）
    private func showAfterMark() {
        // 文字カーソルの位置を教えないアプリ（ターミナルなど）では、録音中の表示があった所に出す（そこを見ているため）
        // 小窓を下中央に固定している時は、そこは文章と関係ないので使わない（入力欄・窓の右下へ）
        let spot = Popup.Place.current == .caret ? popup.lastTopLeft.map { NSPoint(x: $0.x + 16, y: $0.y - 16) } : nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.recording == nil, self.lastInsert != nil else { return }
            let (center, screen) = Popup.markSpot(fallback: spot, typed: self.lastInsert?.text ?? "")
            self.afterMark.menu = { [weak self] in self?.makeLastMenu() }
            self.afterMark.show(at: center, in: screen)
        }
    }

    /// 直前の文の操作のメニュー（印と、メニューバーの「直前の文」で同じもの）
    fileprivate func fillLastMenuIfMine(_ menu: NSMenu) {
        if menu === lastMenu { fillLastMenu(menu) }
    }

    private func makeLastMenu() -> NSMenu {
        let menu = NSMenu()
        fillLastMenu(menu)
        return menu
    }

    private func fillLastMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        guard let last = lastInsert else {
            menu.addItem(NSMenuItem(title: "（まだありません）", action: nil, keyEquivalent: ""))
            return
        }
        // 何のメニューか分かるように、見出し（どのアプリに入れた文か）と、文の頭を出す（0.12.0）
        let where_ = last.app.isEmpty ? "" : "（\(last.app)）"
        if #available(macOS 14.0, *) {
            menu.addItem(.sectionHeader(title: "いま入れた文\(where_)"))
        }
        let flat = last.text.replacingOccurrences(of: "\n", with: " ")
        let preview = flat.count > 32 ? String(flat.prefix(31)) + "…" : flat
        let head = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        head.attributedTitle = NSAttributedString(string: "「\(preview)」", attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        head.isEnabled = false
        menu.addItem(head)
        menu.addItem(.separator())
        func item(_ title: String, _ detail: String, _ symbol: String, _ action: Selector, enabled: Bool = true) {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            entry.isEnabled = enabled && recording == nil && !repolishing
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            if #available(macOS 14.4, *) { entry.subtitle = detail } else { entry.toolTip = detail }
            menu.addItem(entry)
        }
        let canPolish = last.mode != "command" && !last.raw.isEmpty && llmTier != "none" && engineReady
        if let original = last.original {
            item("書き換える前に戻す", "指示を使う前の文に置き換える", "arrow.uturn.backward", #selector(revertToOriginal),
                 enabled: !original.isEmpty)
        } else {
            item(repolishing ? "整えています…" : "もう一度整える", "句読点と言い回しを整え直して置き換える", "wand.and.stars",
                 #selector(repolishLast), enabled: canPolish)
            item("整える前に戻す", "話したままの文に置き換える", "arrow.uturn.backward", #selector(revertToRaw),
                 enabled: !last.raw.isEmpty && last.raw != last.text)
        }
        // 指示で書き換える（0.12.8）
        if !commands.isEmpty {
            let root = NSMenuItem(title: "指示で書き換える", action: nil, keyEquivalent: "")
            root.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
            if #available(macOS 14.4, *) { root.subtitle = "数字キーの指示を、この文に実行して置き換える" }
            root.isEnabled = recording == nil && !repolishing && engineReady
            let sub = NSMenu()
            sub.autoenablesItems = false
            for (index, command) in commands.enumerated() {
                let entry = NSMenuItem(title: "\(index + 1). \(command.title)", action: #selector(instructLast(_:)), keyEquivalent: "")
                entry.target = self
                entry.tag = index
                entry.isEnabled = root.isEnabled && (command.model != nil || llmTier != "none")
                sub.addItem(entry)
            }
            root.submenu = sub
            menu.addItem(root)
        }
        menu.addItem(.separator())
        item("コピー", "この文をクリップボードへ", "doc.on.doc", #selector(copyLast))
        item("もう一度入力", "今のカーソルの位置へ、この文を入れる", "text.cursor", #selector(typeLast))
        if !last.app.isEmpty {
            menu.addItem(.separator())
            let note = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            note.attributedTitle = NSAttributedString(string: "置き換えられるのは、\(last.app) で入力から2分以内", attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.tertiaryLabelColor,
            ])
            note.isEnabled = false
            menu.addItem(note)
        }
    }

    @objc private func instructLast(_ sender: NSMenuItem) {
        guard let last = lastInsert, !repolishing, commands.indices.contains(sender.tag) else { return }
        let command = commands[sender.tag]
        repolishing = true
        log("直前の文に指示: \(command.trigger)（\(last.text.count)字）")
        engine.sendInstruct(command, text: last.text)
    }

    @objc private func repolishLast() {
        guard let last = lastInsert, !repolishing else { return }
        repolishing = true
        log("もう一度整える（\(last.raw.count)字）")
        engine.sendRepolish(last.raw)
    }

    @objc private func revertToRaw() {
        guard let last = lastInsert else { return }
        replaceLast(with: last.raw, raw: last.raw, mode: "raw", original: nil)
    }

    @objc private func revertToOriginal() {
        guard let last = lastInsert, let original = last.original else { return }
        replaceLast(with: original, raw: last.raw, mode: "raw", original: nil)
    }

    @objc private func copyLast() {
        guard let last = lastInsert else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(last.text, forType: .string)
        NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    }

    @objc private func typeLast() {
        guard let last = lastInsert else { return }
        // メニューを閉じて、入力先に戻ってから打つ
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.insert(last.text, job: Job(purpose: .dictate, raw: last.raw, mode: last.mode))
        }
    }

    /// 直前に入れた文章を、別の文章に置き換える。入れたアプリで、2分以内、カーソルが動いていない時だけ
    private func replaceLast(with text: String, raw: String, mode: String, original: String?) {
        guard let last = lastInsert, recording == nil else { return }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == last.pid,
            Date().timeIntervalSince(last.date) < 120
        else {
            notice("入れた場所から離れたため、置き換えられません（「コピー」は使えます）")
            return
        }
        if let before = Inserter.textBeforeCaret(utf16Count: last.text.utf16.count), before != last.text {
            log("置き換えを止めた: カーソルの前が直前の文と違う")
            notice("カーソルが動いたため、置き換えませんでした")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            do {
                try Inserter.backspace(last.text.count)
                let typed = try Inserter.type(text)
                self.lastInsert = LastInsert(
                    text: typed, pid: last.pid, date: Date(), raw: raw, mode: mode, original: original, app: last.app)
                self.showAfterMark()
            } catch {
                self.notice("置き換えられません: \(error.localizedDescription)")
            }
        }
    }

    /// カーソルの近くに短く知らせる
    private func notice(_ text: String) {
        guard recording == nil else { return }
        popup.context = nil
        popup.show(text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            if self?.recording == nil { self?.popup.dismiss() }
        }
    }

    /// 履歴に1行残す（履歴がオフなら History が何もしない）。入力先は、今の前面のアプリ
    private func remember(text: String, raw: String, mode: String, job: Job) {
        guard !text.isEmpty, job.seconds != nil else { return }  // 試し聞きと、始められなかった録音は残さない
        let front = job.app ?? NSWorkspace.shared.frontmostApplication
        History.append(HistoryEntry(
            time: Date(), text: text, raw: raw, seconds: job.seconds, appID: front?.bundleIdentifier,
            appName: front?.localizedName, mode: job.purpose == .command || job.preset ? "command" : mode,
            instruction: job.instruction, language: job.language, llm: historyLLM, version: AppInfo.version))
    }

    private func finish(_ text: String, job: Job) {
        setIcon()
        guard !text.isEmpty else { return }
        // 録音中や整えの間に別のアプリへ移った: そのまま打つと、移った先に入ってしまう（0.15.3）。
        // 元のアプリを前面に戻すと、移った先の作業を勝手に切り替えてしまうので、入れずに札へ預ける
        if let from = job.app, let front = NSWorkspace.shared.frontmostApplication,
            front.processIdentifier != from.processIdentifier {
            log("入力先: 録音を始めた \(from.localizedName ?? "?") から \(front.localizedName ?? "?") へ移ったため、札へ")
            keepCard.show(text, note: "録音を始めた \(from.localizedName ?? "アプリ") から移りました") { [weak self] in
                // 「入力」: 今の前面のアプリへ。押したボタンの操作が終わってから打つ
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    self?.insert(text, job: Job(purpose: .dictate))
                }
            }
            return
        }
        // 入力先（文字カーソル）が無いときは、入力せずに左下へ浮かせておく（入れると文章がどこかへ消えるため）
        let target = Inserter.target()
        log("入力先: \(target.note)")
        if case .none = target {
            keepCard.show(text, note: "入力先が見つかりません") { [weak self] in
                // 「入力」: 利用者が入力先を選び直した後。少し待って、押したボタンの操作が終わってから打つ
                // そのときも「なし」と見えるアプリは見分けが外れているので覚えて、次からは止めない
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    Inserter.rememberTypeAnyway()
                    self?.insert(text, job: Job(purpose: .dictate))
                }
            }
            return
        }
        insert(text, job: job)
    }

    private func insert(_ text: String, job: Job) {
        do {
            if job.replaceCount > 0 {
                try Inserter.backspace(job.replaceCount)  // 直前に入力した文章を消してから、書き換えた結果を入れる
            }
            let typed = try Inserter.type(text)
            if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
                lastInsert = LastInsert(
                    text: typed, pid: pid, date: Date(), raw: job.raw, mode: job.mode, original: job.original,
                    app: NSWorkspace.shared.frontmostApplication?.localizedName ?? "")
                showAfterMark()
            }
        } catch {
            // 入力欄に入れられないときは、消さずにクリップボードへ置いて知らせる
            // 履歴を残すクリップボードのアプリや、ほかの Apple 機器へ広がらないよう、「一時的・秘密」の印を付ける
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            let reason = (error as? Inserter.Failure) == .secureInput ? "保護された入力欄" : "アクセシビリティの許可なし"
            popup.show("（\(reason)のためコピーしました）\(text)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                if self?.recording == nil { self?.popup.dismiss() }
            }
        }
    }
}

extension AppDelegate {
    /// メニューバーの「直前の文」を開くたびに作り直す
    func menuNeedsUpdate(_ menu: NSMenu) {
        fillLastMenuIfMine(menu)
    }
}
