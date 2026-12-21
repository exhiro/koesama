import AppKit
import Combine
import AVFoundation
import ServiceManagement
import SwiftUI

/// 設定画面の中身。開いたときにファイルと UserDefaults から読み、変えるたびに自動で書き戻して反映する。
final class SettingsModel: ObservableObject {
    let files: ConfigFiles
    var onSave: () -> Void = {}
    var onPreview: (Popup.DismissStyle) -> Void = { _ in }
    /// 「言ってみる」: 数秒録音して、認識がどう書いたか（語彙なし、いまの語彙で直した後）を返す
    var onHear: (Double, @escaping (String, String) -> Void) -> Bool = { _, _ in false }
    @Published var hearing: UUID?  // いま聞いている語
    @Published var heard: (id: UUID, plain: String, text: String)?  // 直近の試し聞きの結果

    static let hearSeconds = 3.0

    func hear(_ entry: VocabEntry) {
        guard hearing == nil else { return }
        heard = nil
        saveIfChanged()  // 直前に書いた読みを、聞く前に反映する
        let id = entry.id
        if onHear(SettingsModel.hearSeconds, { [weak self] plain, text in
            self?.hearing = nil
            self?.heard = (id, plain, text)
        }) {
            hearing = id
        } else {
            heard = (id, "", "")
        }
    }

    /// 試し聞きで聞こえた形を、その語の読みに足す。
    func addHeard(to id: UUID) {
        guard let heard, heard.id == id, let index = vocab.firstIndex(where: { $0.id == id }) else { return }
        let current = vocab[index].readings.trimmingCharacters(in: .whitespaces)
        vocab[index].readings = current.isEmpty ? heard.plain : current + "," + heard.plain
        self.heard = nil
    }

    @Published var dictateKey = "rightOption"
    @Published var commandKey = "none"
    @Published var holdMode = true
    @Published var dismissStyle = Popup.DismissStyle.mist.rawValue
    /// 送った後の印（UserDefaults に直接残す。0.12.4）
    @Published var popupPlace = Popup.Place.current.rawValue {
        didSet { UserDefaults.standard.set(popupPlace, forKey: Popup.Place.key) }
    }
    @Published var afterMarkShow = AfterMark.enabled {
        didSet { UserDefaults.standard.set(afterMarkShow, forKey: AfterMark.showKey) }
    }
    @Published var afterMarkSeconds = AfterMark.lifetime {
        didSet { UserDefaults.standard.set(afterMarkSeconds, forKey: AfterMark.secondsKey) }
    }
    /// 窓の外観（変えるとすぐ反映。UserDefaults に直接残す）
    @Published var appearance = AppAppearance.current {
        didSet { AppAppearance.current = appearance }
    }
    /// ダッシュボードの色のテーマと文字の大きさ（0.13.0）
    @Published var dashTheme = DashTheme.current {
        didSet { DashTheme.current = dashTheme }
    }
    @Published var dashFontScale = Double(DashFont.scale) {
        didSet { UserDefaults.standard.set(dashFontScale, forKey: DashFont.key) }
    }
    @Published var llmTier = "auto"
    /// ログイン時に自動で起動するか。保存先は Mac 本体（システム設定の「ログイン項目」）で、ここはその写し
    @Published var launchAtLogin = false
    @Published var loginNote = ""
    @Published var vocab: [VocabEntry] = []
    /// 画面の語: 使うかどうか、話した言葉の一覧、消した語、保持の日数（0 は消さない）
    @Published var screenWordsOn = ScreenText.enabled
    @Published var screenWords: [ScreenWordEntry] = []
    @Published var screenDays = 0
    private var blockedScreenWords: [String] = []
    // 確認の窓を出しているか（この作りでは @State が使えないので、ここに持つ）
    @Published var confirmScreenOff = false
    @Published var confirmScreenClear = false
    var onForgetScreenWords: () -> Void = {}
    /// 開発者向け: 録音と認識結果を保存するか、何日残すか（0 は消さない）
    @Published var saveRecordings = Recordings.enabled
    @Published var recordingDays = Recordings.days
    @Published var confirmDeleteRecordings = false
    @Published var recordingsNote = ""
    @Published var mainLanguage = Language.main.rawValue
    @Published var keepLanguage = Language.keepSwitched

    func setMainLanguage(_ value: String) {
        mainLanguage = value
        Language.main = Language(rawValue: value) ?? .ja
        onSave()
    }

    func setKeepLanguage(_ on: Bool) {
        keepLanguage = on
        Language.keepSwitched = on
    }

    /// 使うマイク（0.8.0）: 空なら Mac の設定に従う。選ぶとすぐ覚え、次の録音から使う
    @Published var microphone = Microphones.preferredUID
    @Published var microphones: [InputDevice] = []
    @Published var systemMicrophone = ""

    func refreshMicrophones() {
        microphones = Microphones.list()
        systemMicrophone = Microphones.systemDefault()?.name ?? "見つかりません"
    }

    func setMicrophone(_ uid: String) {
        microphone = uid
        Microphones.preferredUID = uid
        Microphones.preferredName = microphones.first { $0.uid == uid }?.name ?? ""
    }

    /// 選んだマイクがつながっていない時の、一覧での表示
    var missingMicrophone: String? {
        guard !microphone.isEmpty, !microphones.contains(where: { $0.uid == microphone }) else { return nil }
        let name = Microphones.preferredName
        return (name.isEmpty ? "選んだマイク" : name) + "（つながっていません）"
    }
    var onDeleteRecordings: () -> Void = {}
    /// モデルの置き場の管理（AppDelegate が置き場所を見つけてから入れる）
    var library: ModelLibrary?
    var dataFolder: URL { files.root.appendingPathComponent("data") }

    func setSaveRecordings(_ on: Bool) {
        saveRecordings = on
        Recordings.enabled = on
        if !on { LogFile.clear() }  // 保存オンの間にログへ書いた認識結果も残さない
        onSave()
    }

    func setRecordingDays(_ days: Int) {
        recordingDays = days
        Recordings.days = days
        onSave()
    }
    /// 履歴を残す・残さない。オフにする時は、残っている履歴を消すかも選ぶ（統計は履歴から数えるので、一緒に無くなる）
    func setHistoryOn(_ on: Bool, deleting: Bool = false) {
        historyOn = on
        History.enabled = on
        if deleting { History.deleteAll() }
    }

    func setHistoryDays(_ days: Int) {
        historyDays = days
        History.days = days
        History.prune()
    }

    /// 開発者向けの記録（録音の保存をオンにしていた間の sessions.jsonl）
    var sessionsFile: URL { dataFolder.appendingPathComponent("sessions.jsonl") }
    var canImportSessions: Bool { FileManager.default.fileExists(atPath: sessionsFile.path) }

    func importSessions() {
        let added = History.importSessions(from: sessionsFile)
        historyNote = added > 0 ? "\(added)件を取り込みました" : "新しく取り込むものはありませんでした"
    }

    func forgetTypeAnyway(_ id: String) {
        Inserter.forgetTypeAnyway(id)
        typeAnywayApps = Inserter.typeAnywayApps
    }

    @Published var commands: [CommandEntry] = []
    @Published var keywords = ""
    @Published var models: [ModelEntry] = []
    @Published var status = ""
    // 画面の状態（どの項目を開いているか、何を編集中か）
    @Published var category: SettingsCategory = .general
    /// 設定の検索（0.9.0）
    @Published var query = ""
    @Published var highlight: String?
    @Published var polishTab = 0  // 文章の整え: 0 = モデルと画面の文脈、1 = 数字キーの指示
    /// 履歴（0.9.0）: 残すか、何日残すか
    @Published var historyOn = History.enabled
    @Published var historyDays = History.days
    @Published var confirmHistoryOff = false
    @Published var confirmHistoryClear = false
    @Published var historyNote = ""
    /// 札の「入力」で入れたアプリ（入力先を見分けられなくても、止めずに入れる）
    @Published var typeAnywayApps: [String] = Inserter.typeAnywayApps
    /// メインの窓の画面を開く（設定の検索から、単語帳やモデルへ飛ぶ時）
    var onOpenMain: (MainPage) -> Void = { _ in }
    @Published var editingCommand: CommandEntry?
    @Published var editingModel: ModelEntry?
    private var saved = ""
    private var watcher: AnyCancellable?

    /// 整え用LLMの3段階（エンジン側の polish.py の TIERS と合わせる）
    static let tiers: [(id: String, title: String, folder: String, name: String)] = [
        ("ume", "軽い（メモリ約3GB）", "gemma-4-e2b-it-4bit", "Gemma 4 E2B"),
        ("take", "標準（約4.5GB）", "gemma-4-e4b-it-4bit", "Gemma 4 E4B"),
        ("matsu", "高品質（約7GB）", "gemma-4-12B-it-4bit", "Gemma 4 12B"),
    ]

    /// 「おまかせ」のときに選ばれる段階（エンジン側の tier_for_this_mac と同じ境目）
    static var autoTier: String {
        let gb = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        return gb < 12 ? "ume" : gb < 24 ? "take" : "matsu"
    }

    /// いま使われるモデルの名前と出どころ（控えめに見せる1行）
    var llmCredit: String {
        if llmTier == "none" { return "整えのモデルを読み込みません" }
        if let name = remoteTierName {
            let entry = models.first { ConfigFiles.modelName($0.name) == name }
            return "外部の LLM: \(name)（\(entry?.model ?? "?")）"
        }
        let id = llmTier == "auto" ? SettingsModel.autoTier : llmTier
        let name = SettingsModel.tiers.first { $0.id == id }?.name ?? ""
        return "\(name) · Google · Apache-2.0"
    }

    /// 整えに外部の LLM を選んでいる時の、その名前（0.8.1）
    var remoteTierName: String? { llmTier.hasPrefix("remote:") ? String(llmTier.dropFirst("remote:".count)) : nil }

    /// 説明書の「メモリの使用量と、減らす方法」（外部の LLM で整える前に読んでもらう）
    static let memoryGuide = URL(string: "https://github.com/exhiro/koesama/blob/main/docs/memory.md")!

    /// 外部の LLM で整える時の注意（どこへ送るかで言い方を変える）
    func remoteTierWarning(_ tier: String?) -> String {
        guard let tier, tier.hasPrefix("remote:") else { return "" }
        let name = String(tier.dropFirst("remote:".count))
        let url = models.first { ConfigFiles.modelName($0.name) == name }?.url ?? ""
        let host = URL(string: url.trimmingCharacters(in: .whitespaces))?.host ?? url
        let common = "通信に時間がかかる時やつながらない時は、整えずに入れます。整えの質は、そのモデルによって変わります。作者は勧めていません。使う前に説明書の「メモリの使用量と、減らす方法」を読んでください。"
        switch ModelServer.reach(url) {
        case .mac:
            return "話した文章を、この Mac の中の \(name) へ送って整えます（Mac の外へは出ません）。\(common)"
        case .outside:
            return "話した文章が、話すたびにすべて、Mac の外の \(host) へ送られます。音声は送りません。\(common)"
        }
    }

    /// 外部の LLM を整えに選ぶ前の確かめ（勧めない設定なので、選ぶ時に必ず出す）
    @Published var confirmRemoteTier: String?

    func pickTier(_ value: String) {
        if value.hasPrefix("remote:"), value != llmTier {
            confirmRemoteTier = value
        } else {
            llmTier = value
        }
    }

    func hasTier(_ folder: String) -> Bool {
        FileManager.default.fileExists(atPath: files.root.appendingPathComponent("models/llm/\(folder)/config.json").path)
    }

    /// Command は使わない方針なので、選択肢に出さない
    static let keys = HotkeyKey.allCases.filter { $0 != .rightCommand }

    init(files: ConfigFiles) {
        self.files = files
        load()
        refreshMicrophones()
        Microphones.observe { [weak self] in self?.refreshMicrophones() }
        watcher = objectWillChange.debounce(for: .seconds(0.6), scheduler: RunLoop.main).sink { [weak self] in
            self?.saveIfChanged()
        }
    }

    /// ログイン時の自動起動は .app のときだけ選べる（ターミナルから動かしているときは登録する相手がない）
    static var canLaunchAtLogin: Bool { Bundle.main.bundlePath.hasSuffix(".app") }

    /// Mac 本体に聞いて、いまの登録の状態を写す。
    func refreshLaunchAtLogin() {
        guard SettingsModel.canLaunchAtLogin else { return }
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled || status == .requiresApproval
        if status == .requiresApproval {
            loginNote = "⚠️ システム設定の「ログイン項目」で \(AppInfo.name) がオフになっています。そちらでオンにしてください。"
        } else if loginNote.hasPrefix("⚠️ システム設定") {
            loginNote = ""
        }
    }

    /// 最初の起動のとき、1回だけ自動起動をオンにする（既定はオン）。
    /// 一度でも決まったら（ここで登録した、または利用者が切り替えた）、以後は勝手に戻さない。
    /// 0.20.1: 初めての起動で既定のオンにならないことがあった。
    /// ダウンロードのフォルダから開くと、macOS が別の場所に写して動かす（App Translocation）。その仮の場所を登録しても、
    /// 終わると消える場所なので効かないのに「決まった」の印だけ付いて、二度と試さなかった。
    /// → 仮の場所では登録しない。登録した後、本当にオン（.enabled か .requiresApproval）になった時だけ「決まった」にする
    static func enableLaunchAtLoginByDefault() {
        let key = "launchAtLoginDecided"
        guard canLaunchAtLogin, !UserDefaults.standard.bool(forKey: key) else { return }
        if Bundle.main.bundlePath.contains("/AppTranslocation/") {
            FileHandle.standardError.write(Data("ログイン時の自動起動: 仮の場所で動いているので、次の起動で登録します\n".utf8))
            return
        }
        let service = SMAppService.mainApp
        if service.status != .enabled && service.status != .requiresApproval {
            do {
                try service.register()
            } catch {
                // 登録できなかったら、次の起動でもう一度試す
                FileHandle.standardError.write(Data("ログイン時の自動起動を登録できません: \(error.localizedDescription)\n".utf8))
                return
            }
        }
        guard service.status == .enabled || service.status == .requiresApproval else {
            FileHandle.standardError.write(Data("ログイン時の自動起動: 登録の後もオンになっていません（状態 \(service.status.rawValue)）。次の起動でもう一度\n".utf8))
            return
        }
        UserDefaults.standard.set(true, forKey: key)
    }

    /// 取り除く時: ログイン項目から外す
    static func unregisterLoginItem() {
        guard canLaunchAtLogin else { return }
        try? SMAppService.mainApp.unregister()
    }

    func setLaunchAtLogin(_ on: Bool) {
        guard SettingsModel.canLaunchAtLogin else { return }
        UserDefaults.standard.set(true, forKey: "launchAtLoginDecided")
        loginNote = ""
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            loginNote = "⚠️ 切り替えられません: \(error.localizedDescription)"
        }
        refreshLaunchAtLogin()
    }

    func load() {
        refreshLaunchAtLogin()
        let defaults = UserDefaults.standard
        dictateKey = defaults.string(forKey: "dictateKey") ?? "rightOption"
        commandKey = defaults.string(forKey: "commandKey") ?? "none"
        holdMode = defaults.object(forKey: "holdMode") as? Bool ?? true
        dismissStyle = Popup.DismissStyle.current.rawValue
        llmTier = defaults.string(forKey: "llmTier") ?? "auto"
        vocab = files.loadVocab()
        (commands, keywords) = files.loadCommands()
        models = files.loadModels()
        saved = signature
        status = "変更は自動で保存されます"
    }

    /// 窓を開く時に読み直す。もう片方の窓（メインの窓と設定）で書きかけの変更があれば、先に保存してから
    func reloadKeepingEdits() {
        saveIfChanged()
        load()
        historyOn = History.enabled
        historyDays = History.days
        typeAnywayApps = Inserter.typeAnywayApps
    }

    /// 画面の語を読み直す（エンジンが裏で足していくので、画面を開くたびに呼ぶ）。
    func loadScreenWords() {
        (screenWords, blockedScreenWords, screenDays) = files.loadScreenWords()
    }

    /// この言葉が、もう語彙（単語帳）に入っているか。
    func inVocab(_ entry: ScreenWordEntry) -> Bool { vocab.contains { $0.text == entry.text } }

    /// 画面の語を、語彙（単語帳）にも入れる。語彙の言葉は、聞き取りの段階から効く。画面の語の一覧にも残す。
    /// 保存は、ほかの変更と同じく自動で行われる。
    func addScreenWordToVocab(_ entry: ScreenWordEntry) {
        guard !inVocab(entry) else { return }
        vocab.removeAll { $0.text.isEmpty && $0.readings.isEmpty }  // 書きかけの空の行は片づける
        // 読みの欄の「/」の後ろは、利用者の直しから覚えた「聞こえた形」。単語帳ではカンマで並べる
        vocab.append(VocabEntry(text: entry.text, readings: entry.reading.replacingOccurrences(of: "/", with: ",")))
    }

    /// 語を1つ消す。消した語は「!」付きで残し、次に画面に出ても使わない・覚え直さない。
    func removeScreenWord(_ entry: ScreenWordEntry) {
        let days = screenDays
        loadScreenWords()
        screenDays = days
        screenWords.removeAll { $0.text == entry.text }
        if !blockedScreenWords.contains(entry.text) { blockedScreenWords.append(entry.text) }
        writeScreenWords()
    }

    /// 保持の日数を変える。
    func setScreenDays(_ days: Int) {
        loadScreenWords()
        screenDays = days
        writeScreenWords()
    }

    /// 覚えた言葉をすべて消す: ファイルも、エンジンがメモリに持っている分も、消した語の印も。
    func forgetScreenWords() {
        let days = screenDays
        files.deleteScreenWords()
        onForgetScreenWords()
        screenWords = []
        blockedScreenWords = []
        if days != 0 { try? files.saveScreenWords([], blocked: [], days: days) }  // 保持の設定だけは残す
    }

    /// 画面の語を使う・使わない。使わなくするときは、覚えた言葉をすべて消す。
    func setScreenWordsOn(_ on: Bool) {
        screenWordsOn = on
        ScreenText.enabled = on
        if !on { forgetScreenWords() }
    }

    private func writeScreenWords() {
        do {
            try files.saveScreenWords(screenWords, blocked: blockedScreenWords, days: screenDays)
            onSave()  // エンジンに読み直させる
        } catch {
            status = "⚠️ 保存できません: \(error.localizedDescription)"
        }
    }

    var modelNames: [String] { models.map { ConfigFiles.modelName($0.name) }.filter { !$0.isEmpty } }

    /// 今の中身を1つの文字列にしたもの（変わったかどうかを見る）
    private var signature: String {
        let parts: [[String]] = [
            [dictateKey, commandKey, "\(holdMode)", dismissStyle, keywords, llmTier],
            vocab.flatMap { [$0.text, $0.readings] },
            commands.flatMap { [$0.trigger, $0.instruction, $0.model] },
            models.flatMap { [$0.name, $0.url, $0.model, $0.key] },
        ]
        return parts.map { $0.joined(separator: "\u{1}") }.joined(separator: "\u{2}")
    }

    /// 中身が変わっていたら保存して反映する（変わるたびに、少し待ってから呼ばれる）。
    func saveIfChanged() {
        let now = signature
        guard now != saved else { return }
        let names = modelNames
        if Set(names).count != names.count {
            status = "⚠️ LLM の名前が重なっています"
            return
        }
        let triggers = commands.map { $0.trigger.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if Set(triggers).count != triggers.count {
            status = "⚠️ 指示の名前が重なっています"
            return
        }
        // もう無いLLMを指している指示は、このMacの中のLLMに戻す
        for index in commands.indices where !commands[index].model.isEmpty && !names.contains(commands[index].model) {
            commands[index].model = ""
        }
        if commandKey == dictateKey { commandKey = "none" }
        // 整えに選んでいた外部の LLM が消えたら、おまかせに戻す
        if let name = remoteTierName, !names.contains(name) { llmTier = "auto" }
        let defaults = UserDefaults.standard
        defaults.set(dictateKey, forKey: "dictateKey")
        defaults.set(commandKey, forKey: "commandKey")
        defaults.set(holdMode, forKey: "holdMode")
        defaults.set(llmTier, forKey: "llmTier")
        if let style = Popup.DismissStyle(rawValue: dismissStyle) { Popup.DismissStyle.current = style }
        do {
            try files.save(vocab: vocab, commands: commands, keywords: keywords, models: models)
            saved = signature
            status = "変更は自動で保存されます"
            onSave()
        } catch {
            status = "⚠️ 保存できません: \(error.localizedDescription)"
        }
    }
}

/// 左の一覧の背景（macOS のサイドバーと同じ、後ろが少し透ける素材）。
struct SidebarBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// シートで編集中の下書き。
final class Draft<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}

/// 接続の確認の状態。
final class Probe: ObservableObject {
    @Published var found: [String] = []
    @Published var result = ""
    @Published var checking = false
}

/// 一覧を入れる、角の丸い箱。
struct ListBox<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 120, maxHeight: .infinity)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
    }
}

/// 一覧の下に置く「＋」。
struct AddButton: View {
    var title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) { Label(title, systemImage: "plus") }
            .buttonStyle(.borderless)
            .padding(.top, 2)
    }
}

struct CommandsTab: View {
    @ObservedObject var model: SettingsModel

    /// おすすめのうち、同じ名前がまだ無いもの
    private var missingRecommended: [CommandEntry] {
        let names = Set(model.commands.map { $0.trigger })
        return ConfigFiles.recommendedCommands().filter { !names.contains($0.trigger) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ListBox {
                List {
                    ForEach(model.commands) { command in
                        let number = (model.commands.firstIndex { $0.id == command.id } ?? 0) + 1
                        HStack(spacing: 12) {
                            Text(number <= 99 ? "\(number)" : "–")
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(command.trigger.isEmpty ? "（名前なし）" : command.trigger).fontWeight(.medium)
                                Text(command.instruction).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Label(command.model.isEmpty ? "このMac" : command.model, systemImage: command.model.isEmpty ? "bolt.fill" : "cpu")
                                .font(.caption).foregroundStyle(.secondary)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Capsule().fill(.quaternary))
                            Button("編集") { model.editingCommand = command }.controlSize(.small)
                        }
                        .padding(.vertical, 5)
                        .contextMenu {
                            Button("編集…") { model.editingCommand = command }
                            Button("上へ") { move(command.id, by: -1) }
                            Button("下へ") { move(command.id, by: 1) }
                            Divider()
                            Button("削除", role: .destructive) { model.commands.removeAll { $0.id == command.id } }
                        }
                    }
                    .onMove { model.commands.move(fromOffsets: $0, toOffset: $1) }
                }
            }
            HStack {
                AddButton(title: "指示を足す") { model.editingCommand = CommandEntry() }
                if !missingRecommended.isEmpty {
                    Button("おすすめの指示を足す（\(missingRecommended.count)個）") {
                        model.commands += missingRecommended
                    }
                    .help(missingRecommended.map(\.trigger).joined(separator: "、") + " を末尾に足します。今の指示は変えません")
                }
                Spacer()
                Text("ドラッグで並べ替え").font(.footnote).foregroundStyle(.tertiary)
            }
            Divider().padding(.vertical, 4)
            LabeledContent("声の合言葉") {
                TextField("", text: $model.keywords, prompt: Text("ここから指示,ここから支持"))
                    .textFieldStyle(.roundedBorder)
            }
            Text("話の途中でこの言葉を言うと、その後ろに言ったことを指示として使います。聞き違えられる書き方もカンマで並べます。空なら使いません。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 24).padding(.bottom, 20)
        .sheet(item: $model.editingCommand) { draft in
            CommandSheet(draft: draft, modelNames: model.modelNames, isNew: !model.commands.contains { $0.id == draft.id }) { result in
                if let result {
                    if let index = model.commands.firstIndex(where: { $0.id == result.id }) {
                        model.commands[index] = result
                    } else {
                        model.commands.append(result)
                    }
                } else {
                    model.commands.removeAll { $0.id == draft.id }
                }
            }
        }
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let index = model.commands.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard model.commands.indices.contains(target) else { return }
        model.commands.swapAt(index, target)
    }
}

/// 指示1つの編集。done には、完了なら中身、削除なら nil を渡す。
private struct CommandSheet: View {
    @StateObject private var box: Draft<CommandEntry>
    var modelNames: [String]
    var isNew: Bool
    var done: (CommandEntry?) -> Void

    init(draft: CommandEntry, modelNames: [String], isNew: Bool, done: @escaping (CommandEntry?) -> Void) {
        _box = StateObject(wrappedValue: Draft(draft))
        self.modelNames = modelNames
        self.isNew = isNew
        self.done = done
    }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "指示を足す" : "指示を編集").font(.headline)
            Form {
                TextField("名前", text: $box.value.trigger, prompt: Text("英語にして"))
                Picker("実行するLLM", selection: $box.value.model) {
                    Text("このMac の中（標準）").tag("")
                    ForEach(modelNames, id: \.self) { Text($0).tag($0) }
                }
                LabeledContent("指示の中身") {
                    TextEditor(text: $box.value.instruction)
                        .font(.body)
                        .frame(height: 120)
                        .padding(4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                }
            }
            Text("LLM にそのまま渡す文章です。例:「自然な英語に翻訳する」「入力を質問として読み、簡潔に答える」")
                .font(.footnote).foregroundStyle(.secondary)
            HStack {
                if !isNew {
                    Button("削除", role: .destructive) {
                        done(nil)
                        dismiss()
                    }
                }
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("完了") {
                    done(box.value)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(box.value.trigger.trimmingCharacters(in: .whitespaces).isEmpty
                    || box.value.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

struct ModelsTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ListBox {
                List {
                    if model.models.isEmpty {
                        Text("まだありません。手元で動かしている LLM サーバーなどを足すと、「指示」と、整えのモデル（非推奨）で選べるようになります。")
                            .font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
                    }
                    ForEach(model.models) { entry in
                        let reach = ModelServer.reach(entry.url)
                        let inside = reach == .mac
                        HStack(spacing: 12) {
                            Image(systemName: reach == .mac ? "desktopcomputer" : "globe")
                                .font(.system(size: 15)).foregroundStyle(inside ? Color.secondary : Color.orange)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name).fontWeight(.medium)
                                Text("\(entry.model)　·　\(entry.url)" + (ModelServer.isClaude(entry.url) ? "　·　Claude API の形式で送る" : ""))
                                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            if model.remoteTierName == ConfigFiles.modelName(entry.name) {
                                Text("整えに使用中").font(.caption).foregroundStyle(.orange)
                            }
                            if !inside {
                                Text("文字が外へ出ます").font(.caption).foregroundStyle(.orange)
                            }
                            Button("編集") { model.editingModel = entry }.controlSize(.small)
                        }
                        .padding(.vertical, 5)
                        .contextMenu {
                            Button("編集…") { model.editingModel = entry }
                            Divider()
                            Button("削除", role: .destructive) { model.models.removeAll { $0.id == entry.id } }
                        }
                    }
                }
            }
            AddButton(title: "LLM を足す") { model.editingModel = ModelEntry() }
        }
        .padding(.horizontal, 24).padding(.bottom, 20)
        .sheet(item: $model.editingModel) { draft in
            ModelSheet(draft: draft, isNew: !model.models.contains { $0.id == draft.id }) { result in
                guard var result else {
                    model.models.removeAll { $0.id == draft.id }
                    return
                }
                result.name = ConfigFiles.modelName(result.name)
                if let index = model.models.firstIndex(where: { $0.id == result.id }) {
                    // 名前を変えたら、その名前を使っている指示も付け替える
                    let old = ConfigFiles.modelName(model.models[index].name)
                    if old != result.name {
                        for i in model.commands.indices where model.commands[i].model == old { model.commands[i].model = result.name }
                        if model.remoteTierName == old { model.llmTier = "remote:" + result.name }
                    }
                    model.models[index] = result
                } else {
                    model.models.append(result)
                }
            }
        }
    }

}

private struct ModelSheet: View {
    @StateObject private var box: Draft<ModelEntry>
    @StateObject private var probe = Probe()
    var isNew: Bool
    var done: (ModelEntry?) -> Void

    init(draft: ModelEntry, isNew: Bool, done: @escaping (ModelEntry?) -> Void) {
        _box = StateObject(wrappedValue: Draft(draft))
        self.isNew = isNew
        self.done = done
    }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "LLM を足す" : "LLM を編集").font(.headline)
            Form {
                TextField("名前", text: $box.value.name, prompt: Text("lm（好きな呼び名）"))
                TextField("URL", text: $box.value.url, prompt: Text("http://127.0.0.1:1234/v1"))
                LabeledContent("モデル") {
                    HStack {
                        TextField("", text: $box.value.model, prompt: Text("モデル名")).labelsHidden()
                        if !probe.found.isEmpty {
                            Menu("選ぶ") {
                                ForEach(probe.found, id: \.self) { id in Button(id) { box.value.model = id } }
                            }
                            .fixedSize()
                        }
                    }
                }
                SecureField("APIキー", text: $box.value.key, prompt: Text("要らなければ空のまま"))
                TextField("足す項目（上級者向け）", text: $box.value.extra,
                          prompt: Text("{\"chat_template_kwargs\": {\"thinking\": false}}"))
                    .font(.system(.body, design: .monospaced))
            }
            if !ConfigFiles.extraIsValid(box.value.extra) {
                Label("「足す項目」は JSON の { … } で書いてください。", systemImage: "xmark.octagon.fill")
                    .font(.footnote.weight(.medium)).foregroundStyle(.red)
            } else {
                Text("頼みに、そのまま足して送る項目です（JSON）。サーバーとモデルによって使える項目が違います（説明書の「外部の LLM」）。受け付けないサーバーには、付けずに頼み直します。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button("つながるか確かめる") { check() }
                    .disabled(box.value.url.trimmingCharacters(in: .whitespaces).isEmpty || probe.checking)
                if probe.checking { ProgressView().controlSize(.small) }
                Text(probe.result).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            if !box.value.url.isEmpty, ModelServer.reach(box.value.url) == .outside,
                box.value.url.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("http://") {
                Label(ModelServer.plainRefused, systemImage: "xmark.octagon.fill")
                    .font(.footnote.weight(.medium)).foregroundStyle(.red)
            } else if !box.value.url.isEmpty, ModelServer.reach(box.value.url) == .outside {
                Label("この URL は Mac の外です。この LLM を使う指示（と、整えに選んだ時は話した文章すべて）が、外へ送られます。注意してください。",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.medium)).foregroundStyle(.red)
            } else {
                Text("APIキーはファイルには書かず、Mac のキーチェーンに保存します。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                if !isNew {
                    Button("削除", role: .destructive) {
                        done(nil)
                        dismiss()
                    }
                }
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("完了") {
                    done(box.value)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(ConfigFiles.modelName(box.value.name).isEmpty
                    || box.value.url.trimmingCharacters(in: .whitespaces).isEmpty
                    || (ModelServer.reach(box.value.url) == .outside
                        && box.value.url.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("http://"))
                    || box.value.model.trimmingCharacters(in: .whitespaces).isEmpty
                    || !ConfigFiles.extraIsValid(box.value.extra))
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func check() {
        probe.checking = true
        probe.result = ""
        let (url, key) = (box.value.url, box.value.key)
        Task { @MainActor in
            switch await ModelServer.listModels(url: url, key: key) {
            case .success(let list):
                probe.found = list
                probe.result = "✓ つながりました（モデル \(list.count) 個）"
                if box.value.model.isEmpty, let first = list.first { box.value.model = first }
            case .failure(let error):
                probe.result = "⚠️ " + error.message
            }
            probe.checking = false
        }
    }
}

struct VocabTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ListBox {
                List {
                    HStack {
                        Text("書き方").frame(maxWidth: .infinity, alignment: .leading)
                        Text("読みと、聞き違えられた書き方（カンマ区切り）").frame(maxWidth: .infinity, alignment: .leading)
                        Spacer().frame(width: 52)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if model.vocab.isEmpty {
                        Text("まだありません。").font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
                    }
                    ForEach($model.vocab) { $entry in
                        VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField("", text: $entry.text, prompt: Text("Haas")).textFieldStyle(.plain)
                                .frame(maxWidth: .infinity)
                            TextField("", text: $entry.readings, prompt: Text("ハース")).textFieldStyle(.plain)
                                .frame(maxWidth: .infinity)
                            Button {
                                model.hear(entry)
                            } label: {
                                Image(systemName: model.hearing == entry.id ? "waveform" : "mic")
                                    .foregroundStyle(model.hearing == entry.id ? Color.red : Color.secondary)
                            }
                            .buttonStyle(.borderless).frame(width: 22)
                            .disabled(model.hearing != nil || entry.text.trimmingCharacters(in: .whitespaces).isEmpty)
                            .help("この語を言ってみて、どう聞き取られるかを確かめる")
                            Button {
                                model.vocab.removeAll { $0.id == entry.id }
                            } label: {
                                Image(systemName: "minus.circle").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless).frame(width: 22)
                        }
                        if model.hearing == entry.id {
                            Text("聞いています… この語を言ってください（\(Int(SettingsModel.hearSeconds))秒）")
                                .font(.footnote).foregroundStyle(.red)
                        } else if let heard = model.heard, heard.id == entry.id {
                            HeardRow(model: model, entry: entry, plain: heard.plain, fixed: heard.text)
                        }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            AddButton(title: "単語帳へ追加") { model.vocab.append(VocabEntry()) }
        }
        .padding(.horizontal, 24).padding(.bottom, 20)
    }
}

/// 開発者向け: 録音と認識結果の保存。
/// 画面の文脈で覚えた言葉の一覧（見て、消せる）。メインの窓の「単語帳」に置く。オン・オフは設定の「文章の整え」、保持の日数は「データと診断」
struct ScreenWordsTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ListBox {
                List {
                    HStack {
                        Text("覚えた言葉").frame(maxWidth: .infinity, alignment: .leading)
                        Text("読み").frame(maxWidth: .infinity, alignment: .leading)
                        Text("最後に使った日").frame(width: 100, alignment: .leading)
                        Spacer().frame(width: 52)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if model.screenWords.isEmpty {
                        Text("まだありません。画面に出ている名前や用語を話すと、ここに貯まります。")
                            .font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
                    }
                    ForEach(model.screenWords) { entry in
                        HStack {
                            Text(entry.text).frame(maxWidth: .infinity, alignment: .leading)
                            Text(entry.reading).frame(maxWidth: .infinity, alignment: .leading)
                            Text(entry.day).foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
                            if model.inVocab(entry) {
                                Image(systemName: "character.book.closed.fill").foregroundStyle(.tertiary).frame(width: 22)
                                    .help("単語帳に入っています")
                            } else {
                                Button {
                                    model.addScreenWordToVocab(entry)
                                } label: {
                                    Image(systemName: "character.book.closed").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless).frame(width: 22)
                                .help("単語帳に入れる（聞き取りの段階から、この言葉が出やすくなります）")
                            }
                            Button {
                                model.removeScreenWord(entry)
                            } label: {
                                Image(systemName: "minus.circle").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless).frame(width: 22)
                            .help("この言葉を消す（次に画面に出ても、使わない・覚え直さない）")
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            Text("ここにあるのは、KoeSama が自動で覚えた言葉です（画面に出ていて、あなたが実際に話した言葉と、入力の後にあなたが直した言葉）。Mac の外へは送信していません。覚えた言葉は、画面に出ていない時にも、聞き違いを直すのに使います。漢字の言葉は、文脈に合う時だけ使います。本の印を押して自分の単語帳に登録しておくと、音声入力の精度が上がる場合があります。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 24).padding(.bottom, 20)
        .onAppear { model.loadScreenWords() }
    }
}

/// 「言ってみる」の結果の1行。
private struct HeardRow: View {
    @ObservedObject var model: SettingsModel
    let entry: VocabEntry
    let plain: String  // 語彙なしで認識した文字
    let fixed: String  // いまの語彙で直した後

    var body: some View {
        let word = entry.text.trimmingCharacters(in: .whitespaces)
        HStack(spacing: 8) {
            if plain.isEmpty {
                Text("聞き取れませんでした。もう一度試してください。").foregroundStyle(.secondary)
            } else if fixed.contains(word) {
                Label(plain.contains(word) ? "正しく出ます" : "「\(plain)」と聞こえましたが、登録のおかげで「\(word)」になります",
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Text("「\(plain)」と聞こえました").foregroundStyle(.secondary)
                Button("この形を足す") { model.addHeard(to: entry.id) }.controlSize(.small)
            }
            Spacer()
        }
        .font(.footnote)
    }
}

/// 設定画面のウィンドウ。メニューバーだけのアプリなので、開くときに前へ出す。
/// マイクとアクセシビリティの許可の状態。1秒ごとに見直す。
final class AccessState: ObservableObject {
    @Published var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published var accessibility = AXIsProcessTrusted()
    private let startedTrusted = AXIsProcessTrusted()
    private var timer: Timer?
    private var askedAccessibility = false

    /// 起動した後でアクセシビリティが許可された: キーの見張りを始め直すために、起動し直しが要る
    var needsRelaunch: Bool {
        (accessibility && !startedTrusted) || ProcessInfo.processInfo.environment["HAAS2ME_SHOW_RELAUNCH"] != nil
    }

    func watch() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    func stop() { timer?.invalidate() }

    private func refresh() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let trusted = AXIsProcessTrusted()
        if mic != microphone { microphone = mic }
        if trusted != accessibility { accessibility = trusted }
    }

    func askMicrophone() {
        if microphone == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }  // Mac の確認の窓が出る
        } else {
            open("Privacy_Microphone")
        }
    }

    func askAccessibility() {
        // 1回目: Mac の確認の窓を出す（これで一覧にこのアプリが載り、窓の中のボタンでシステム設定が開く）。
        // 窓は起動ごとに1回しか出ないので、2回目からはシステム設定を直接開く。両方いっぺんには出さない
        if !askedAccessibility {
            askedAccessibility = true
            _ = Inserter.isTrusted(prompt: true)
        } else {
            open("Privacy_Accessibility")
        }
    }

    private func open(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// アプリを起動し直す（.app のときだけ）。
    static var canRelaunch: Bool { Bundle.main.bundlePath.hasSuffix(".app") }
    func relaunch() { Self.relaunchApp() }

    /// いまのアプリが終わるのを待ってから、同じアプリを開き直す（終わる前に開くと、前に出るだけで起動し直されない）。
    /// 0.18.4: 終わった直後は、macOS がまだ「動いている」と覚えていて、`open` が新しく起動せずに居ない方を前に出そうとして
    /// 失敗していた（ログに `_LSOpenURLsWithCompletionHandler() failed with error -600`）。少し待ってから `open -n`（必ず新しく起動）。
    /// ダウンロードのフォルダから開いた時は、macOS が別の場所に写して動かすので（App Translocation）、その場所が消えていれば識別子で開く
    static func relaunchApp() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [
            "-c",
            "i=0; while kill -0 \"$1\" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done; sleep 0.8; "
                + "/usr/bin/open -n \"$0\" || /usr/bin/open -n -b \"$2\"",
            Bundle.main.bundlePath, "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundleIdentifier ?? "com.exhiro.koesama",
        ]
        try? task.run()
        NSApp.terminate(nil)
    }
}

struct AccessTab: View {
    @StateObject private var state = AccessState()
    /// 前に足す節（設定の「一般」では、起動の節）
    private let leading: AnyView?

    init(leading: AnyView? = nil) { self.leading = leading }

    var body: some View {
        Form {
            if let leading { leading }
            if state.needsRelaunch {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.clockwise.circle.fill").foregroundStyle(.orange).font(.title2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("アプリを起動し直してください").fontWeight(.semibold)
                            Text(AccessState.canRelaunch
                                ? "アクセシビリティが許可されました。起動し直すと、キーで音声入力を始められるようになります。"
                                : "アクセシビリティが許可されました。アプリを終了して、もう一度起動してください。")
                                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if AccessState.canRelaunch {
                            Button("起動し直す") { state.relaunch() }.buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            Section {
                row(title: "マイク（必須）", detail: "話した言葉を聞き取るために使います。音声はこの Mac の外へ送りません。",
                    granted: state.microphone == .authorized,
                    button: state.microphone == .notDetermined ? "許可する" : "設定を開く") { state.askMicrophone() }
                row(title: "アクセシビリティ（必須）", detail: "キーを押したことを知るためと、認識した文字を入力欄に入れるために使います。",
                    granted: state.accessibility, button: "設定を開く") { state.askAccessibility() }
            } footer: {
                HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("ボタンを押すと Mac の確認の窓が出ます。アクセシビリティは、その窓の「システム設定を開く」から進み、一覧の \(AppInfo.name) のスイッチを入れてください。")
                        .foregroundStyle(.secondary)
                    if !state.accessibility {
                        Text("スイッチを入れてもここが「許可済み」に変わらないときは、アプリを作り直す前の古い登録が残っています。システム設定の一覧で \(AppInfo.name) を選び、「−」で消してから、「設定を開く」をもう一度押して入れ直してください。")
                            .foregroundStyle(.orange)
                    }
                    Text("マイクは、許可するとすぐ使えます。アクセシビリティは、許可した後にアプリを起動し直す必要があります。")
                        .foregroundStyle(.secondary)
                }
                // footer の文の行が中央・右に寄らないように、横並びで左に詰める（0.12.2）
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                }
                .font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .multilineTextAlignment(.leading)
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .padding(.horizontal, 4)
        .onAppear { state.watch() }
        .onDisappear { state.stop() }
    }

    private func row(title: String, detail: String, granted: Bool, button: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? Color.green : Color.orange).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted {
                Text("許可済み").font(.footnote).foregroundStyle(.secondary)
            } else {
                Button(button, action: action)
            }
        }
        .padding(.vertical, 2)
    }
}

/// 使っているモデルとソフトウェアの出どころとライセンス。
struct AboutTab: View {
    private struct Item: Identifiable {
        let name: String, role: String, by: String, license: String, url: String
        var id: String { name }
    }

    private let models = [
        Item(name: "Haas-ja-v1.0", role: "音声認識", by: "Third Intelligence", license: "Apache-2.0",
             url: "https://huggingface.co/third-intelligence/Haas-ja-v1.0"),
        Item(name: "Parakeet TDT 0.6B v2", role: "音声認識（英語）", by: "NVIDIA", license: "CC-BY-4.0",
             url: "https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2"),
        Item(name: "parakeet-mlx", role: "英語の音声認識を動かす", by: "Senstella", license: "Apache-2.0",
             url: "https://github.com/senstella/parakeet-mlx"),
        Item(name: "SudachiPy / SudachiDict (full)", role: "言葉の読みを調べる辞書", by: "Works Applications", license: "Apache-2.0",
             url: "https://github.com/WorksApplications/SudachiDict"),
        Item(name: "Gemma 4（E2B / E4B / 12B）", role: "整えと翻訳", by: "Google", license: "Apache-2.0",
             url: "https://huggingface.co/google/gemma-4-E4B-it"),
        Item(name: "Silero VAD v6.3", role: "声かどうかの判定（重みを同梱）", by: "Silero Team", license: "MIT",
             url: "https://github.com/snakers4/silero-vad"),
    ]
    private let software = [
        Item(name: "Klee One", role: "アイコンと印の「声さま」の書体（同梱）", by: "Fontworks", license: "SIL OFL 1.1",
             url: "https://github.com/fontworks-fonts/Klee"),
        Item(name: "MLX / mlx-lm", role: "モデルを動かす土台", by: "Apple", license: "MIT",
             url: "https://github.com/ml-explore/mlx"),
        Item(name: "haas-ja-local", role: "音声認識の実行と変換", by: "basyauma-tech", license: "Apache-2.0",
             url: "https://github.com/basyauma-tech/haas-ja-local"),
        Item(name: "Haas-ASR", role: "単語帳と区切りの処理の一部", by: "Third Intelligence", license: "Apache-2.0",
             url: "https://github.com/third-intelligence/Haas-ASR"),
    ]

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(AppInfo.name).font(.title2.weight(.semibold))
                        Text(AppInfo.versionLabel).foregroundStyle(.secondary)
                        if let build = AppInfo.build {
                            Text("ビルド \(build)").font(.footnote.monospaced()).foregroundStyle(.tertiary)
                        }
                    }
                    .textSelection(.enabled)
                    Spacer()
                }
                .padding(.vertical, 4)
            }
            Section("モデル") { ForEach(models) { row($0) } }
            Section {
                ForEach(software) { row($0) }
            } header: {
                Text("ソフトウェア")
            } footer: {
                Text("モデルはどれもこのMacの中で動き、音声は外へ送りません。モデルは元の重みを MLX 形式に変換し、軽くするために圧縮したものです。")
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .padding(.horizontal, 4)
    }

    private func row(_ item: Item) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                Text("\(item.role) · \(item.by)").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            Text(item.license).font(.footnote.monospaced()).foregroundStyle(.secondary)
            if let url = URL(string: item.url) {
                Link(destination: url) { Image(systemName: "arrow.up.right").font(.footnote) }
                    .foregroundStyle(.tertiary).help(item.url)
            }
        }
    }
}

final class SettingsWindow {
    private var window: NSWindow?
    let model: SettingsModel

    init(files: ConfigFiles, onSave: @escaping () -> Void, onPreview: @escaping (Popup.DismissStyle) -> Void) {
        model = SettingsModel(files: files)
        model.onSave = onSave
        model.onPreview = onPreview
    }

    var isVisible: Bool { window?.isVisible == true }

    func show(category: SettingsCategory? = nil) {
        if let category { model.category = category; model.query = "" }
        if window == nil {
            let created = NSWindow(contentViewController: settingsHost(model))
            created.title = "\(AppInfo.name) の設定"
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            created.titlebarAppearsTransparent = true
            created.titleVisibility = .hidden
            created.setContentSize(NSSize(width: 760, height: 560))
            created.isReleasedWhenClosed = false
            created.center()
            window = created
        }
        if window?.isVisible != true { model.reloadKeepingEdits() }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// 文字の欄で ⌘C / ⌘V などが効くよう、アプリのメニューを用意する（メニューバー常駐のアプリには無いため）。
    static func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu()
        appItem.submenu?.addItem(withTitle: "\(AppInfo.name) を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "編集")
        edit.addItem(withTitle: "取り消す", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "やり直す", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "ウインドウ")
        windowMenu.addItem(withTitle: "閉じる", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.mainMenu = main
    }
}

/// 設定画面を載せる入れ物。ウィンドウの大きさは中身に合わせず、中身をウィンドウに合わせる
/// （合わせさせると、一覧が欲しがる高さでウィンドウからはみ出す）。
func settingsHost(_ model: SettingsModel) -> NSViewController {
    let host = NSHostingController(rootView: SettingsView(model: model))
    host.sizingOptions = []
    return host
}

/// 見た目の確認用: 設定画面を実際に1秒ほど出して（前面には出さない）、その絵を画像にする。
func renderSettingsCheck(root: String, out: String, tab: String) -> Bool {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let model = SettingsModel(files: ConfigFiles(root: URL(fileURLWithPath: root)))
    model.category = SettingsCategory(rawValue: tab) ?? .general
    if tab == "commands" { model.category = .polish; model.polishTab = 1 }
    if let query = ProcessInfo.processInfo.environment["SEARCH"] { model.query = query }
    let window = NSWindow(contentViewController: settingsHost(model))
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.setContentSize(NSSize(width: 760, height: 560))
    window.center()
    window.orderFrontRegardless()
    print(window.windowNumber, window.frame, window.contentView?.frame ?? .zero)
    fflush(stdout)
    RunLoop.main.run(until: Date().addingTimeInterval(ProcessInfo.processInfo.environment["HOLD"] == nil ? 1.2 : 4))
    // 自分のウィンドウを、画面に出ているとおりに写す
    guard
        let image = CGWindowListCreateImage(
            .null, .optionIncludingWindow, CGWindowID(window.windowNumber), [.boundsIgnoreFraming, .bestResolution])
    else { return false }
    window.orderOut(nil)
    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
    return (try? png.write(to: URL(fileURLWithPath: out))) != nil
}
