import AppKit
import Charts
import SwiftUI

// ダッシュボード（0.12.1 で作り直し）: 設定の窓と見分けがつくよう、色の付いた大きな見出しの札・
// 14日の棒・12週の濃淡・よく使うアプリ・最近の入力を、カードで並べる。
// 部品は SwiftUI・Swift Charts・SF Symbols だけ（新しいライブラリは使わない）。数えるのは字数。連続日数は出さない。

/// ダッシュボードの色のテーマ（0.13.0。利用者:「青っぽいテーマとか、5個ぐらい」）。見出しの札の色と、濃淡・棒・印の色を変える
enum DashTheme: String, CaseIterable, Identifiable {
    case violet, ocean, forest, sunset, graphite
    var id: String { rawValue }
    static let key = "dashTheme"
    static var current: DashTheme {
        get { DashTheme(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .violet }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    var title: String {
        switch self {
        case .violet: "すみれ"
        case .ocean: "海"
        case .forest: "森"
        case .sunset: "夕焼け"
        case .graphite: "墨"
        }
    }

    /// 札の色（左上から右下へ）
    var colors: [Color] {
        func c(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }
        switch self {
        case .violet: return [c(0.36, 0.30, 0.86), c(0.58, 0.30, 0.82), c(0.86, 0.38, 0.62)]
        case .ocean: return [c(0.08, 0.24, 0.62), c(0.12, 0.45, 0.86), c(0.18, 0.72, 0.88)]
        case .forest: return [c(0.06, 0.38, 0.30), c(0.14, 0.56, 0.40), c(0.50, 0.74, 0.36)]
        case .sunset: return [c(0.88, 0.32, 0.30), c(0.95, 0.50, 0.26), c(0.98, 0.70, 0.30)]
        case .graphite: return [c(0.16, 0.17, 0.20), c(0.30, 0.32, 0.37), c(0.48, 0.50, 0.56)]
        }
    }

    /// 濃淡・棒・小さな印の色
    var accent: Color {
        switch self {
        case .violet: Color(red: 0.50, green: 0.36, blue: 0.90)
        case .ocean: Color(red: 0.14, green: 0.48, blue: 0.90)
        case .forest: Color(red: 0.16, green: 0.60, blue: 0.40)
        case .sunset: Color(red: 0.94, green: 0.46, blue: 0.24)
        case .graphite: Color(red: 0.45, green: 0.47, blue: 0.53)
        }
    }
}

/// ダッシュボードの文字の大きさ（0.13.0）
enum DashFont {
    static let key = "dashFontScale"
    static let choices: [(title: String, scale: Double)] = [("小", 0.9), ("標準", 1.0), ("大", 1.15), ("特大", 1.3)]
    static var scale: CGFloat {
        let v = UserDefaults.standard.double(forKey: key)
        return v > 0 ? CGFloat(v) : 1
    }
    static func size(_ base: CGFloat) -> CGFloat { (base * scale).rounded() }
    // macOS の文字の大きさ（caption 10・callout 12・本文と headline 13・title2 17）に倍率を掛ける
    static var caption: Font { .system(size: size(10)) }
    static var caption2: Font { .system(size: size(10)) }
    static var callout: Font { .system(size: size(12)) }
    static var body: Font { .system(size: size(13)) }
    static var headline: Font { .system(size: size(13), weight: .bold) }
    static var title2: Font { .system(size: size(17)) }
}

/// ダッシュボードの色（明るい時も暗い時も読めるもの）。札と印の色はテーマから
enum DashColor {
    static var hero: LinearGradient {
        LinearGradient(colors: DashTheme.current.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    static var heat: Color { DashTheme.current.accent }
    static let orange = Color(red: 0.96, green: 0.56, blue: 0.20)
    static let teal = Color(red: 0.16, green: 0.68, blue: 0.70)
    static let indigo = Color(red: 0.36, green: 0.40, blue: 0.92)
    static let pink = Color(red: 0.90, green: 0.36, blue: 0.56)
    static let green = Color(red: 0.20, green: 0.66, blue: 0.40)
}

/// アプリのアイコン（識別子から。見つからなければ nil）。一度取ったものは覚えておく
enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(_ bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let hit = cache[bundleID] { return hit }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache[bundleID] = image
        return image
    }
}

struct DashboardPage: View {
    @ObservedObject var model: MainModel
    @ObservedObject var settings: SettingsModel

    init(model: MainModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        let stats = model.stats
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if model.historyOn {
                    Hero(stats: stats)
                    HStack(spacing: 12) {
                        Metric(icon: "clock.fill", color: DashColor.orange, title: "話した時間", value: Show.duration(stats.totalSeconds))
                        Metric(icon: "speedometer", color: DashColor.teal, title: "1分あたり",
                               value: stats.charsPerMinute.map { Show.chars($0) } ?? "—")
                        Metric(icon: "text.bubble.fill", color: DashColor.indigo, title: "1回あたり", value: Show.chars(stats.averageChars))
                        Metric(icon: "waveform", color: DashColor.pink, title: "入力した回数", value: "\(stats.entries.count)回")
                    }
                    ScribeCard(seconds: stats.totalSeconds)
                    HStack(alignment: .top, spacing: 12) {
                        Card(title: "この12週間", icon: "calendar") { HeatMap(stats: stats) }
                        Card(title: "よく使うアプリ", icon: "square.grid.2x2.fill") { TopApps(stats: stats, entries: model.entries) }
                    }
                } else {
                    HistoryOff(model: model)
                }
                PrivacyCard(model: model, settings: settings)
                if model.historyOn {
                    HStack {
                        Label("最近の入力", systemImage: "text.alignleft").font(DashFont.headline)
                        Spacer()
                        Button("履歴をすべて見る") { model.page = .history }.buttonStyle(.link)
                    }
                    .padding(.top, 4)
                    if model.entries.isEmpty {
                        Text("まだありません。音声入力をすると、ここに出ます。").foregroundStyle(.secondary)
                    }
                    ForEach(model.entries.suffix(5).reversed()) { entry in
                        RecentCard(entry: entry)
                    }
                }
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 24)
            .font(DashFont.body)
            // テーマと文字の大きさを変えたら、すぐ描き直す
            .id("\(settings.dashTheme.rawValue)-\(settings.dashFontScale)")
        }
    }
}

// MARK: もし Scribe を使っていたら（0.13.0）

/// 話した時間を、クラウドの文字起こし（ElevenLabs Scribe）に送っていたらの料金（利用者:「モチベーションのために」）。
/// 料金は Scribe v3 のリアルタイム（scribe_v3_live）の定価 $0.22/時間（2026年12月に調べた。第三者のまとめ記事による）。
/// 整えの LLM の代金は含まない。円は 1ドル150円で計算
struct ScribeCard: View {
    let seconds: Double
    static let dollarsPerHour = 0.22
    static let yenPerDollar = 150.0

    var body: some View {
        let dollars = seconds / 3600 * Self.dollarsPerHour
        HStack(spacing: 14) {
            Image(systemName: "yensign.circle.fill")
                .font(.system(size: DashFont.size(26), weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: DashFont.size(48), height: DashFont.size(48))
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DashColor.hero))
            VStack(alignment: .leading, spacing: 3) {
                Text("ElevenLabs Scribe で文字起こししていたら").font(DashFont.caption).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(String(format: "$%.2f", dollars))
                        .font(.system(size: DashFont.size(24), weight: .bold, design: .rounded)).monospacedDigit()
                    Text("（約\(Int((dollars * Self.yenPerDollar).rounded()))円）").font(DashFont.callout).foregroundStyle(.secondary)
                }
                Text("Kotodama はこの Mac の中で動くので 0円").font(DashFont.caption).foregroundStyle(DashColor.heat)
            }
            Spacer(minLength: 8)
            Text("話した時間 \(Show.duration(seconds))\n$\(String(format: "%.2f", Self.dollarsPerHour))/時間・1ドル\(Int(Self.yenPerDollar))円で計算\n整えの LLM の代金は含まない")
                .font(DashFont.caption2).foregroundStyle(.tertiary).multilineTextAlignment(.trailing)
        }
        .padding(16)
        .background(CardBackground())
    }
}

// MARK: 見出しの札

private struct Hero: View {
    let stats: HistoryStats

    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "M月d日（E）"
        return f
    }()

    var body: some View {
        let today = stats.chars(since: stats.startOfToday)
        let days = stats.series(.day, count: 14)
        HStack(alignment: .bottom, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text(Self.dateFormat.string(from: Date())).font(DashFont.callout.weight(.medium)).opacity(0.85)
                Text("今日").font(DashFont.headline).opacity(0.9)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(number(today)).font(.system(size: DashFont.size(54), weight: .bold, design: .rounded)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text("字").font(DashFont.title2.weight(.semibold)).opacity(0.9)
                }
                HStack(spacing: 14) {
                    pill("今週", Show.chars(stats.chars(since: stats.startOfWeek)))
                    pill("これまで", Show.chars(stats.totalChars))
                    pill("原稿用紙", String(format: "%.1f枚", Double(stats.totalChars) / 400))
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                Text("この14日").font(DashFont.caption.weight(.medium)).opacity(0.8)
                let top = max(days.map(\.chars).max() ?? 0, 1)
                Chart(days) { day in
                    // 話さなかった日も、低い棒で日の並びが分かるようにする
                    BarMark(x: .value("日", day.start, unit: .day), y: .value("字", max(day.chars, top / 40 + 1)))
                        .foregroundStyle(Color.white.opacity(Calendar.current.isDateInToday(day.start) ? 0.95 : day.chars == 0 ? 0.22 : 0.55))
                        .cornerRadius(3)
                }
                .chartXScale(domain: Self.domain(days))
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(minWidth: 120, maxWidth: 260, minHeight: 96, maxHeight: 96)
            }
        }
        .foregroundStyle(.white)
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                DashColor.hero
                // 右上の淡い光
                Circle().fill(Color.white.opacity(0.14)).frame(width: 260).offset(x: 220, y: -120).blur(radius: 30)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: DashColor.heat.opacity(0.35), radius: 14, y: 6)
    }

    /// 14日の幅（記録が1日しか無くても、棒の幅を14日分で取る）
    static func domain(_ days: [HistoryStats.Day]) -> ClosedRange<Date> {
        let first = days.first?.start ?? Calendar.current.startOfDay(for: Date())
        let last = Calendar.current.date(byAdding: .day, value: 1, to: days.last?.start ?? first) ?? first
        return first ... last
    }

    private func number(_ value: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private func pill(_ title: String, _ value: String) -> some View {
        HStack(spacing: 5) {
            Text(title).opacity(0.8)
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
        .font(DashFont.callout)
        .lineLimit(1).fixedSize()
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(Capsule().fill(Color.white.opacity(0.18)))
    }
}

// MARK: 小さな数の札

private struct Metric: View {
    let icon: String
    let color: Color
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: DashFont.size(15), weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(color.gradient))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(DashFont.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                Text(value).font(.system(size: DashFont.size(19), weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(CardBackground())
    }
}

/// カードの下地: 白っぽい面に、細い縁と淡い影（暗い時は少し明るい面）
struct CardBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
            .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
    }
}

private struct Card<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon).font(DashFont.headline)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
    }
}

// MARK: 12週の濃淡

private struct HeatMap: View {
    let stats: HistoryStats
    static let weeks = 12

    var body: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let offset = (calendar.component(.weekday, from: today) - calendar.firstWeekday + 7) % 7
        let count = (Self.weeks - 1) * 7 + offset + 1
        let days = stats.series(.day, count: count)
        let top = max(days.map(\.chars).max() ?? 0, 1)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 4) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(0 ..< 7, id: \.self) { weekday in
                        Text(weekdayName(weekday)).font(.system(size: DashFont.size(9))).foregroundStyle(.secondary)
                            .frame(maxHeight: .infinity)
                    }
                }
                .frame(width: 14)
                ForEach(0 ..< Self.weeks, id: \.self) { week in
                    VStack(spacing: 4) {
                        ForEach(0 ..< 7, id: \.self) { weekday in
                            let index = week * 7 + weekday
                            if index < days.count {
                                cell(days[index].chars, top: top)
                                    .help("\(Show.day(days[index].start))  \(Show.chars(days[index].chars))")
                            } else {
                                Color.clear.aspectRatio(1, contentMode: .fit).frame(maxWidth: 15)
                            }
                        }
                    }
                }
            }
            HStack(spacing: 4) {
                Text("少").font(DashFont.caption2).foregroundStyle(.secondary)
                ForEach(0 ..< 5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 3, style: .continuous).fill(color(level)).frame(width: 10, height: 10)
                }
                Text("多").font(DashFont.caption2).foregroundStyle(.secondary)
            }
        }
    }

    /// 行の曜日（週の始まりの曜日から数える）。1つおきに出す
    private func weekdayName(_ row: Int) -> String {
        guard row % 2 == 1 else { return "" }
        let symbols = ["日", "月", "火", "水", "木", "金", "土"]
        return symbols[(Calendar.current.firstWeekday - 1 + row) % 7]
    }

    private func level(_ chars: Int, top: Int) -> Int {
        guard chars > 0 else { return 0 }
        return min(4, 1 + Int(Double(chars) / Double(top) * 3.999))
    }

    private func color(_ level: Int) -> Color {
        level == 0 ? Color.primary.opacity(0.07) : DashColor.heat.opacity([0, 0.3, 0.5, 0.75, 1][level])
    }

    private func cell(_ chars: Int, top: Int) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(color(level(chars, top: top)))
            .aspectRatio(1, contentMode: .fit).frame(maxWidth: 15)
    }
}

// MARK: よく使うアプリ

private struct TopApps: View {
    let stats: HistoryStats
    let entries: [HistoryEntry]

    var body: some View {
        let apps = Array(stats.byApp.prefix(5))
        let top = max(apps.first?.value ?? 0, 1)
        // 名前からアイコンを探すための識別子（履歴に残っているもの）
        let ids = Dictionary(entries.compactMap { e in e.appID.map { (e.appTitle, $0) } }, uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 9) {
            if apps.isEmpty {
                Text("まだありません").foregroundStyle(.secondary)
            }
            ForEach(apps) { app in
                HStack(spacing: 10) {
                    AppIconView(bundleID: ids[app.name], size: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(app.name).lineLimit(1)
                            Spacer()
                            Text(Show.chars(app.value)).font(DashFont.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.07))
                                Capsule().fill(DashColor.hero)
                                    .frame(width: max(6, proxy.size.width * CGFloat(app.value) / CGFloat(top)))
                            }
                        }
                        .frame(height: 5)
                    }
                }
            }
        }
    }
}

struct AppIconView: View {
    let bundleID: String?
    let size: CGFloat

    var body: some View {
        if let image = AppIcons.icon(bundleID) {
            Image(nsImage: image).resizable().frame(width: size, height: size)
        } else {
            Image(systemName: "app.dashed").font(.system(size: size * 0.7)).foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}

// MARK: この Mac の中だけ

private struct PrivacyCard: View {
    @ObservedObject var model: MainModel
    @ObservedObject var settings: SettingsModel

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: DashFont.size(22), weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DashColor.green.gradient))
            VStack(alignment: .leading, spacing: 5) {
                Text("すべてこの Mac の中").font(DashFont.headline)
                HStack(spacing: 8) {
                    chip("履歴", model.historyState, warn: false)
                    chip("録音の保存", model.recordingsState, warn: settings.saveRecordings)
                }
            }
            Spacer()
            Button("変える") { model.onOpenSettings(.data) }
        }
        .padding(14)
        .background(CardBackground())
    }

    private func chip(_ title: String, _ value: String, warn: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            Text(value).foregroundStyle(warn ? DashColor.orange : Color.primary)
        }
        .font(DashFont.caption)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill((warn ? DashColor.orange : Color.primary).opacity(0.08)))
    }
}

// MARK: 最近の入力

private struct RecentCard: View {
    let entry: HistoryEntry

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AppIconView(bundleID: entry.appID, size: 30)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.appTitle).font(DashFont.callout.weight(.medium)).lineLimit(1)
                    Text(Show.time(entry.time)).font(DashFont.caption).foregroundStyle(.secondary).monospacedDigit()
                    if let instruction = entry.instruction {
                        Label(instruction, systemImage: "wand.and.stars").font(DashFont.caption)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .foregroundStyle(DashColor.heat)
                            .background(Capsule().fill(DashColor.heat.opacity(0.12)))
                    }
                    Spacer()
                    Text(Show.chars(entry.chars)).font(DashFont.caption).foregroundStyle(.tertiary).monospacedDigit()
                }
                Text(entry.text).lineLimit(2).foregroundStyle(.primary.opacity(0.85))
            }
        }
        .padding(12)
        .background(CardBackground())
    }
}
