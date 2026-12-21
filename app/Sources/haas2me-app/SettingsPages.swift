import AppKit
import ServiceManagement
import SwiftUI

/// 設定の窓の分類（0.9.0）。単語帳とモデルはメインの窓へ移した。
enum SettingsCategory: String, CaseIterable, Identifiable {
    case general, dictation, polish, keys, bar, data, labs
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "一般"
        case .dictation: return "音声入力"
        case .polish: return "文章の整え"
        case .keys: return "キー操作"
        case .bar: return "録音中の小窓"
        case .data: return "データと診断"
        case .labs: return "試験的な機能"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .dictation: return "mic"
        case .polish: return "wand.and.stars"
        case .keys: return "keyboard"
        case .bar: return "macwindow"
        case .data: return "internaldrive"
        case .labs: return "flask"
        }
    }

    var subtitle: String {
        switch self {
        case .general: return "起動と、このアプリが動くために必要な Mac の許可。"
        case .dictation: return "使うマイクと、聞き取る言語。"
        case .polish: return "句読点と指示に使うモデル、画面の文脈、数字キーの指示。"
        case .keys: return "録音を始めるキーと、録音中に使うキー。"
        case .bar: return "話している間に出る小窓と、入力先の見分け方。"
        case .data: return "履歴と統計、開発者向けの録音の保存、覚えた言葉の保持。"
        case .labs: return "試験中の機能。動きや画面が変わることがあります。"
        }
    }
}

// MARK: - 設定の窓の外枠（左に検索と分類、右に中身）

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                SearchField(text: $model.query, prompt: "設定を検索")
                    .padding(.bottom, 8)
                ForEach(SettingsCategory.allCases) { item in
                    SidebarRow(title: item.title, icon: item.icon, on: model.query.isEmpty && item == model.category) {
                        model.query = ""
                        model.category = item
                    }
                }
                Spacer()
                Text(model.status).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10).padding(.top, 44).padding(.bottom, 14)
            .frame(width: 200)
            .frame(maxHeight: .infinity)
            .background(SidebarBackground())
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                if model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                    header
                    page
                } else {
                    SearchResults(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 760, maxWidth: .infinity, minHeight: 540, maxHeight: .infinity)
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.category.title).font(.title2.weight(.semibold))
            Text(model.category.subtitle).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.category == .data {
                Label("ここにあるデータ（履歴、録音、覚えた言葉）が、開発者や他のサーバーへ送られることは一切ありません。すべてこの Mac の中だけに保存します。",
                      systemImage: "lock.fill")
                    .font(.callout.weight(.medium)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 24).padding(.top, 28).padding(.bottom, 10)
    }

    @ViewBuilder private var page: some View {
        switch model.category {
        case .general: GeneralPage(model: model)
        case .dictation: DictationPage(model: model)
        case .polish: PolishPage(model: model)
        case .keys: KeysPage(model: model)
        case .bar: BarPage(model: model)
        case .data: DataPage(model: model)
        case .labs: LabsPage(model: model)
        }
    }
}

/// サイドバーの1行（設定の窓とメインの窓で共通）。
struct SidebarRow: View {
    var title: String
    var icon: String
    var on: Bool
    var beta = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Label(title, systemImage: icon).lineLimit(1)
                if beta { BetaBadge(small: true) }
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(on ? Color.primary.opacity(0.12) : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 虫眼鏡の付いた検索欄。
struct SearchField: View {
    @Binding var text: String
    var prompt: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("", text: $text, prompt: Text(prompt)).textFieldStyle(.plain)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.07)))
    }
}

// MARK: - 検索

private struct SearchResults: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let hits = SettingsIndex.search(model.query)
        VStack(alignment: .leading, spacing: 0) {
            Text("「\(model.query)」の検索結果").font(.title2.weight(.semibold))
                .padding(.horizontal, 24).padding(.top, 28).padding(.bottom, 12)
            if hits.isEmpty {
                Text("見つかりません。別の言葉で探してください。").foregroundStyle(.secondary).padding(.horizontal, 24)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(hits) { item in
                        Button { open(item) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).fontWeight(.medium)
                                    Text(item.placeTitle).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 20)
            }
        }
    }

    private func open(_ item: SettingsIndex.Item) {
        switch item.place {
        case .settings(let category, let tab):
            model.query = ""
            model.category = category
            if let tab { model.polishTab = tab }
            model.flash(item.key)
        case .main(let page):
            model.onOpenMain(page)
        }
    }
}

extension SettingsModel {
    /// 検索で選んだ項目を、少しの間だけ目立たせる
    func flash(_ key: String) {
        highlight = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            if self?.highlight == key { self?.highlight = nil }
        }
    }
}

/// 検索で探せる項目の索引。題名・言い換え・置き場。
enum SettingsIndex {
    enum Place {
        case settings(SettingsCategory, tab: Int?)
        case main(MainPage)
    }

    struct Item: Identifiable {
        let key: String
        let title: String
        let words: String
        let place: Place
        var id: String { key }

        var placeTitle: String {
            switch place {
            case .settings(let category, let tab):
                return "設定 › \(category.title)" + (tab == 1 ? " › 数字キーの指示" : "")
            case .main(let page): return "メインの窓 › \(page.title)"
            }
        }
    }

    static let items: [Item] = [
        Item(key: "dashTheme", title: "ダッシュボードの色と文字の大きさ", words: "ダッシュボード テーマ 色 青 カラー 文字 大きさ フォント サイズ", place: .settings(.general, tab: nil)),
        Item(key: "appearance", title: "外観（ライト・ダーク）", words: "外観 ライト ダーク ダークモード テーマ 明るさ 暗い 自動", place: .settings(.general, tab: nil)),
        Item(key: "popupPlace", title: "小窓を出す場所", words: "小窓 ポップアップ 位置 場所 下中央 固定 カーソル ライブ表示", place: .settings(.bar, tab: nil)),
        Item(key: "afterMark", title: "送った後の印（出す・出す時間）", words: "印 アイコン マーク 送った後 入力後 直前の文 秒 消える 戻す コピー", place: .settings(.bar, tab: nil)),
        Item(key: "launch", title: "ログイン時に自動で起動", words: "起動 自動 ログイン項目 立ち上げ", place: .settings(.general, tab: nil)),
        Item(key: "access", title: "アクセス許可（マイク・アクセシビリティ）", words: "許可 権限 マイク アクセシビリティ プライバシー", place: .settings(.general, tab: nil)),
        Item(key: "microphone", title: "使うマイク", words: "マイク 入力デバイス Bluetooth イヤホン AirPods 音質", place: .settings(.dictation, tab: nil)),
        Item(key: "language", title: "ふだんの言語", words: "言語 日本語 英語 English", place: .settings(.dictation, tab: nil)),
        Item(key: "keepLanguage", title: "切り替えたままにする（E キーの言語の切り替え）", words: "E キー 言語 切り替え 英語", place: .settings(.dictation, tab: nil)),
        Item(key: "tier", title: "整えと翻訳に使うモデル", words: "Gemma モデル 整え 句読点 翻訳 LLM メモリ おまかせ", place: .settings(.polish, tab: 0)),
        Item(key: "screen", title: "画面の言葉を手がかりにする", words: "画面の文脈 カタカナ 画面 固有名詞", place: .settings(.polish, tab: 0)),
        Item(key: "commands", title: "数字キーの指示", words: "指示 コマンド 数字キー 英語にして 短くして おすすめ プロンプト", place: .settings(.polish, tab: 1)),
        Item(key: "keywords", title: "声の合言葉（ここから指示）", words: "合言葉 ここから指示 声", place: .settings(.polish, tab: 1)),
        Item(key: "dictateKey", title: "音声入力のキー", words: "キー 右Option 右Control 右Shift Fn 地球儀 ショートカット ホットキー", place: .settings(.keys, tab: nil)),
        Item(key: "holdMode", title: "録音のしかた", words: "押している間 長押し 1回押す トグル 録音", place: .settings(.keys, tab: nil)),
        Item(key: "commandKey", title: "編集モードのキー", words: "編集 自由な指示 キー 書き換え 選択 声で直す", place: .settings(.keys, tab: nil)),
        Item(key: "editGuide", title: "編集モードの使い方と練習", words: "編集 書き換え 練習 使い方", place: .main(.edit)),
        Item(key: "dismiss", title: "閉じるときの動き", words: "プレビュー アニメーション 消え方 ライブ表示 ポップアップ", place: .settings(.bar, tab: nil)),
        Item(key: "typeAnyway", title: "入力先を見分けずに入れるアプリ", words: "札 入力先 アプリ 入力できない", place: .settings(.bar, tab: nil)),
        Item(key: "history", title: "履歴を残す", words: "履歴 統計 ダッシュボード 文字数 保存", place: .settings(.data, tab: nil)),
        Item(key: "historyDays", title: "履歴を消すまでの日数", words: "履歴 期間 日数 自動で消す", place: .settings(.data, tab: nil)),
        Item(key: "import", title: "今までの記録を履歴に取り込む", words: "取り込み 記録 sessions 移行", place: .settings(.data, tab: nil)),
        Item(key: "recordings", title: "録音と認識結果を保存する", words: "録音 保存 開発者 ログ 音声 診断", place: .settings(.data, tab: nil)),
        Item(key: "screenDays", title: "覚えた言葉を消すまでの日数", words: "画面の文脈 覚えた言葉 消す 日数", place: .settings(.data, tab: nil)),
        Item(key: "models", title: "外部のLLM（ベータ）", words: "外部 LLM OpenAI API キー サーバー DeepSeek LM Studio Ollama", place: .settings(.labs, tab: nil)),
        Item(key: "vocab", title: "単語帳", words: "単語帳 語彙 辞書 固有名詞 専門用語 読み 言ってみる", place: .main(.vocab)),
        Item(key: "screenWords", title: "画面の文脈で覚えた言葉の一覧", words: "覚えた言葉 画面の文脈 単語帳", place: .main(.vocab)),
        Item(key: "library", title: "モデルの取得・削除・置き場", words: "モデル 取得 ダウンロード 削除 容量 置き場 取り除く アンインストール", place: .main(.voice)),
        Item(key: "historyList", title: "履歴の一覧", words: "履歴 過去 検索 コピー", place: .main(.history)),
        Item(key: "stats", title: "統計", words: "統計 グラフ 文字数 アプリ", place: .main(.stats)),
        Item(key: "license", title: "版とライセンス", words: "バージョン 版 ライセンス このアプリについて", place: .main(.help)),
    ]

    static func search(_ query: String) -> [Item] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return [] }
        return items.filter { item in
            let haystack = (item.title + " " + item.words + " " + item.placeTitle).lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }
}

// MARK: - 中身の入れ物（検索から来た項目までスクロールして、目立たせる）

struct SettingsForm<Content: View>: View {
    @ObservedObject var model: SettingsModel
    @ViewBuilder var content: Content

    var body: some View {
        ScrollViewReader { proxy in
            Form { content }
                .multilineTextAlignment(.leading)
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 4)
                .onAppear {
                    if let key = model.highlight { DispatchQueue.main.async { proxy.scrollTo(key, anchor: .center) } }
                }
                .onChange(of: model.highlight) { _, key in
                    if let key { withAnimation { proxy.scrollTo(key, anchor: .center) } }
                }
        }
    }
}

extension View {
    /// 検索の索引の項目。選ばれた時に目立たせる
    func settingsAnchor(_ key: String, _ model: SettingsModel) -> some View {
        id(key).background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.accentColor.opacity(model.highlight == key ? 0.22 : 0))
                .padding(-5)
                .animation(.easeOut(duration: 0.3), value: model.highlight))
    }
}

private func footnote(_ text: String) -> some View {
    // Form の footer は文の行を中央・右に寄せることがあるので、横並びで左に詰めてから左寄せを指定する
    HStack(spacing: 0) {
        Text(text).font(.footnote).foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
}

// MARK: - 一般

struct GeneralPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        AccessTab(leading: AnyView(Group {
            look
            launch
        }))
    }

    private var look: some View {
        Section {
            Picker("外観", selection: Binding(
                get: { model.appearance },
                set: { model.appearance = $0 }
            )) {
                ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .settingsAnchor("appearance", model)
            HStack(spacing: 8) {
                Text("ダッシュボードの色")
                Spacer()
                ForEach(DashTheme.allCases) { theme in
                    Button {
                        model.dashTheme = theme
                    } label: {
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(LinearGradient(colors: theme.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 54, height: 30)
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(model.dashTheme == theme ? Color.accentColor : .clear, lineWidth: 2.5))
                            Text(theme.title).font(.caption).foregroundStyle(model.dashTheme == theme ? .primary : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .settingsAnchor("dashTheme", model)
            Picker("ダッシュボードの文字", selection: Binding(
                get: { model.dashFontScale },
                set: { model.dashFontScale = $0 }
            )) {
                ForEach(DashFont.choices, id: \.scale) { Text($0.title).tag($0.scale) }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("表示")
        } footer: {
            footnote("「Mac に合わせる」では、システム設定の「外観」（自動にすると昼と夜で切り替わる）に従います。窓・録音中の小窓・札のすべてに効きます（0 キーの指示の一覧だけは、いつも暗い表示）。")
        }
    }

    private var launch: some View {
        Section {
            Toggle("ログイン時に自動で起動", isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            .disabled(!SettingsModel.canLaunchAtLogin)
            .settingsAnchor("launch", model)
        } header: {
            Text("起動")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(SettingsModel.canLaunchAtLogin
                    ? "Mac にログインしたとき、\(AppInfo.name) をメニューバーに自動で立ち上げます。システム設定の「一般」→「ログイン項目」にも表示されます。"
                    : "\(AppInfo.name).app として起動したときだけ選べます（今はターミナルから動いています）。")
                    .foregroundStyle(.secondary)
                if !model.loginNote.isEmpty {
                    HStack {
                        Text(model.loginNote)
                        Button("ログイン項目を開く") { SMAppService.openSystemSettingsLoginItems() }
                            .buttonStyle(.link)
                    }
                }
                Text("アクセス許可").font(.headline).foregroundStyle(.primary).padding(.top, 10)
                    .settingsAnchor("access", model)
            }
            .font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshLaunchAtLogin()
        }
    }
}

// MARK: - 音声入力

struct DictationPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        SettingsForm(model: model) {
            Section {
                Picker("使うマイク", selection: Binding(get: { model.microphone }, set: { model.setMicrophone($0) })) {
                    Text("Mac の設定に従う（今は \(model.systemMicrophone)）").tag("")
                    ForEach(model.microphones) { Text($0.name).tag($0.uid) }
                    if let missing = model.missingMicrophone { Text(missing).tag(model.microphone) }
                }
                .settingsAnchor("microphone", model)
            } footer: {
                footnote("選んだマイクがつながっていない時は、Mac の設定（システム設定の「サウンド」→「入力」）のマイクを使います。Bluetooth のイヤホンのマイクで録音すると、その間イヤホンの音が悪くなることがあります。本体のマイクを選ぶと、イヤホンで聞きながら、本体のマイクで話せます。")
            }
            Section {
                Picker("ふだんの言語", selection: Binding(get: { model.mainLanguage }, set: { model.setMainLanguage($0) })) {
                    Text("日本語").tag("ja")
                    Text("English").tag("en")
                }
                .settingsAnchor("language", model)
                Toggle("切り替えたままにする", isOn: Binding(get: { model.keepLanguage }, set: { model.setKeepLanguage($0) }))
                    .settingsAnchor("keepLanguage", model)
            } footer: {
                footnote("録音中に E キーを押すと、もう一方の言語で聞き直します（話し始める前に押してください）。オフのときは、その1回だけ切り替わります。英語は整えを通さず、聞いたまま入力します。")
            }
        }
    }
}

// MARK: - 文章の整え

struct PolishPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("", selection: $model.polishTab) {
                Text("モデルと画面の文脈").tag(0)
                Text("数字キーの指示").tag(1)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .padding(.horizontal, 24).padding(.bottom, 10)
            if model.polishTab == 1 {
                CommandsTab(model: model).settingsAnchor("commands", model)
            } else {
                modelForm
            }
        }
    }

    private var modelForm: some View {
        SettingsForm(model: model) {
            Section {
                Picker("モデル", selection: Binding(get: { model.llmTier }, set: { model.pickTier($0) })) {
                    Text("おまかせ（このMacに合わせる）").tag("auto")
                    ForEach(SettingsModel.tiers, id: \.id) { tier in
                        Text(tier.title + (model.hasTier(tier.folder) ? "" : "（未入手）")).tag(tier.id)
                    }
                    Divider()
                    ForEach(model.modelNames, id: \.self) { name in
                        Text("外部の LLM: \(name)（非推奨）").tag("remote:" + name)
                    }
                    Text("使わない（句読点・指示・画面の文脈も止まる）").tag("none")
                }
                .settingsAnchor("tier", model)
                .alert("整えに外部の LLM を使いますか？（非推奨）", isPresented: Binding(
                    get: { model.confirmRemoteTier != nil }, set: { if !$0 { model.confirmRemoteTier = nil } })
                ) {
                    Button("使う") {
                        if let tier = model.confirmRemoteTier { model.llmTier = tier }
                        model.confirmRemoteTier = nil
                    }
                    Button("説明書を開く") {
                        NSWorkspace.shared.open(SettingsModel.memoryGuide)
                        model.confirmRemoteTier = nil
                    }
                    Button("やめる", role: .cancel) { model.confirmRemoteTier = nil }
                } message: {
                    Text(model.remoteTierWarning(model.confirmRemoteTier))
                }
            } header: {
                Text("整えと翻訳に使うモデル")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("句読点を付けたり、数字キーの指示（英語にして 等）を実行したりするモデルです。Gemma はこのMacの中だけで動きます。大きいほど賢く、少し遅く、メモリを使います。変えると読み込みに数秒かかります。「試験的な機能」に足した外部の LLM も選べます（非推奨）。モデルの取得と削除は、メインの窓の「音声とモデル」で行います。")
                        .foregroundStyle(.secondary)
                    if model.remoteTierName != nil {
                        Label(model.remoteTierWarning(model.llmTier), systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    Text(model.llmCredit).foregroundStyle(.tertiary)
                }
                .font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                Toggle("画面の言葉を手がかりにする", isOn: Binding(
                    get: { model.screenWordsOn },
                    set: { on in
                        if on { model.setScreenWordsOn(true) } else { model.confirmScreenOff = true }
                    }
                ))
                .settingsAnchor("screen", model)
                .alert("オフにすると、覚えた言葉はすべて消えます。よろしいですか？", isPresented: $model.confirmScreenOff) {
                    Button("オフにして消す", role: .destructive) { model.setScreenWordsOn(false) }
                    Button("やめる", role: .cancel) {}
                } message: {
                    Text("一覧の言葉と、アプリが一時的に覚えている読みを消します。元には戻せません。")
                }
                Button("覚えた言葉の一覧を開く") { model.onOpenMain(.vocab) }.buttonStyle(.link)
            } header: {
                Text("画面の文脈")
            } footer: {
                footnote("入力先の画面に出ている名前や用語を手がかりに、聞き違えられたカタカナの言葉を画面の書き方に直します（例: 画面に KoeSama とあれば「コトダマ」→ KoeSama）。画面を読むのは、録音を始めた時の1回だけです。パスワードの欄がある画面は読みません。画面の文字は Mac の外に送らず、保存もしません。入力の後にあなたが聞き違いや誤変換を直すと、その言葉も覚えます。")
            }
        }
    }
}

// MARK: - キー操作

struct KeysPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        SettingsForm(model: model) {
            Section("音声入力") {
                Picker("音声入力のキー", selection: $model.dictateKey) {
                    ForEach(SettingsModel.keys, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                .settingsAnchor("dictateKey", model)
                Picker("録音のしかた", selection: $model.holdMode) {
                    Text("押している間だけ録音").tag(true)
                    Text("1回押して開始、もう1回で終了").tag(false)
                }
                .settingsAnchor("holdMode", model)
            }
            Section {
                Picker("編集モードのキー", selection: $model.commandKey) {
                    Text("使わない").tag("none")
                    ForEach(SettingsModel.keys.filter { $0.rawValue != model.dictateKey }, id: \.rawValue) {
                        Text($0.title).tag($0.rawValue)
                    }
                }
                .settingsAnchor("commandKey", model)
            } header: {
                Text("編集モード")
            } footer: {
                footnote("このキーを押しながら話すと、話した言葉を指示として、選択中の文章（なければ直前に入力した文章）を書き換えます。押している間に数字キーを押すと、その番号の指示を、話さなくても実行します（話せば指示に付け足し）。選択も直前の文章も無い時は、何もしません。")
            }
            Section {
                LabeledContent("1〜9、10〜99", value: "数字キーの指示（10からは2桁を続けて押す）。編集モードでも使える")
                LabeledContent("0", value: "押している間、指示の一覧を表示。離すと取り消し")
                LabeledContent("E", value: "もう一方の言語で聞き直す")
            } header: {
                Text("録音中に使うキー")
            } footer: {
                footnote("この3つは変えられません。指示の中身は「文章の整え」の「数字キーの指示」で決めます。")
            }
        }
    }
}

// MARK: - 録音中の小窓

struct BarPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        SettingsForm(model: model) {
            Section {
                Picker("出す場所", selection: $model.popupPlace) {
                    ForEach(Popup.Place.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.radioGroup)
                .settingsAnchor("popupPlace", model)
                LabeledContent("閉じるときの動き") {
                    HStack {
                        Picker("", selection: $model.dismissStyle) {
                            ForEach(Popup.DismissStyle.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                        }
                        .labelsHidden().fixedSize()
                        Button("試す") {
                            if let style = Popup.DismissStyle(rawValue: model.dismissStyle) { model.onPreview(style) }
                        }
                    }
                }
                .settingsAnchor("dismiss", model)
            } header: {
                Text("ライブ表示")
            } footer: {
                footnote("話している間、認識した文字を小窓に表示します。「画面の下中央」は、どのアプリでもいつも同じ場所。「文字カーソルのそば」は入力する所の近くですが、カーソルの位置を教えないアプリでは、入力欄や窓の端になります。「閉じるときの動き」は、話し終わって小窓が閉じるときの動きです。")
            }
            Section {
                Toggle("入れた後に印を出す", isOn: $model.afterMarkShow)
                    .settingsAnchor("afterMark", model)
                Picker("出しておく時間", selection: $model.afterMarkSeconds) {
                    ForEach([2.0, 3.0, 5.0, 10.0], id: \.self) { Text("\(Int($0))秒").tag($0) }
                }
                .disabled(!model.afterMarkShow)
            } header: {
                Text("送った後の印")
            } footer: {
                footnote("文章を入れた後、カーソルのそばに小さな丸い印を出します。押すと「もう一度整える」「整える前に戻す」「コピー」などのメニュー。マウスを乗せている間は消えません。印を出さなくても、同じメニューはメニューバーの「直前の文」にあります。カーソルの位置を教えないアプリでは、入力欄や窓の右下に出します（ターミナルは画面の文字から位置を計算）。")
            }
            Section {
                if model.typeAnywayApps.isEmpty {
                    Text("ありません").foregroundStyle(.secondary)
                }
                ForEach(model.typeAnywayApps, id: \.self) { id in
                    HStack {
                        AppLabel(bundleID: id)
                        Spacer()
                        Button("外す") { model.forgetTypeAnyway(id) }.controlSize(.small)
                    }
                }
            } header: {
                Text("入力先を見分けずに入れるアプリ").settingsAnchor("typeAnyway", model)
            } footer: {
                footnote("入力先が見つからない時は、文章を入れずに画面の左下の札に残します。その札の「入力」で入れたアプリは、次からは止めずに入れます。外すと、また札に残すようになります。")
            }
        }
    }
}

/// アプリのアイコンと名前（bundle id から）。
struct AppLabel: View {
    let bundleID: String

    var body: some View {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        HStack(spacing: 8) {
            if let url {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 18, height: 18)
            }
            Text(url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundleID)
        }
    }
}

// MARK: - データと診断

struct DataPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        SettingsForm(model: model) {
            Section {
                Toggle("履歴を残す", isOn: Binding(
                    get: { model.historyOn },
                    set: { on in
                        if on { model.setHistoryOn(true) } else { model.confirmHistoryOff = true }
                    }
                ))
                .settingsAnchor("history", model)
                Picker("履歴を消すまでの日数", selection: Binding(get: { model.historyDays }, set: { model.setHistoryDays($0) })) {
                    Text("消さない").tag(0)
                    Text("1週間で消す").tag(7)
                    Text("30日で消す").tag(30)
                    Text("3か月で消す").tag(90)
                }
                .disabled(!model.historyOn)
                .settingsAnchor("historyDays", model)
                HStack {
                    if model.canImportSessions {
                        Button("今までの記録を取り込む") { model.importSessions() }
                            .disabled(!model.historyOn)
                            .help("「録音と認識結果を保存する」をオンにしていた間の記録（sessions.jsonl）から、履歴を作ります。入力先のアプリは記録に無いので「記録なし」になります。2回押しても重なりません。")
                            .settingsAnchor("import", model)
                    }
                    Text(model.historyNote).font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button("履歴を全部消す", role: .destructive) { model.confirmHistoryClear = true }
                }
            } header: {
                Text("履歴と統計")
            } footer: {
                footnote("入力した文章と、整える前の文章、入力先のアプリ、話した長さを残します。ダッシュボードと統計は、この履歴から数えます。オフにすると、履歴も統計も作りません。置き場: ~/Library/Application Support/KoeSama/history")
            }
            .alert("履歴を残すのをやめますか？", isPresented: $model.confirmHistoryOff) {
                Button("オフにして、残っている履歴も消す", role: .destructive) { model.setHistoryOn(false, deleting: true) }
                Button("オフにする（残っている履歴は残す）") { model.setHistoryOn(false) }
                Button("やめる", role: .cancel) {}
            } message: {
                Text("オフの間は、履歴を書かず、ダッシュボードと統計も出しません。")
            }
            .alert("履歴をすべて消します。よろしいですか？", isPresented: $model.confirmHistoryClear) {
                Button("すべて消す", role: .destructive) { History.deleteAll() }
                Button("やめる", role: .cancel) {}
            } message: {
                Text("統計も消えます。元には戻せません。開発者向けの録音の保存は消えません。")
            }
            Section {
                Toggle("録音と認識結果を保存する", isOn: Binding(get: { model.saveRecordings }, set: { model.setSaveRecordings($0) }))
                    .settingsAnchor("recordings", model)
                Picker("保存したもの", selection: Binding(get: { model.recordingDays }, set: { model.setRecordingDays($0) })) {
                    Text("1週間で消す").tag(7)
                    Text("30日で消す").tag(30)
                    Text("3か月で消す").tag(90)
                    Text("消さない").tag(0)
                }
                .disabled(!model.saveRecordings)
                HStack {
                    Button("書き出す…") { model.recordingsNote = RecordingsExport.chooseAndExport(from: model.dataFolder) ?? model.recordingsNote }
                    Spacer()
                    Button("今すぐ全部消す", role: .destructive) { model.confirmDeleteRecordings = true }
                }
                if !model.recordingsNote.isEmpty { Text(model.recordingsNote).font(.footnote).foregroundStyle(.secondary) }
            } header: {
                Text("開発者向け: 録音の保存")
            } footer: {
                footnote("不具合を調べたり、認識の精度を自分で測ったりする人のための設定です。ふだんはオフのままで構いません。オンにすると、話した音声と、認識した文章を暗号化して保存します（チャットと同じ鍵）。読む時は「書き出す…」で、選んだフォルダに平文で書き出します。ログにも、認識した文章が入ります。オフにしても、すでに保存したものは残ります。")
            }
            .alert("保存してある録音と認識結果を、すべて消します。よろしいですか？", isPresented: $model.confirmDeleteRecordings) {
                Button("すべて消す", role: .destructive) { model.onDeleteRecordings() }
                Button("やめる", role: .cancel) {}
            } message: {
                Text("元には戻せません。履歴、単語帳と、画面の文脈で覚えた言葉は消えません。")
            }
            Section {
                Picker("使わなくなった言葉", selection: Binding(get: { model.screenDays }, set: { model.setScreenDays($0) })) {
                    Text("消さない").tag(0)
                    Text("1週間で消す").tag(7)
                    Text("1か月で消す").tag(30)
                    Text("3か月で消す").tag(90)
                }
                .settingsAnchor("screenDays", model)
                HStack {
                    Spacer()
                    Button("覚えた言葉をすべて消す") { model.confirmScreenClear = true }.disabled(model.screenWords.isEmpty)
                }
            } header: {
                Text("画面の文脈で覚えた言葉")
            } footer: {
                footnote("一覧は、メインの窓の「単語帳」の「覚えた言葉」で見られます。")
            }
            .alert("覚えた言葉をすべて消します。よろしいですか？", isPresented: $model.confirmScreenClear) {
                Button("すべて消す", role: .destructive) { model.forgetScreenWords() }
                Button("やめる", role: .cancel) {}
            } message: {
                Text("消した言葉の印も消えるので、次に画面に出て話せば、また覚えます。元には戻せません。")
            }
        }
        .onAppear { model.loadScreenWords() }
    }
}

// MARK: - 試験的な機能

/// 試験的な機能の1節: 見出し、説明、注意、中身。機能が増えたら節を足す
struct LabsSection<Content: View>: View {
    var title: String
    var detail: String
    var warning: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title).font(.headline)
                BetaBadge()
            }
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.medium)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content.padding(.top, 4)
        }
    }
}

struct LabsPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LabsSection(
                title: "外部の LLM",
                detail: "指示を、別の場所で動いている LLM（OpenAI 形式）に実行させます。送るのは文字だけで、音声は送りません。ふだんの整えと、ここに無い指示は、この Mac の中だけで動きます（「文章の整え」で整えにここの LLM を選んだ時を除く。非推奨）。",
                warning: "ここに LLM を設定すると、その指示を使ったときに、話した内容の文字が外部へ送られます。整えに選ぶと、話した文章がすべて送られます。"
            ) {
                EmptyView()
            }
            .padding(.horizontal, 24).padding(.bottom, 8)
            .settingsAnchor("models", model)
            ModelsTab(model: model)
        }
    }
}

// MARK: - 外観（0.12.2）

/// 窓の明るさ: Mac に合わせる（最初の値）・ライト・ダーク。窓・録音中の小窓・札のすべてに効く
/// （0 キーの指示の一覧は、画面に重ねて出すので、いつも暗いまま）
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    static let key = "appearance"

    var title: String {
        switch self {
        case .system: return "Mac に合わせる"
        case .light: return "ライト"
        case .dark: return "ダーク"
        }
    }

    static var current: AppAppearance {
        get { AppAppearance(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            apply()
        }
    }

    static func apply() {
        switch current {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// 「ベータ」の印（試験中の機能に付ける）
struct BetaBadge: View {
    var small = false

    var body: some View {
        Text("ベータ").font((small ? Font.caption2 : Font.caption).weight(.semibold)).foregroundStyle(.orange)
            .padding(.horizontal, small ? 4 : 6).padding(.vertical, 1)
            .background(Capsule().strokeBorder(Color.orange.opacity(0.6)))
            .fixedSize()
    }
}
