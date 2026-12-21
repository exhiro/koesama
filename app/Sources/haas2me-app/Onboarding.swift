import AVFoundation
import AppKit
import SwiftUI

/// 初めての起動の案内（ウィザード）。ようこそ → 許可（マイクとアクセシビリティ）→ モデル（音声認識と整え）→ 話してみる（キーと試し）→ 使い方。
/// 0.15.0 で8段から5段にまとめた
/// - アクセシビリティは、許可した後にアプリを起動し直す必要がある。どこまで進んだかを覚えておき、起動し直したら続きから出す
/// - 窓を閉じただけなら、次の起動で続きから出す。最後まで進んだ時は、もう出さない
///   （0.15.0 で「あとで設定する」をやめた: 何も考えずに押すと、許可もモデルも無いまま終わるため）
///   （メニューの「はじめての案内…」からいつでも開ける）
final class OnboardingModel: ObservableObject {
    enum Step: Int, CaseIterable {
        case welcome, permissions, models, practice, done  // モデルの取得は、起動し直し（アクセシビリティ）の後: 取得の途中で止めないため

        var title: String {
            switch self {
            case .welcome: return "ようこそ"
            case .permissions: return "許可"
            case .models: return "モデル"
            case .practice: return "話してみる"
            case .done: return "使い方"
            }
        }

        /// 0.14 までの8段の番号から（途中で閉じた人の続き）
        static func fromOld(_ old: Int) -> Step {
            [0: .welcome, 1: .permissions, 2: .permissions, 3: .models, 4: .practice, 5: .practice, 6: .models, 7: .done][old] ?? .welcome
        }
    }

    static let doneKey = "onboardingDone"
    static let stepKey = "onboardingStep2"
    static let oldStepKey = "onboardingStep"

    /// 案内を進めたことがある（段の値が書かれている）
    static var started: Bool {
        UserDefaults.standard.object(forKey: stepKey) != nil || UserDefaults.standard.object(forKey: oldStepKey) != nil
    }

    static var isDone: Bool {
        get { UserDefaults.standard.bool(forKey: doneKey) }
        set { UserDefaults.standard.set(newValue, forKey: doneKey) }
    }

    @Published var step: Step {
        didSet { if persists { UserDefaults.standard.set(step.rawValue, forKey: Self.stepKey) } }
    }
    /// 進んだ段を覚えておくか（見た目の確認用の絵を作る時は覚えない）
    var persists = true
    /// 認識エンジンの準備ができたか（試しに話す段で使う）
    @Published var engineReady = false {
        didSet {
            // 待っている札を見ていた時だけ、「準備ができました」を少し見せてから試しの欄に替える（0.18.0）
            // 整えのモデルを取得中なら、まだ祝わない（取得が終わってエンジンが読み直した時に祝う）
            guard engineReady, !oldValue, waitingShown, library?.isBusy == false else { return }
            celebrating = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in self?.celebrating = false }
        }
    }
    /// 準備ができた直後の「準備ができました」を見せている間
    @Published var celebrating = false
    /// 「話してみる」の段で、待っている札を出したか
    var waitingShown = false
    /// この案内を開いてから、音声入力のキーが押されたか
    @Published var keyPressed = false
    /// 試しに話した結果が入る欄
    @Published var practiceText = ""
    /// 試しに読む文（0.20.0）: 「ほかの文」で入れ替える。人の名前は使わない。整え（句読点、同じ読みの言葉）が効くのが分かる文
    static let samples = [
        "今日はいい天気ですね。午後から駅前のカフェで、打ち合わせがあります。",
        "来週の会議の資料を、金曜日までに送ってもらえますか。",
        "明日は朝から雨らしいので、傘を忘れないようにしましょう。",
        "週末は家族で公園に行って、お弁当を食べる予定です。",
    ]
    @Published var sampleIndex = 0
    @Published var pickedTier = SettingsModel.autoTier

    let settings: SettingsModel
    let access = AccessState()
    var library: ModelLibrary? { settings.library }
    var onClose: () -> Void = {}
    /// 最後の「使い始める」の後（2.0.0b10）
    var onFinished: () -> Void = {}

    init(settings: SettingsModel) {
        self.settings = settings
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.stepKey) != nil {
            step = Step(rawValue: defaults.integer(forKey: Self.stepKey)) ?? .welcome
        } else {
            step = Step.fromOld(defaults.integer(forKey: Self.oldStepKey))
        }
    }

    var keyTitle: String { HotkeyKey(rawValue: settings.dictateKey)?.title ?? "右Option" }

    func next() {
        guard let following = Step(rawValue: step.rawValue + 1) else { return finish() }
        step = following
    }

    func back() {
        if let previous = Step(rawValue: step.rawValue - 1) { step = previous }
    }

    /// 最後まで進んだ: もう自動では出さない
    func finish() {
        Self.isDone = true
        UserDefaults.standard.set(true, forKey: ModelLibrary.guideKey)  // モデルの画面の案内も出さない
        UserDefaults.standard.set(Step.welcome.rawValue, forKey: Self.stepKey)
        onClose()
        onFinished()
    }

    /// アクセシビリティを許可した後: 続き（音声認識のモデルの段）から出るようにして、起動し直す
    func relaunchAndContinue() {
        UserDefaults.standard.set(Step.models.rawValue, forKey: Self.stepKey)
        AccessState.relaunchApp()
    }

    var pickedSpec: ModelSpec? { ModelCatalog.downloadable.first { $0.tier == pickedTier } }

    func download() {
        guard let library, let spec = pickedSpec else { return }
        // おすすめ以外を選んだ時は、それを使うように設定する（おまかせのままだと、メモリで決まる段を探す）
        settings.llmTier = pickedTier == SettingsModel.autoTier ? "auto" : pickedTier
        library.download(spec)
    }

    /// まとめて取得: 音声認識と、選んだ整えのモデルを同時に取り始める（0.18.2。前は音声認識の後に続けて）
    func downloadAll() {
        guard let library, !library.isBusy else { return }
        if !library.hasJapanese { library.download(ModelCatalog.japanese) }
        if let spec = pickedSpec, !library.isInstalled(spec) { download() }
    }
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject var access: AccessState
    @ObservedObject var settings: SettingsModel

    init(model: OnboardingModel) {
        self.model = model
        access = model.access
        settings = model.settings
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.step == .welcome {
                // 最初の段は、色の付いた大きな札で迎える（0.12.1）
                welcome.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                progress.padding(.top, 34).padding(.horizontal, 32)
                content
                    .padding(.horizontal, 40).padding(.top, 22)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            Divider()
            footer.padding(.horizontal, 24).padding(.vertical, 14)
        }
        .frame(width: 620, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { access.watch() }
        .onDisappear { access.stop() }
    }

    // MARK: 進み具合

    private var progress: some View {
        // 棒の高さをそろえる（名前が2行になっても、棒は同じ高さ）
        HStack(alignment: .top, spacing: 6) {
            ForEach(OnboardingModel.Step.allCases, id: \.rawValue) { step in
                VStack(spacing: 5) {
                    Capsule()
                        .fill(step.rawValue <= model.step.rawValue ? AnyShapeStyle(DashColor.hero) : AnyShapeStyle(Color.secondary.opacity(0.25)))
                        .frame(height: 4)
                    Text(step.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(step == model.step ? .primary : .secondary)
                }
            }
        }
    }

    // MARK: 中身

    @ViewBuilder private var content: some View {
        switch model.step {
        case .welcome: welcome
        case .permissions: permissions
        case .models: models
        case .practice: practice
        case .done: done
        }
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            WelcomeHero()
                .frame(height: 290)
                .clipped()
                .ignoresSafeArea()
            HStack(alignment: .top, spacing: 12) {
                feature("lock.shield.fill", DashColor.green, "この Mac の中だけ", "音声も文字も、Mac の外へ送りません。利用状況の報告も送りません。")
                feature("keyboard.fill", DashColor.indigo, "押している間だけ", "ふだんは聞いていません。キーを押した時だけマイクを使います。")
                feature("checklist", DashColor.orange, "3つの段で準備", "許可、モデルの取得、試しに話す。取得は回線によって数分〜十数分。")
            }
            .padding(.horizontal, 24).padding(.top, -34)
            Spacer(minLength: 0)
        }
    }

    private func feature(_ symbol: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(color.gradient))
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(CardBackground())
    }

    // MARK: 許可（マイクとアクセシビリティを1段に）

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("2つの許可をお願いします", "どちらも、この Mac の中だけで使います。音声も文字も外へ送りません。")
            permissionCard(
                symbol: "mic.fill", color: DashColor.orange, title: "マイク",
                detail: "話した言葉を聞き取るため。キーを押している間だけ使います。",
                granted: access.microphone == .authorized,
                action: access.microphone == .notDetermined ? "許可する" : "システム設定を開く"
            ) { access.askMicrophone() }
            permissionCard(
                symbol: "hand.raised.fill", color: DashColor.teal, title: "アクセシビリティ",
                detail: "キーに気づくためと、文字を入力欄に入れるため。それ以外の操作はしません。",
                granted: access.accessibility,
                action: "システム設定を開く",
                enabled: access.microphone == .authorized || access.microphone == .denied || access.microphone == .restricted
            ) { access.askAccessibility() }
            if access.accessibility && access.needsRelaunch {
                HStack(spacing: 12) {
                    Text("最後に、アプリを起動し直します。続きはそのまま出ます。")
                    Spacer()
                    if AccessState.canRelaunch {
                        Button("起動し直して続ける") { model.relaunchAndContinue() }
                            .buttonStyle(GlowButtonStyle(invite: true))
                    }
                }
                if !AccessState.canRelaunch {
                    note("アプリを終了して、もう一度起動してください（ターミナルから動かしています）。")
                }
            } else if access.microphone == .denied || access.microphone == .restricted {
                note("マイクは前に「許可しない」を選んでいます。システム設定の「プライバシーとセキュリティ」→「マイク」で、\(AppInfo.name) のスイッチを入れてください。")
            } else if !access.accessibility {
                note("アクセシビリティ: 一覧の \(AppInfo.name) のスイッチを入れると、ここが自動で「許可済み」に変わります。一覧に無い時はもう一度ボタンを。変わらない時は、一覧の \(AppInfo.name) を「−」で消して入れ直してください。")
            }
        }
    }

    private func permissionCard(symbol: String, color: Color, title: String, detail: String, granted: Bool, action: String,
                                enabled: Bool = true, perform: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(color.gradient))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if granted {
                Label("許可済み", systemImage: "checkmark.circle.fill").foregroundStyle(.green).fontWeight(.medium)
            } else {
                // まだの方だけを光らせる（上から順に1つずつ）
                Button(action, action: perform).buttonStyle(GlowButtonStyle(invite: enabled, arrow: false)).disabled(!enabled)
            }
        }
        .padding(14)
        .background(CardBackground())
    }

    // MARK: モデル（音声認識と整えを1段に）

    @ViewBuilder private var models: some View {
        if let library = model.library {
            ModelsStep(model: model, library: library)
        }
    }

    // MARK: 話してみる（キーと試しを1段に）

    /// 試しの欄の代わりに待っている札を出すか
    private func warming(_ library: ModelLibrary) -> Bool {
        // 0.18.0: 整えのモデル（Gemma）の取得も待つ（整え無しで試すと、句読点も直しも無く、本来の動きと違って見えるため）
        library.isBusy || (library.hasJapanese && !model.engineReady) || model.celebrating
    }

    private var practice: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(
                "試しに話してみましょう",
                settings.holdMode
                    ? "下の欄をクリックして、「\(model.keyTitle)」を押したまま下の文章を読み、離してください。"
                    : "下の欄をクリックして、「\(model.keyTitle)」を1回押し、下の文章を読んで、もう1回押してください。")
            HStack(spacing: 16) {
                Picker("キー", selection: $settings.dictateKey) {
                    ForEach(SettingsModel.keys, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                .frame(maxWidth: 230)
                Picker("録音", selection: $settings.holdMode) {
                    Text("押している間").tag(true)
                    Text("押して開始・押して終了").tag(false)
                }
                .frame(maxWidth: 270)
            }
            if let library = model.library, warming(library) {
                // 取得中・読み込み中・準備ができた直後は、試しの欄の代わりに待っている札（0.18.0）
                WarmUpCard(library: library, engineReady: model.engineReady)
                    .frame(height: 128)
                    .onAppear { model.waitingShown = true }
                    .transition(.opacity)
            } else {
                TextEditor(text: $model.practiceText)
                    .font(.title3)
                    .frame(height: 100)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3)))
                    .transition(.opacity)
                sampleCard
                    .transition(.opacity)
            }
            if !(model.library?.hasJapanese ?? true), model.library?.isBusy == false {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    Text("音声認識のモデルがまだありません。「戻る」で「モデル」の段に戻って取得してください")
                        .foregroundStyle(.secondary)
                }
            } else if model.engineReady, !model.celebrating, !model.practiceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                status(granted: true, waiting: "", done: "入りました。これで使えます")
            }
            if !access.accessibility || access.microphone != .authorized {
                note("⚠️ マイクかアクセシビリティが許可されていないので、まだ入りません。「戻る」で許可してください。")
            } else {
                note("Fn（地球儀）キーを選ぶ時は、システム設定の「キーボード」で「🌐キーを押して」を「何もしない」に。キーはあとから設定の「キー操作」でも変えられます。")
            }
        }
    }

    /// 試しに読む文の札（0.20.0）
    private var sampleCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("この文章を読んでみましょう", systemImage: "text.quote")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    model.sampleIndex = (model.sampleIndex + 1) % OnboardingModel.samples.count
                } label: {
                    Label("ほかの文", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Text(OnboardingModel.samples[model.sampleIndex])
                .font(.title2.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            if model.library?.hasAnyLLM ?? false {
                Text("句読点は読まなくて大丈夫。整えのモデルが入れます")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor.opacity(0.25)))
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("準備ができました", "メニューバーの \(AppInfo.name) のアイコンから、いつでも設定を開けます。")
            VStack(alignment: .leading, spacing: 10) {
                shortcut(model.keyTitle, settings.holdMode ? "押している間に話すと、離した時に入力されます" : "1回押して話し、もう1回押すと入力されます")
                shortcut("数字キー", "話しながら押すと、「英語にして」「丁寧にして」などの指示を実行します（設定の「指示」）")
                shortcut("E", "話し始める前に押すと、英語で聞きます")
                shortcut("Esc", "録音を取り消します")
            }
            Toggle("Mac にログインした時に、自動で起動する", isOn: Binding(
                get: { settings.launchAtLogin }, set: { settings.setLaunchAtLogin($0) }))
                .disabled(!SettingsModel.canLaunchAtLogin)
                // 0.20.1: 設定の写しは起動の早い時（自動起動の登録の前）に作られていて、オンにした後も「オフ」に見えていた。
                // この段を出す時に、もう一度登録を試し、Mac 本体に聞き直す
                .onAppear {
                    SettingsModel.enableLaunchAtLoginByDefault()
                    settings.refreshLaunchAtLogin()
                }
            note("名前や専門用語がうまく出ない時は、設定の「単語帳」に登録すると、聞き取りやすくなります。")
        }
    }

    // MARK: 下の段

    private var footer: some View {
        HStack {
            Spacer()
            if model.step != .welcome {
                Button("戻る") { model.back() }.controlSize(.large)
            }
            if stepComplete {
                Button(nextTitle) { model.next() }
                    .buttonStyle(GlowButtonStyle(invite: model.step == .welcome || model.step == .done))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canGoNext)
            } else {
                // まだ済んでいない段: 光らせるのは中のボタン。先へ進むのは控えめな「あとで」
                Button(nextTitle) { model.next() }.controlSize(.large).disabled(!canGoNext)
            }
        }
    }

    private var nextTitle: String {
        switch model.step {
        case .welcome: return "始める"
        case .done: return "使い始める"
        case .practice where !stepComplete: return "飛ばす"
        default: return stepComplete ? "次へ" : "あとで"
        }
    }

    /// その段ですることが済んだか（取得中は、進んでも取得が続くので済んだ扱い）
    private var stepComplete: Bool {
        switch model.step {
        case .welcome, .done: return true
        case .permissions: return access.microphone == .authorized && access.accessibility
        case .models:
            guard let library = model.library else { return true }
            return library.isBusy || (library.hasJapanese && library.hasAnyLLM)
        case .practice: return !model.practiceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// アクセシビリティを許可した直後は、起動し直さないとキーが効かないので、先へ進ませない
    private var canGoNext: Bool { !(model.step == .permissions && access.needsRelaunch) }

    // MARK: 部品

    private func heading(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: stepIcon.0)
                .font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(stepIcon.1.gradient))
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title2.bold())
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 段ごとの印と色（見出しの左に出す）
    private var stepIcon: (String, Color) {
        switch model.step {
        case .welcome, .done: return ("sparkles", DashColor.indigo)
        case .permissions: return ("hand.raised.fill", DashColor.teal)
        case .models: return ("waveform", DashColor.pink)
        case .practice: return ("text.bubble.fill", DashColor.pink)
        }
    }

    private func point(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Color.accentColor).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func status(granted: Bool, waiting: String, done: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? Color.green : Color.orange).font(.title2)
            Text(granted ? done : waiting).fontWeight(.medium)
        }
    }

    private func numbered(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").font(.callout.bold().monospacedDigit()).frame(width: 20, height: 20)
                .background(Circle().fill(Color.secondary.opacity(0.15)))
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func shortcut(_ key: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(key).font(.callout.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.5)))
                .frame(minWidth: 90, alignment: .leading)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// モデルの段: 音声認識（必須）と整え（任意）を1つの画面で。「まとめて取得」で音声認識 → 整えの順に続けて取る
private struct ModelsStep: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject var library: ModelLibrary

    var body: some View {
        let speech = ModelCatalog.japanese
        let specs = ModelCatalog.downloadable.filter { $0.tier != nil }
        let llmMissing = model.pickedSpec.map { !library.isInstalled($0) } ?? false
        let total = (library.hasJapanese ? 0 : speech.size) + (llmMissing ? (model.pickedSpec?.size ?? 0) : 0)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "waveform")
                    .font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DashColor.pink.gradient))
                VStack(alignment: .leading, spacing: 6) {
                    Text("モデルを取得します").font(.title2.bold())
                    Text("どちらもこの Mac の中で動き、音声を外へ送りません。取得元: huggingface.co（決まった版を取り、SHA-256 で確かめて使います）")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            // 音声認識（必須）
            row(installed: library.hasJapanese, progress: library.active[speech.id]) {
                HStack(spacing: 6) {
                    Text("音声認識 Haas-ja").fontWeight(.medium)
                    tag("必須", .orange)
                }
                Text("\(ModelLibrary.text(speech.size)) · 話した日本語を文字に").font(.footnote).foregroundStyle(.secondary)
            }
            // 整え（任意。1つ選ぶ）
            Text("整えのモデル（任意・1つ選ぶ）: 句読点、誤変換の直し、「英語にして」などの指示").font(.callout).foregroundStyle(.secondary).padding(.top, 2)
            ForEach(specs) { spec in
                let picked = model.pickedTier == spec.tier
                Button {
                    if !library.isBusy { model.pickedTier = spec.tier ?? model.pickedTier }
                } label: {
                    row(installed: library.isInstalled(spec), progress: library.active[spec.id], picked: picked) {
                        HStack(spacing: 6) {
                            Image(systemName: picked ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(picked ? Color.accentColor : .secondary)
                            Text(spec.name).fontWeight(.medium)
                            if spec.tier == SettingsModel.autoTier { tag("この Mac におすすめ", .accentColor) }
                        }
                        Text("\(ModelLibrary.text(spec.size)) · 動かす時のメモリ \(spec.memory)").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            if library.isBusy {
                // 0.18.2: 取得を待つ間も、「話してみる」の段と同じ札（満ちる「声」、光る帯、入れ替わるひとこと）
                // 窓の高さに収まるよう、小さい形（字とモデルごとの行なし）。「やめる」も同じ行に
                // 「やめる」は控えめに: 札の右下に、枠なしの小さな字で
                WarmUpCard(library: library, engineReady: model.engineReady, compact: true)
                    .overlay(alignment: .bottomTrailing) {
                        Button("やめる") { library.cancel() }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.trailing, 14).padding(.bottom, 10)
                    }
            } else if total > 0 {
                HStack {
                    Spacer()
                    Button(library.hasJapanese ? "\(model.pickedSpec?.name ?? "") を取得する（\(ModelLibrary.text(total))）"
                                               : "まとめて取得する（\(ModelLibrary.text(total))）") { model.downloadAll() }
                        .buttonStyle(GlowButtonStyle(invite: true, arrow: false))
                }
            }
            if !library.message.isEmpty {
                Text(library.message).font(.footnote).fixedSize(horizontal: false, vertical: true)
            }
            Text("この Mac のメモリは \(ModelCatalog.memoryGB)GB。ネットにつながらない Mac では、モデルを手で置けます（使い方の「モデルを手で置く」）。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Capsule().fill(color))
    }

    private func row<Label: View>(installed: Bool, progress: Double?, picked: Bool = false, @ViewBuilder label: () -> Label) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) { label() }
            Spacer()
            if installed {
                SwiftUI.Label("取得済み", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green)
            } else if let progress {
                // 0.18.2: 同時に取得するので、行ごとに割合を出す
                HStack(spacing: 6) {
                    ProgressView(value: progress).frame(width: 70)
                    Text("\(Int(progress * 100))%").font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).stroke(picked ? Color.accentColor : Color.secondary.opacity(0.3)))
        .contentShape(Rectangle())
    }
}

/// 案内の窓
final class OnboardingWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    let model: OnboardingModel

    init(settings: SettingsModel) {
        model = OnboardingModel(settings: settings)
        super.init()
        model.onClose = { [weak self] in self?.window?.close() }
        watchSystemSettings()
    }

    /// システム設定で許可して閉じると、Finder が前に出て案内の窓が後ろに隠れる
    /// （KoeSama は Dock に出ないアプリなので、macOS が次に前に出す候補にならない）。
    /// 案内が開いている間だけ、システム設定から離れてすぐ Finder が前に出た時に、案内の窓を前に戻す。
    /// 自分で別のアプリ（Finder 以外）へ移った時は何もしない
    private var leftSettingsAt: Date?
    private var observers: [NSObjectProtocol] = []

    private func watchSystemSettings() {
        let center = NSWorkspace.shared.notificationCenter
        let settingsIDs: Set<String> = ["com.apple.systempreferences", "com.apple.Settings"]
        let left: (Notification) -> Void = { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let id = app.bundleIdentifier, settingsIDs.contains(id) else { return }
            self?.leftSettingsAt = Date()
        }
        observers.append(center.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main, using: left))
        observers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main, using: left))
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let window = self.window, window.isVisible,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == "com.apple.finder",
                  let at = self.leftSettingsAt, Date().timeIntervalSince(at) < 1.5 else { return }
            self.leftSettingsAt = nil
            log("案内: システム設定から戻ったので、案内の窓を前に出す")
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        })
    }

    var isVisible: Bool { window?.isVisible == true }
    /// 窓を出した後に呼ぶ（Dock にアイコンを出すため。閉じた時は AppDelegate が窓の閉じる知らせで戻す）
    var onShow: () -> Void = {}

    func show() {
        // 出した時点で「進めたことがある」にする（最初の画面のまま許可を与えて起動し直しても、案内を終わったことにしない）
        if model.persists, !OnboardingModel.started { UserDefaults.standard.set(model.step.rawValue, forKey: OnboardingModel.stepKey) }
        if window == nil {
            let host = NSHostingController(rootView: OnboardingView(model: model))
            let created = NSWindow(contentViewController: host)
            created.title = "\(AppInfo.name) の準備"
            created.styleMask = [.titled, .closable, .fullSizeContentView]
            created.titlebarAppearsTransparent = true
            created.titleVisibility = .hidden
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.center()
            window = created
        }
        if OnboardingModel.isDone {  // メニューから開き直した: 初めから
            model.step = .welcome
        }
        model.keyPressed = false
        window?.makeKeyAndOrderFront(nil)
        onShow()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// 見た目の確認用: 指定の段を、画面に出さずに描いて画像にする（窓の地の色も塗る）
    static func snapshot(settings: SettingsModel, step: OnboardingModel.Step, dark: Bool, out: URL) -> Bool {
        let model = OnboardingModel(settings: settings)
        model.persists = false
        model.step = step
        model.engineReady = true
        let host = NSHostingController(rootView: OnboardingView(model: model))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))  // 画面の外に置く
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: rep)
        window.orderOut(nil)
        let image = NSImage(size: view.bounds.size)
        image.lockFocus()
        (dark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.97, alpha: 1)).setFill()  // 窓の地の色の目安
        NSRect(origin: .zero, size: view.bounds.size).fill()
        rep.draw(in: NSRect(origin: .zero, size: view.bounds.size))
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return false }
        return (try? png.write(to: out)) != nil
    }
}

/// ようこそ段の色の札: マウスを動かすと、光がカーソルを追い、光の玉と「声」の印が少しだけその向きへ寄る（0.15.0）
/// 「視差効果を減らす」の時は動かさない
/// 動きの状態の入れ物（このビルド環境では @State が使えないため）
private final class HoverState: ObservableObject {
    @Published var pointer: CGPoint?
    @Published var size = CGSize(width: 620, height: 290)
    @Published var hovering = false
    @Published var pulse = false
}

struct WelcomeHero: View {
    @StateObject private var state = HoverState()
    private var pointer: CGPoint? { state.pointer }
    private var size: CGSize { state.size }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// カーソルの、中央からのずれ（-1〜1）
    private var lean: CGSize {
        guard let pointer, !reduceMotion else { return .zero }
        return CGSize(width: (pointer.x / max(size.width, 1) - 0.5) * 2, height: (pointer.y / max(size.height, 1) - 0.5) * 2)
    }

    var body: some View {
        ZStack {
            DashColor.hero
            Circle().fill(Color.white.opacity(0.16)).frame(width: 320).blur(radius: 40)
                .offset(x: 230 - lean.width * 24, y: -120 - lean.height * 16)
            Circle().fill(Color.white.opacity(0.10)).frame(width: 220).blur(radius: 40)
                .offset(x: -250 - lean.width * 36, y: 110 - lean.height * 24)
            // カーソルを追う光
            if let pointer, !reduceMotion {
                RadialGradient(colors: [Color.white.opacity(0.32), Color.white.opacity(0)], center: .center, startRadius: 0, endRadius: 130)
                    .frame(width: 260, height: 260)
                    .position(pointer)
                    .blendMode(.plusLighter)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            VStack(spacing: 12) {
                // アプリの印（声）を、すりガラスの丸に白で。カーソルの向きへ少し傾く
                ZStack {
                    Circle().fill(Color.white.opacity(pointer == nil ? 0.18 : 0.24))
                    Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 1)
                    KoeShape().fill(Color.white).frame(width: 46, height: 46)
                }
                .frame(width: 88, height: 88)
                .rotation3DEffect(.degrees(Double(lean.width) * 14), axis: (x: 0, y: 1, z: 0))
                .rotation3DEffect(.degrees(Double(-lean.height) * 10), axis: (x: 1, y: 0, z: 0))
                .offset(x: lean.width * 6, y: lean.height * 4)
                .shadow(color: .black.opacity(0.18), radius: 14, x: -lean.width * 6, y: 6 - lean.height * 4)
                Text("\(AppInfo.name) へようこそ").font(.system(size: 30, weight: .bold, design: .rounded))
                Text("キーを押して話すと、カーソルの位置に文字が入ります。").font(.title3).opacity(0.9)
            }
            .foregroundStyle(.white)
            .padding(.top, 20)
        }
        .background(GeometryReader { proxy in Color.clear.onAppear { state.size = proxy.size } })
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            withAnimation(.interactiveSpring(response: 0.35, dampingFraction: 0.8)) {
                switch phase {
                case .active(let location): state.pointer = location
                case .ended: state.pointer = nil
                }
            }
        }
    }
}

/// 先へ進むボタン: 色の帯に矢印。マウスを乗せると少し大きくなって光り、矢印が前へ出る（0.15.0）
/// invite: 押してほしい段（ようこそ）では、乗せていなくても光がゆっくり脈打つ
struct GlowButtonStyle: ButtonStyle {
    var invite = false
    var arrow = true

    func makeBody(configuration: Configuration) -> some View {
        GlowButton(configuration: configuration, invite: invite, arrow: arrow)
    }

    private struct GlowButton: View {
        let configuration: ButtonStyleConfiguration
        let invite: Bool
        let arrow: Bool
        @StateObject private var state = HoverState()
        private var hovering: Bool { state.hovering }
        private var pulse: Bool { state.pulse }
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let lit = isEnabled && (hovering || (invite && pulse))
            HStack(spacing: 6) {
                configuration.label.font(.system(size: 14, weight: .semibold))
                if arrow {
                    Image(systemName: "arrow.right").font(.system(size: 12, weight: .bold))
                        .offset(x: hovering && isEnabled && !reduceMotion ? 3 : 0)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 8)
            .background(Capsule().fill(DashColor.hero))
            .overlay(Capsule().strokeBorder(Color.white.opacity(hovering ? 0.5 : 0.25), lineWidth: 1))
            .shadow(color: DashColor.heat.opacity(lit ? 0.6 : 0), radius: lit ? 12 : 0)
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.96 : (hovering && isEnabled ? 1.05 : 1)))
            .opacity(isEnabled ? 1 : 0.45)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hovering)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .onHover { inside in
                state.hovering = inside
                if inside, isEnabled { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
            .onAppear {
                guard invite, !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { state.pulse = true }
            }
        }
    }
}
