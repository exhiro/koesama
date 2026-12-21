import AppKit
import Charts
import Combine
import SwiftUI

/// メインの窓（0.9.0）: 見る（ダッシュボード・履歴・統計）、設定する（音声とモデル・単語帳）、使う（段階3から）。
/// 細かい設定は別の「設定」の窓。
enum MainPage: String, CaseIterable, Identifiable {
    case dashboard, history, stats, voice, vocab, chat, agent, edit, transcribe, meeting, help
    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return "ダッシュボード"
        case .history: return "履歴"
        case .stats: return "統計"
        case .voice: return "音声とモデル"
        case .vocab: return "単語帳"
        case .chat: return "チャット"
        case .agent: return "エージェント"
        case .edit: return "編集モード"
        case .transcribe: return "ファイルの文字起こし"
        case .meeting: return "会議・面談の録音"
        case .help: return "ヘルプ"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "square.grid.2x2"
        case .history: return "clock.arrow.circlepath"
        case .stats: return "chart.bar"
        case .voice: return "shippingbox"
        case .vocab: return "character.book.closed"
        case .chat: return "bubble.left.and.text.bubble.right"
        case .agent: return "wand.and.stars"
        case .edit: return "pencil.and.outline"
        case .transcribe: return "waveform.and.magnifyingglass"
        case .meeting: return "record.circle"
        case .help: return "questionmark.circle"
        }
    }

    /// 左の一覧での名前（ベータの印と並べると収まらないものは短く）
    var sidebarTitle: String { self == .transcribe ? "文字起こし" : self == .meeting ? "録音" : title }

    /// 試験中の機能（「ベータ」の印を付ける）
    var beta: Bool { self == .transcribe || self == .chat || self == .agent || self == .meeting }

    var subtitle: String {
        switch self {
        case .dashboard: return "話して入力した量と、いま残しているもの。"
        case .history: return "入力した文章。この Mac の中だけに残します。"
        case .stats: return "履歴から数えた文字数。"
        case .voice: return "音声認識と整えに使うモデルと、この Mac に置いているデータ。どのモデルも、この Mac の中で動きます。"
        case .vocab: return "聞き違えられやすい名前や専門用語と、画面の文脈で覚えた言葉。"
        case .chat: return ChatModel.iCloudOn ? "この Mac の中で動く AI と話す。AI に渡す分は外へ送りません。保存は暗号化して iCloud へ（鍵は送りません）。" : "この Mac の中で動く AI と話す。書いたことも返事も、外へは送りません。"
        case .agent: return "AI に作業を頼む。計画を見て、確かめてから実行します。ファイルは消さず、元に戻せます。"
        case .edit: return "選択中の文章を、声と数字キーの指示で書き換える。"
        case .transcribe: return "音声や動画のファイルを、この Mac の中で文字にする。"
        case .meeting: return "会議や面談を録音して、話し手つきで文字にする。すべてこの Mac の中で処理します。"
        case .help: return "説明書、はじめての案内、許可、版とライセンス。"
        }
    }
}

final class MainModel: ObservableObject {
    let settings: SettingsModel
    @Published var page: MainPage = .dashboard
    @Published var entries: [HistoryEntry] = []
    @Published var historyQuery = ""
    @Published var selectedID: String?
    @Published var statsRange = 0  // 0 = 30日、1 = 12週、2 = 12か月
    @Published var confirmStatsReset = false
    @Published var vocabTab = 0  // 0 = 単語帳、1 = 覚えた言葉
    @Published var confirmDelete: HistoryEntry?
    @Published var confirmDeleteAll = false
    /// 編集モードの練習の欄
    @Published var practice = "明日の打ち合わせなんですけど、ちょっと遅れるかもしれないので先に始めといてもらえると助かります。資料は後で送ります。"
    var onOpenSettings: (SettingsCategory?) -> Void = { _ in }
    var onOpenGuide: () -> Void = {}
    private var observer: NSObjectProtocol?
    private var forward: AnyCancellable?

    init(settings: SettingsModel) {
        self.settings = settings
        // 設定の窓で履歴のオン・オフや保存の設定を変えたら、こちらの画面も描き直す
        forward = settings.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        observer = NotificationCenter.default.addObserver(forName: History.changed, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        }
    }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    func reload() {
        entries = History.load()
        stats = HistoryStats(entries: entries)
        if let id = selectedID, !entries.contains(where: { $0.id == id }) { selectedID = nil }
    }

    var historyOn: Bool { settings.historyOn }

    /// 読み直した時に1回だけ作る（描くたびに作り直さない）
    private(set) var stats = HistoryStats(entries: [])

    /// 新しい順。検索の言葉があれば、文章・整える前・アプリ・指示で絞る
    var filtered: [HistoryEntry] {
        let query = historyQuery.trimmingCharacters(in: .whitespaces).lowercased()
        let list = entries.reversed()
        guard !query.isEmpty else { return Array(list) }
        return list.filter {
            ($0.text + " " + $0.raw + " " + $0.appTitle + " " + ($0.instruction ?? "")).lowercased().contains(query)
        }
    }

    var selected: HistoryEntry? { selectedID.flatMap { id in entries.first { $0.id == id } } }

    /// 録音の保存の状態（ダッシュボードに常に出す）
    var recordingsState: String {
        guard settings.saveRecordings else { return "保存しない" }
        return settings.recordingDays == 0 ? "保存中（消さない）" : "保存中（\(Self.daysTitle(settings.recordingDays))で消す）"
    }

    var historyState: String {
        guard settings.historyOn else { return "残さない" }
        return settings.historyDays == 0 ? "残す（消さない）" : "残す（\(Self.daysTitle(settings.historyDays))で消す）"
    }

    static func daysTitle(_ days: Int) -> String {
        switch days {
        case 7: return "1週間"
        case 30: return "30日"
        case 90: return "3か月"
        default: return "\(days)日"
        }
    }
}

// MARK: - 書き方

enum Show {
    private static let number: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

    static func chars(_ value: Int) -> String { (number.string(from: NSNumber(value: value)) ?? "\(value)") + "字" }

    static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? "\(minutes / 60)時間\(minutes % 60)分" : minutes > 0 ? "\(minutes)分" : "\(Int(seconds))秒"
    }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "yyyy/M/d（E）"
        return f
    }()

    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static func day(_ date: Date) -> String { dayFormat.string(from: date) }
    static func time(_ date: Date) -> String { timeFormat.string(from: date) }
}

// MARK: - 外枠

struct MainView: View {
    @ObservedObject var model: MainModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                // ダッシュボードは、色の付いた見出しの札が見出しを兼ねる
                if model.page != .dashboard {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(model.page.title).font(.title2.weight(.semibold))
                            if model.page.beta { BetaBadge() }
                        }
                        Text(model.page.subtitle).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 24).padding(.top, 28).padding(.bottom, 12)
                } else {
                    Color.clear.frame(height: 18)
                }
                page
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 820, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity)
        .ignoresSafeArea()
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            group("見る", [.dashboard, .history, .stats])
            group("設定する", [.voice, .vocab])
            group("使う", [.chat, .agent, .edit, .transcribe, .meeting])
            Spacer()
            SidebarRow(title: MainPage.help.title, icon: MainPage.help.icon, on: model.page == .help) { model.page = .help }
            SidebarRow(title: "設定", icon: "gearshape", on: false) { model.onOpenSettings(nil) }
        }
        .padding(.horizontal, 10).padding(.top, 40).padding(.bottom, 14)
        .frame(width: 200)
        .frame(maxHeight: .infinity)
        .background(SidebarBackground())
        .layoutPriority(1)
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 2)
    }

    @ViewBuilder private func group(_ title: String, _ pages: [MainPage]) -> some View {
        heading(title)
        ForEach(pages) { item in
            SidebarRow(title: item.sidebarTitle, icon: item.icon, on: model.page == item, beta: item.beta) { model.page = item }
        }
    }

    @ViewBuilder private var page: some View {
        switch model.page {
        case .dashboard: DashboardPage(model: model)
        case .history: HistoryPage(model: model)
        case .stats: StatsPage(model: model)
        case .voice:
            if let library = model.settings.library { LibraryTab(library: library) }
        case .vocab: VocabPage(model: model)
        case .chat: ChatPage(chat: ChatModel.shared, model: model)
        case .agent: AgentPage(agent: AgentModel.shared)
        case .edit: EditGuidePage(model: model)
        case .transcribe: FileTranscribePage()
        case .meeting: MeetingPage { text in ChatModel.shared.newConversation(); ChatModel.shared.draft = text; model.page = .chat }
        case .help: HelpPage(model: model)
        }
    }
}

// MARK: - ダッシュボード

private struct Tile: View {
    var title: String
    var value: String
    var note: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(note.isEmpty ? " " : note).font(.footnote).foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

/// 履歴がオフの時の案内（ダッシュボード・履歴・統計で共通）。
struct HistoryOff: View {
    @ObservedObject var model: MainModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("履歴を残していません", systemImage: "clock.badge.xmark").font(.headline)
            Text("オフの間は、入力した文章を残さず、文字数も数えません。").foregroundStyle(.secondary)
            Button("設定の「データと診断」を開く") { model.onOpenSettings(.data) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

/// 履歴の1行（時刻・アプリ・文字数・指示・文章の頭）。
struct HistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(Show.time(entry.time)).monospacedDigit().foregroundStyle(.secondary)
                Text(entry.appTitle).foregroundStyle(.secondary).lineLimit(1)
                if let instruction = entry.instruction {
                    Text(instruction).font(.caption).padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                }
                Spacer()
                Text(Show.chars(entry.chars)).font(.caption).foregroundStyle(.tertiary).monospacedDigit()
            }
            .font(.footnote)
            Text(entry.text).lineLimit(2)
        }
    }
}

// MARK: - 履歴

struct HistoryPage: View {
    @ObservedObject var model: MainModel

    var body: some View {
        if !model.historyOn && model.entries.isEmpty {
            HistoryOff(model: model).padding(.horizontal, 24)
            Spacer()
        } else {
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        SearchField(text: $model.historyQuery, prompt: "履歴を検索")
                        Menu {
                            Button("履歴をすべて消す…", role: .destructive) { model.confirmDeleteAll = true }
                                .disabled(model.entries.isEmpty)
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .help("履歴をすべて消す")
                    }
                    list
                }
                .frame(width: 330)
                .padding(.leading, 24).padding(.bottom, 20)
                Divider().padding(.horizontal, 12)
                detail.padding(.trailing, 24).padding(.bottom, 20)
            }
            .alert("この履歴を消しますか？", isPresented: Binding(
                get: { model.confirmDelete != nil }, set: { if !$0 { model.confirmDelete = nil } })
            ) {
                Button("消す", role: .destructive) {
                    if let entry = model.confirmDelete { History.delete(entry) }
                    model.confirmDelete = nil
                }
                Button("やめる", role: .cancel) { model.confirmDelete = nil }
            }
            .alert("履歴をすべて消しますか？", isPresented: $model.confirmDeleteAll) {
                Button("すべて消す", role: .destructive) { History.deleteAll() }
                Button("やめる", role: .cancel) {}
            } message: {
                Text("\(model.entries.count)件の履歴と、統計が消えます。元には戻せません。")
            }
        }
    }

    private var list: some View {
        let groups = Dictionary(grouping: model.filtered) { Calendar.current.startOfDay(for: $0.time) }
        let days = groups.keys.sorted(by: >)
        return ListBox {
            List(selection: $model.selectedID) {
                if model.filtered.isEmpty {
                    Text(model.entries.isEmpty ? "まだありません。" : "見つかりません。").foregroundStyle(.secondary)
                }
                ForEach(days, id: \.self) { day in
                    Section(Show.day(day)) {
                        ForEach(groups[day] ?? []) { entry in
                            HistoryRow(entry: entry).padding(.vertical, 3).tag(entry.id)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let entry = model.selected {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("\(Show.day(entry.time)) \(Show.time(entry.time))").font(.headline)
                        Spacer()
                        Button("消す", role: .destructive) { model.confirmDelete = entry }
                    }
                    facts(entry)
                    block(entry.mode == "command" && entry.instruction == "自由な指示" ? "書き換えた結果" : "入力した文章", entry.text)
                    if !entry.raw.isEmpty && entry.raw != entry.text {
                        block(entry.mode == "command" && entry.instruction == "自由な指示" ? "話した指示" : "整える前（認識のまま）", entry.raw)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text("左の一覧から選ぶと、整える前の文章も並べて見られます。")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func facts(_ entry: HistoryEntry) -> some View {
        let parts: [String] = [
            entry.appTitle, Show.chars(entry.chars), entry.seconds.map { String(format: "%.1f秒", $0) },
            entry.instruction.map { "指示: \($0)" }, entry.language == "en" ? "英語" : nil, entry.llm,
            entry.imported ? "取り込んだ記録" : nil,
        ].compactMap { $0 }
        return Text(parts.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
    }

    private func block(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Button("コピー") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .controlSize(.small)
            }
            Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
        }
    }
}

// MARK: - 統計

struct StatsPage: View {
    @ObservedObject var model: MainModel

    var body: some View {
        if !model.historyOn {
            HistoryOff(model: model).padding(.horizontal, 24)
            Spacer()
        } else {
            let stats = model.stats
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("文字数").font(.headline)
                        Spacer()
                        Picker("", selection: $model.statsRange) {
                            Text("30日").tag(0)
                            Text("12週").tag(1)
                            Text("12か月").tag(2)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    chart(stats)
                    HStack(alignment: .top, spacing: 16) {
                        shares("アプリごとの文字数", stats.byApp, unit: "字")
                        shares("指示ごとの回数", stats.byInstruction, unit: "回")
                    }
                    HStack(alignment: .top, spacing: 16) {
                        shares("言語ごとの文字数", stats.byLanguage, unit: "字")
                        VStack(alignment: .leading, spacing: 6) {
                            Text("平均").font(.headline)
                            Text("1回あたり \(Show.chars(stats.averageChars))")
                            Text("1回あたり " + (stats.averageSeconds.map { String(format: "%.1f秒", $0) } ?? "—"))
                            Text("入力した回数 \(stats.entries.count)回")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // 統計は履歴から数えるので、リセットは履歴を全部消すこと（2.0.0b10）
                    HStack {
                        Spacer()
                        Button("統計をリセット…", role: .destructive) { model.confirmStatsReset = true }
                            .disabled(stats.entries.isEmpty)
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 24)
            }
            .alert("統計をリセットします。履歴も全部消えますがよろしいですか？", isPresented: $model.confirmStatsReset) {
                Button("履歴ごと消す", role: .destructive) { History.deleteAll() }
                Button("やめる", role: .cancel) {}
            } message: {
                Text("統計は入力の履歴から数えているため、履歴（入力した文章・入力先のアプリ・話した長さ）もすべて消えます。元には戻せません。開発者向けの録音の保存は消えません。")
            }
        }
    }


    private func chart(_ stats: HistoryStats) -> some View {
        let (unit, count, format): (Calendar.Component, Int, String) =
            model.statsRange == 0 ? (.day, 30, "M/d") : model.statsRange == 1 ? (.weekOfYear, 12, "M/d") : (.month, 12, "yyyy/M")
        let series = stats.series(unit, count: count)
        let formatter = DateFormatter()
        formatter.dateFormat = format
        return Chart(series) { day in
            BarMark(x: .value("期間", day.start, unit: unit), y: .value("文字数", day.chars))
                .foregroundStyle(Color.accentColor.gradient)
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 6)) { value in
                AxisGridLine()
                AxisValueLabel { Text(value.as(Date.self).map { formatter.string(from: $0) } ?? "") }
            }
        }
        .frame(height: 200)
    }

    private func shares(_ title: String, _ items: [HistoryStats.Share], unit: String) -> some View {
        let top = items.first?.value ?? 1
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            if items.isEmpty { Text("まだありません").foregroundStyle(.secondary) }
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(item.name).lineLimit(1)
                        Spacer()
                        Text(unit == "字" ? Show.chars(item.value) : "\(item.value)\(unit)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    GeometryReader { geometry in
                        Capsule().fill(Color.accentColor.opacity(0.5))
                            .frame(width: max(3, geometry.size.width * CGFloat(item.value) / CGFloat(max(top, 1))))
                    }
                    .frame(height: 4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 単語帳

struct VocabPage: View {
    @ObservedObject var model: MainModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("", selection: $model.vocabTab) {
                Text("単語帳").tag(0)
                Text("覚えた言葉").tag(1)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .padding(.horizontal, 24).padding(.bottom, 10)
            if model.vocabTab == 0 {
                Text("増やしすぎると誤って書かれることが増えるので、必要な言葉だけにします。うまく出ないときは、実際に間違って書かれた形（例: 東雲 → しの目）を右の欄に足すと、その形が正しい表記に置き換わります。")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24).padding(.bottom, 8)
                VocabTab(model: model.settings)
            } else {
                Text("画面の文脈で覚えた言葉。オン・オフは設定の「文章の整え」、消すまでの日数は「データと診断」。")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24).padding(.bottom, 8)
                ScreenWordsTab(model: model.settings)
            }
        }
    }
}

// MARK: - 編集モード

struct EditGuidePage: View {
    @ObservedObject var model: MainModel
    @ObservedObject var settings: SettingsModel

    init(model: MainModel) {
        self.model = model
        settings = model.settings
    }

    private var keyTitle: String? { HotkeyKey(rawValue: settings.commandKey)?.title }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let keyTitle {
                    Label("編集モードのキー: \(keyTitle)", systemImage: "keyboard").font(.headline)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("編集モードのキーが決まっていません", systemImage: "keyboard").font(.headline)
                        Button("設定の「キー操作」で選ぶ") { model.onOpenSettings(.keys) }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.12)))
                }
                VStack(alignment: .leading, spacing: 6) {
                    step(1, "書き換えたい文章を選ぶ（選ばなければ、2分以内に同じアプリで音声入力した文章）")
                    step(2, "編集モードのキーを押しながら、指示を話す（例: 「丁寧にして」「短くして」「英語にして」）")
                    step(3, "または、押しながら数字キー。その番号の指示を、話さなくても実行。話せば付け足し（例: 2 →「3行で」）")
                    step(4, "離すと書き換え。戻す時は、そばに出る印か、メニューバーの「直前の文」→「書き換える前に戻す」")
                }
                Text("選択も直前の文章も無い時は、何もしません（何も書き換えず、知らせるだけ）。")
                    .font(.callout).foregroundStyle(.secondary)
                Text("練習").font(.headline).padding(.top, 6)
                Text("下の文章の一部を選んで、編集モードのキーを押しながら話してみてください。")
                    .font(.callout).foregroundStyle(.secondary)
                TextEditor(text: $model.practice)
                    .font(.body)
                    .frame(minHeight: 120)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
                if !settings.commands.isEmpty {
                    Text("数字キーの指示").font(.headline).padding(.top, 6)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(settings.commands.prefix(99).enumerated()), id: \.offset) { index, command in
                            HStack(spacing: 10) {
                                Text("\(index + 1)").font(.system(.callout, design: .rounded).weight(.semibold))
                                    .frame(width: 26, alignment: .trailing).foregroundStyle(.secondary)
                                Text(command.trigger)
                                if !command.model.isEmpty {
                                    Text(command.model).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Button("指示を変える") { model.onOpenSettings(.polish); model.settings.polishTab = 1 }
                        .buttonStyle(.link)
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 24)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)").font(.system(.callout, design: .rounded).weight(.bold))
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.accentColor.opacity(0.18)))
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - ヘルプ

struct HelpPage: View {
    @ObservedObject var model: MainModel
    static let docs = URL(string: "https://github.com/exhiro/koesama/blob/main/docs/README.md")!

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button("説明書を開く") { NSWorkspace.shared.open(Self.docs) }
                Button("はじめての案内") { model.onOpenGuide() }
                Button("アクセス許可を確かめる") { model.onOpenSettings(.general) }
                Spacer()
            }
            .padding(.horizontal, 24).padding(.bottom, 4)
            AboutTab()
        }
    }
}

// MARK: - 窓

final class MainWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    let model: MainModel
    /// 窓を閉じた後に、Dock のアイコンを片づける（設定の窓が開いていれば残す）
    var onClose: () -> Void = {}

    init(settings: SettingsModel) {
        model = MainModel(settings: settings)
    }

    var isVisible: Bool { window?.isVisible == true }

    func show(page: MainPage? = nil) {
        if let page { model.page = page }
        if window == nil {
            let host = NSHostingController(rootView: MainView(model: model))
            host.sizingOptions = []
            let created = NSWindow(contentViewController: host)
            created.title = AppInfo.name
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            created.titlebarAppearsTransparent = true
            created.titleVisibility = .hidden
            created.setContentSize(NSSize(width: 900, height: 620))
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.center()
            created.setFrameAutosaveName("KoeSamaMain")
            window = created
        }
        if window?.isVisible != true { model.settings.reloadKeepingEdits() }
        model.reload()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.onClose() }
    }
}

/// 確かめ用: メインの窓の1画面を画像にする（--maincheck）。root は設定ファイルの置き場、history は履歴の置き場
func renderMainCheck(root: String, out: String, page: String, history: String?) -> Bool {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    if let history { History.folder = URL(fileURLWithPath: history, isDirectory: true) }
    // 取り込みの確かめ: 環境変数に sessions.jsonl を渡すと、履歴の置き場（試験用）へ取り込んでから写す
    if history != nil, let sessions = ProcessInfo.processInfo.environment["KOESAMA_IMPORT"] {
        print("取り込み:", History.importSessions(from: URL(fileURLWithPath: sessions)), "件")
        print("2回目:", History.importSessions(from: URL(fileURLWithPath: sessions)), "件")
    }
    let settings = SettingsModel(files: ConfigFiles(root: URL(fileURLWithPath: root)))
    let model = MainModel(settings: settings)
    let parts = page.split(separator: ":").map(String.init)
    model.page = MainPage(rawValue: parts.first ?? "") ?? .dashboard
    if parts.count > 1 { model.statsRange = Int(parts[1]) ?? 0; model.vocabTab = Int(parts[1]) ?? 0 }
    model.reload()
    if model.page == .history { model.selectedID = model.entries.last?.id }
    // チャットの見た目の確かめ（2.0）: 保存してある会話は読まず、見本を入れる
    if model.page == .chat || model.page == .agent { LLMName.shared.current = "gemma-4-12B-it-4bit" }
    if model.page == .chat {
        ChatModel.file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("koesama-chat-check.json")
        let chat = ChatModel.shared
        if parts.count > 1 && parts[1] == "0" {
            chat.preview(conversations: [])
            chat.newConversation()
        } else {
            var current = ChatConversation(updated: Date(), messages: [
                ChatMessage(role: "user", text: "来週の社内勉強会の準備を手伝って。1月15日15時、3階の会議室B。"),
                ChatMessage(role: "assistant", text: "承知しました。何から準備しますか？", seconds: 0.8),
                ChatMessage(role: "user", text: "ローカルで動くAIの良いところを3つ、短く教えて。"),
                ChatMessage(role: "assistant", text: "1. **プライバシーの保護**\nデータが外部に送信されないため、機密情報も安全に扱えます。\n2. **コストの削減**\nAPI の利用料がかかりません。\n3. **オフラインで動く**\nネットが無い場所でも使えます。", seconds: 2.3),
                ChatMessage(role: "user", text: "2つ目をもう少し詳しく。"),
            ])
            // Markdown の見本（2.0.0b6、利用者のスクリーンショットで崩れていた形）: KOESAMA_CHAT_MD=1
            if ProcessInfo.processInfo.environment["KOESAMA_CHAT_MD"] == "1" {
                var reply = ChatMessage(role: "assistant", text: """
                    ### このフレーズのポイント
                    *   **「絶望の間なく」の意味：**
                        「絶望が絶えることなく降り注ぐ」という、追い詰められた状態を表現しています。
                    *   **切実な感情：**
                        この一言から始まることで、**「どん底の苦しみに寄り添うための曲」**であることを伝えています。

                    | 項目 | 内容 |
                    |---|---|
                    | 費用 | `0円` |
                    | 速さ | 約2秒 |

                    1. 最初の手順
                    2. 次の手順
                    """, seconds: 3.1)
                reply.model = "Gemma 4 12B"
                current.messages = [ChatMessage(role: "user", text: "歌い出しの意味は？"), reply]
                current.summary = nil
                current.summarized = 0
                current.messages[current.messages.count - 1].references = [ChatRef(id: UUID(), title: "取材メモを時系列に並べ替えて")]
                current.recall = true
            }
            current.summary = "- 勉強会: 1月15日15時、3階会議室B\n- 参加は営業8名・総務4名"
            current.summarized = 2
            chat.preview(conversations: [
                current,
                ChatConversation(updated: Date().addingTimeInterval(-3600 * 26), messages: [ChatMessage(role: "user", text: "取材メモを時系列に並べ替えて")]),
                ChatConversation(updated: Date().addingTimeInterval(-3600 * 72), messages: [ChatMessage(role: "user", text: "", images: ["x.png"])]),
            ])
        }
        // 書類の見本（2.0.0b8）: KOESAMA_CHAT_DOCS に書類のフォルダを渡すと、送った書類と、次に付ける書類を写す
        if let folder = ProcessInfo.processInfo.environment["KOESAMA_CHAT_DOCS"] {
            let url = URL(fileURLWithPath: folder)
            ["家計.xlsx", "議事.docx"].forEach { chat.attach(file: url.appendingPathComponent($0)) }
            let sent = chat.fileAttachments
            chat.fileAttachments = []
            chat.messages = [ChatMessage(role: "user", text: "11月の家賃と電気代の合計はいくら？", files: sent)]
            var reply = ChatMessage(role: "assistant", text: "11月の家賃と電気代の合計は **106,432** 円です。", seconds: 0.5)
            reply.model = "Gemma 4 12B"
            chat.messages.append(reply)
            ["説明.pptx", "請求.pdf"].forEach { chat.attach(file: url.appendingPathComponent($0)) }
        }
        // 画像の見本: KOESAMA_CHAT_IMAGE に画像のパスを渡すと、付けた画像の見た目も写す
        if let path = ProcessInfo.processInfo.environment["KOESAMA_CHAT_IMAGE"], let image = NSImage(contentsOfFile: path) {
            chat.attach(image)
            let first = chat.attachments
            chat.messages.append(ChatMessage(role: "user", text: "このレシートの合計といちばん高い品目は？", images: first))
            chat.messages.append(ChatMessage(role: "assistant", text: "合計：¥2,010\nいちばん高い品目：季節のタルト（苺） ¥620", seconds: 4.7))
            chat.attachments = []
            let many = ProcessInfo.processInfo.environment["KOESAMA_CHAT_IMAGES"].flatMap(Int.init) ?? 1
            for _ in 0 ..< many { chat.attach(image) }
            if many > 1 {
                chat.messages.append(ChatMessage(role: "user", text: "この7枚を比べて", images: chat.attachments.prefix(7).map { $0 }))
                chat.attachments = []
                for _ in 0 ..< many { chat.attach(image) }
            }
            chat.draft = "この表も読んで"
        }
    }
    // エージェントの見た目の確かめ（2.0）: KOESAMA_AGENT_FILES（files.json）と KOESAMA_AGENT_PLAN（計画の文）で、計画の画面を写す
    if model.page == .agent, let filesPath = ProcessInfo.processInfo.environment["KOESAMA_AGENT_FILES"],
        let planPath = ProcessInfo.processInfo.environment["KOESAMA_AGENT_PLAN"],
        let listed = try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: filesPath))) as? [[String: String]],
        let text = try? String(contentsOfFile: planPath, encoding: .utf8),
        let plan = AgentModel.parse(text, files: listed.compactMap { $0["name"] })
    {
        AgentModel.recordFolder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("koesama-agent-check")
        AgentModel.shared.preview(folder: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"),
                                  summary: plan.summary, moves: plan.moves, stage: parts.count > 1 && parts[1] == "0" ? .idle : .review)
    }
    // エージェントの仕事ごとの案の画面（2.0.0b5）: KOESAMA_AGENT_TASK=duplicates|rename|extract|summary
    if model.page == .agent, let raw = ProcessInfo.processInfo.environment["KOESAMA_AGENT_TASK"], let task = AgentTask(rawValue: raw) {
        AgentModel.recordFolder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("koesama-agent-check")
        let downloads = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        var items: [AgentItem] = []
        var moves: [AgentMove] = []
        var summary = ""
        switch task {
        case .duplicates:
            moves = [AgentMove(name: "見積書 (1).pdf", folder: "重複", keep: "見積書.pdf"), AgentMove(name: "見積書 (2).pdf", folder: "重複", keep: "見積書.pdf"),
                     AgentMove(name: "古い/IMG_0412.jpg", folder: "重複", keep: "IMG_0412.jpg")]
            summary = "中身が同じファイルが2組ありました。1つずつ残し、ほかの3件を「重複」へ移します"
        case .rename:
            items = [AgentItem(name: "IMG_0412.png", text: "2026-12-19 ベーカリーのレシート"), AgentItem(name: "スクリーンショット 2026-12-03 10.12.44.png", text: "ディスク容量不足の保存エラー画面"),
                     AgentItem(name: "scan0001.pdf", text: "2026-11 電気料金の請求書"), AgentItem(name: "新規テキスト.txt", text: "来週の打ち合わせメモ", include: false)]
            summary = "4件を読みました。名前を変える案は3件です"
        case .extract:
            var a = AgentItem(name: "IMG_0412.png"); a.kind = "レシート"; a.date = "2026-12-19"; a.party = "ベーカリー こむぎ堂"; a.total = "2010"
            var b = AgentItem(name: "scan0001.pdf"); b.kind = "請求書"; b.date = "2026-11-30"; b.party = "電力会社"; b.total = "8432"
            var c = AgentItem(name: "スクリーンショット.png", include: false); c.kind = "その他"
            items = [a, b, c]
            summary = "3件を読みました。表に入れるのは2件です"
        case .summary:
            items = [AgentItem(name: "打ち合わせ.txt", text: "- 日時：12月24日（木）14時\n- 場所：会議室B\n- 議題：来年の予算と採用計画"),
                     AgentItem(name: "IMG_0412.png", text: "- ベーカリーのレシート\n- 合計 2,010円")]
            summary = "2件を読みました。まとめに入れるのは2件です"
        case .records:
            func row(_ file: String, _ date: String, _ item: String, _ value: String, _ unit: String, _ note: String = "") -> AgentItem {
                var r = AgentItem(name: file); r.date = date; r.party = item; r.total = value; r.currency = unit; r.note = note; return r
            }
            items = [row("健診2025.pdf", "2025-06-12", "体重", "68.2", "kg"), row("健診2025.pdf", "2025-06-12", "LDLコレステロール", "142", "mg/dL", "H"),
                     row("健診2026.pdf", "2026-06-10", "体重", "66.9", "kg"), row("健診2026.pdf", "2026-06-10", "LDLコレステロール", "128", "mg/dL"),
                     row("カード明細_11月.pdf", "2026-11-03", "スーパー", "4280", "円")]
            summary = "3件を読み、3件のファイルから5行の記録を取り出しました"
        case .redact:
            items = [AgentItem(name: "申込書.pdf", text: "山田 太郎", kind: "氏名", line: 3), AgentItem(name: "申込書.pdf", text: "東京都千代田区千代田1-1-1", kind: "住所", line: 5),
                     AgentItem(name: "申込書.pdf", text: "090-1234-5678", kind: "電話", line: 6), AgentItem(name: "申込書.pdf", text: "taro@example.com", kind: "メール", line: 7, include: false),
                     AgentItem(name: "レシート.png", text: "個人情報は見つかりませんでした", kind: "なし", include: false)]
            summary = "2件を読み、1件のファイルで隠す所が3か所見つかりました"
        case .organize:
            break
        }
        AgentModel.shared.preview(folder: downloads, summary: summary, moves: moves, stage: .review, task: task, items: items)
    }
    let host = NSHostingController(rootView: MainView(model: model))
    host.sizingOptions = []
    let window = NSWindow(contentViewController: host)
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.setContentSize(NSSize(width: 900, height: 620))
    window.center()
    window.orderFrontRegardless()
    RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    guard
        let image = CGWindowListCreateImage(
            .null, .optionIncludingWindow, CGWindowID(window.windowNumber), [.boundsIgnoreFraming, .bestResolution])
    else { return false }
    window.orderOut(nil)
    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
    return (try? png.write(to: URL(fileURLWithPath: out))) != nil
}
