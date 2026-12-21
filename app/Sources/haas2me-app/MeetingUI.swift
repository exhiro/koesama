import Combine
import AppKit
import SwiftUI

// 会議・面談の録音の画面（2.0.0b11）: メインの窓の「録音」と、録音中の小窓。
// 小窓は録れているかを知らせるためのもの。
// 画面共有と録画には映さない。暗号化していることは出さない

/// 画面の状態（@State が使えないので、ここに置く）
final class MeetingPageModel: ObservableObject {
    static let shared = MeetingPageModel()
    @Published var title = ""
    @Published var askConsent = false
    @Published var selected: UUID?
    @Published var confirmDelete: MeetingSession?
    @Published var editingTitle = ""
    /// 小窓で、自分と相手の波形をたたんでいるか（次の録音でも同じに）
    @Published var panelCollapsed = UserDefaults.standard.bool(forKey: "meetingPanelCollapsed") {
        didSet { UserDefaults.standard.set(panelCollapsed, forKey: "meetingPanelCollapsed") }
    }
}

struct MeetingPage: View {
    @ObservedObject var meeting = MeetingRecorder.shared
    @ObservedObject var ui = MeetingPageModel.shared
    @ObservedObject var player = MeetingPlayer.shared
    let openChat: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if meeting.busy { MeetingStatusCard(meeting: meeting, compact: false) } else { startCard }
                if !meeting.message.isEmpty { Label(meeting.message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                if let session = shownSession { sessionCard(session) }
                if !meeting.sessions.isEmpty { listCard }
                notes
            }
            .padding(.horizontal, 24).padding(.bottom, 24)
        }
        .onAppear { meeting.reload() }
        .alert("録音することについて、相手の同意を取りましたか？", isPresented: $ui.askConsent) {
            Button("録音を始める") {
                // 確認が閉じてから始める（初めての時の「システムオーディオの録音」の許可が、確認と重ならないように）
                let title = ui.title
                ui.title = ""
                ui.selected = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    meeting.start(title: title)
                    if meeting.busy { MeetingPanel.shared.show() }
                }
            }
            Button("やめる", role: .cancel) {}
        } message: {
            Text("会議や面談を録音する時は、始める前に相手に伝えて、同意を取ってください。")
        }
        .alert("この録音を消しますか？", isPresented: Binding(get: { ui.confirmDelete != nil }, set: { if !$0 { ui.confirmDelete = nil } })) {
            Button("消す", role: .destructive) {
                if let session = ui.confirmDelete { if player.sessionID == session.id { player.close() }; meeting.delete(session); if ui.selected == session.id { ui.selected = nil } }
                ui.confirmDelete = nil
            }
            Button("やめる", role: .cancel) { ui.confirmDelete = nil }
        } message: {
            Text("音声も文字起こしも消えます。元には戻せません。")
        }
    }

    private var shownSession: MeetingSession? {
        if meeting.busy { return nil }
        if let id = ui.selected { return meeting.sessions.first { $0.id == id } }
        return nil
    }

    private var startCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "record.circle").font(.system(size: 28, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.red.gradient))
                VStack(alignment: .leading, spacing: 4) {
                    Text("会議や面談を録音する").font(.title3.weight(.semibold))
                    Text("自分の声（マイク）と、相手の声（この Mac から出る音）を分けて録り、話し手つきで文字にします。").font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                TextField("題名（空なら日時）", text: $ui.title).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                Button("録音を始める") { ui.askConsent = true }.buttonStyle(.borderedProminent).controlSize(.large).tint(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(CardBackground())
    }

    private func sessionCard(_ session: MeetingSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("題名", text: Binding(get: { session.title }, set: { meeting.rename(session, to: $0) }))
                    .textFieldStyle(.plain).font(.headline)
                Spacer()
                Button("閉じる") { player.close(); ui.selected = nil }
            }
            HStack(spacing: 12) {
                Text("\(Show.day(session.started)) \(Show.time(session.started))")
                Text("\(max(1, Int((session.seconds / 60).rounded())))分")
                if session.audioDeleted { Text("音声は消しました（文字起こしだけ）") }
                if session.interrupted { Text("途中で止まった録音").foregroundStyle(.orange) }
            }
            .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button { openChat(summaryRequest(session)) } label: { Label("要約する", systemImage: "text.badge.star") }
                    .disabled(session.segments.isEmpty)
                Button { meeting.exportText(session) } label: { Label("文字起こしを書き出す…", systemImage: "square.and.arrow.up") }
                Button { meeting.exportAudio(session) } label: { Label("音声を書き出す…", systemImage: "waveform") }.disabled(session.audioDeleted)
                if session.interrupted && !session.audioDeleted {
                    Button { meeting.retranscribe(session) } label: { Label("文字起こしし直す", systemImage: "arrow.clockwise") }
                }
                Spacer()
                Button(role: .destructive) { ui.confirmDelete = session } label: { Image(systemName: "trash") }.help("消す")
            }
            if !session.audioDeleted { MeetingPlayerBar(player: player, session: session) }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if session.segments.isEmpty {
                        Text(session.interrupted ? "文字起こしがありません。「文字起こしし直す」で、残っている音声から文字にします。" : "文字にできる声がありませんでした。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Self.turns(session), id: \.start) { turn in
                        HStack(alignment: .top, spacing: 10) {
                            // 時刻を押すと、そこから聞く
                            Button { if !session.audioDeleted { player.open(session); player.seek(turn.start); player.play() } } label: {
                                Text(MeetingStatusCard.clock(turn.start)).font(.caption.monospacedDigit())
                                    .foregroundStyle(session.audioDeleted ? Color.secondary : Color.accentColor)
                            }
                            .buttonStyle(.plain).frame(width: 48, alignment: .leading).help(session.audioDeleted ? "" : "ここから聞く")
                            Text(turn.track == 0 ? "自分" : "相手").font(.caption.weight(.semibold))
                                .foregroundStyle(turn.track == 0 ? Color.accentColor : Color.purple).frame(width: 32, alignment: .leading)
                            Text(turn.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(12)
            }
            .frame(minHeight: 260, maxHeight: 420)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
        }
        .padding(16)
        .background(CardBackground())
    }

    /// 同じ話し手が続く区間をまとめる
    static func turns(_ session: MeetingSession) -> [(track: Int, start: Double, text: String)] {
        var out: [(track: Int, start: Double, text: String)] = []
        for segment in session.segments {
            if let last = out.last, last.track == segment.track { out[out.count - 1].text += segment.text } else { out.append((segment.track, segment.start, segment.text)) }
        }
        return out
    }

    private func summaryRequest(_ session: MeetingSession) -> String {
        "次は「\(session.title)」の文字起こしです（話し手は「自分」と「相手」）。要点、決まったこと、次にやることを短くまとめてください。\n\n"
            + MeetingRecorder.transcript(session, times: false)
    }

    private var listCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("録音", systemImage: "tray.full").font(.headline)
                Spacer()
                Picker("音声を残す", selection: Binding(get: { MeetingStore.keepDays }, set: { MeetingStore.keepDays = $0; meeting.objectWillChange.send(); MeetingStore.prune(); meeting.reload() })) {
                    Text("7日").tag(7)
                    Text("30日").tag(30)
                    Text("消さない").tag(0)
                    Text("文字起こし後すぐ消す").tag(-1)
                }
                .fixedSize()
            }
            ForEach(meeting.sessions.prefix(50)) { item in
                HStack {
                    Image(systemName: item.interrupted ? "exclamationmark.circle" : "waveform").foregroundStyle(item.interrupted ? .orange : .secondary)
                    Button(item.title) { ui.selected = item.id }.buttonStyle(.link).lineLimit(1)
                    Spacer()
                    Text("\(Show.day(item.started))  \(max(1, Int((item.seconds / 60).rounded())))分").font(.caption).foregroundStyle(.secondary)
                }
                .font(.callout)
            }
        }
        .padding(16)
        .background(CardBackground())
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("すべてこの Mac の中で処理します。音声はこの Mac だけに置き、選んだ日数が過ぎたら消します（文字起こしは残ります）。")
            Text("イヤホンを使うと、相手の声が自分のマイクに入らず、話し手を正しく分けられます。")
            Text("初めて録音する時は、マイクと「システムオーディオの録音」の許可を求められます。")
            Text("録音の間は、音声認識と整えのモデルをもう1組読み込むため、メモリを多く使います。")
        }
        .font(.footnote).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// 録音中の様子（メインの窓と小窓で同じもの）
struct MeetingStatusCard: View {
    @ObservedObject var meeting: MeetingRecorder
    let compact: Bool
    /// 小窓: 下矢印で自分と相手の波形をたためる（小窓そのものは録音中ずっと出しておく）
    var collapsible = false
    @ObservedObject private var ui = MeetingPageModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if meeting.phase == .finishing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("文字起こしを仕上げています").font(.callout).foregroundStyle(.secondary)
                }
            } else if !(collapsible && ui.panelCollapsed) {
                HStack(spacing: 10) {
                    TrackWave(name: "自分", history: meeting.micHistory, color: Color(red: 0.36, green: 0.62, blue: 1.0), active: meeting.phase == .recording)
                    TrackWave(name: "相手", history: meeting.sysHistory, color: Color(red: 0.74, green: 0.52, blue: 1.0), active: meeting.phase == .recording)
                }
            }
            if !meeting.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(meeting.warnings, id: \.self) { warning in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).padding(.top, 2)
                            Text(warning).font(.caption).fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(Color.orange)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.12)))
            }
            transcript
        }
        .padding(compact ? 14 : 16)
        .background(compact ? AnyView(Color.clear) : AnyView(CardBackground()))
    }

    private var header: some View {
        HStack(spacing: 10) {
            RecordDot(on: meeting.phase == .recording)
            VStack(alignment: .leading, spacing: 0) {
                Text(Self.clock(meeting.elapsed)).font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
                Text(stateText).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            if meeting.phase == .recording || meeting.phase == .paused {
                RoundButton(symbol: meeting.phase == .paused ? "play.fill" : "pause.fill", fill: Color.primary.opacity(0.1), ink: .primary,
                            help: meeting.phase == .paused ? "続ける" : "一時停止") { meeting.pause(meeting.phase == .recording) }
                RoundButton(symbol: "stop.fill", fill: Color.red, ink: .white, help: "止める") { meeting.stop() }
            }
            if collapsible {
                Button { ui.panelCollapsed.toggle() } label: {
                    Image(systemName: ui.panelCollapsed ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 20, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(ui.panelCollapsed ? "自分と相手の音を出す" : "自分と相手の音をたたむ")
            }
        }
    }

    /// 直近の文字起こし。高さは決め打ち（文字が増えても小窓の大きさが変わらないように）。新しい行を下に出し、古い行は上へ流す
    private var transcript: some View {
        VStack(alignment: .leading, spacing: 6) {
            if meeting.latest.isEmpty {
                Text(meeting.phase == .finishing ? "" : "文字は30秒ほど遅れて出ます").font(.caption).foregroundStyle(.tertiary)
            }
            ForEach(meeting.latest) { segment in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(segment.speaker).font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(segment.track == 0 ? Color(red: 0.36, green: 0.62, blue: 1.0) : Color(red: 0.74, green: 0.52, blue: 1.0))
                        .fixedSize()
                    Text(segment.text).font(.caption).lineLimit(2).truncationMode(.head).foregroundStyle(.primary.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .frame(height: 70)
        .clipped()
    }

    /// 1時間までは「12:34」、それより長ければ「1:02:03」
    static func clock(_ seconds: Double) -> String {
        let t = max(0, Int(seconds))
        return t < 3600 ? String(format: "%d:%02d", t / 60, t % 60) : String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
    }

    private var stateText: String {
        switch meeting.phase {
        case .recording: return "録音中"
        case .paused: return "一時停止中"
        case .finishing: return "録音を終えました"
        case .idle: return ""
        }
    }
}

/// 録音中の赤い点（ゆっくり脈打つ）
private struct RecordDot: View {
    let on: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !on)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let pulse = on ? (sin(t * 3) + 1) / 2 : 0
            ZStack {
                Circle().fill(Color.red.opacity(0.25 * pulse)).frame(width: 22, height: 22)
                Circle().fill(on ? Color.red : Color.orange).frame(width: 10, height: 10)
            }
            .frame(width: 22, height: 22)
        }
    }
}

private struct RoundButton: View {
    let symbol: String
    let fill: Color
    let ink: Color
    let help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold)).foregroundStyle(ink)
                .frame(width: 30, height: 30)
                .background(Circle().fill(fill))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// 1つのトラックの、直近の大きさの波形
private struct TrackWave: View {
    let name: String
    let history: [Float]
    let color: Color
    let active: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            HStack(alignment: .center, spacing: 2) {
                ForEach(Array(history.suffix(22).enumerated()), id: \.offset) { _, value in
                    Capsule().fill(color.opacity(active ? 1 : 0.4))
                        .frame(width: 3, height: max(3, CGFloat(value) * 26))
                }
            }
            .frame(height: 28, alignment: .center)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

/// 小窓のすりガラスの背景
private struct PanelBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// 小窓の中身
struct MeetingPanelView: View {
    @ObservedObject var meeting: MeetingRecorder
    var body: some View {
        MeetingStatusCard(meeting: meeting, compact: true, collapsible: true)
            .frame(width: 320)
            .background(PanelBackground())
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// 録音中の小窓。枠なし・すりガラス、常に手前、動かせる、画面共有に映さない。録音中はずっと出しておく（閉じるボタンは無い）
final class MeetingPanel {
    static let shared = MeetingPanel()
    private var panel: NSPanel?
    private var watch: Any?
    private var sizeWatch: AnyCancellable?

    func show() {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 160),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .floating
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.isMovableByWindowBackground = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.sharingType = .none  // 画面共有と録画に映さない
            let host = NSHostingView(rootView: MeetingPanelView(meeting: MeetingRecorder.shared))
            host.sizingOptions = [.intrinsicContentSize]  // fittingSize を中身から出すため（窓の大きさは fit() で合わせる）
            panel.contentView = host
            panel.setContentSize(host.fittingSize)
            if let screen = NSScreen.main {
                let frame = screen.visibleFrame
                panel.setFrameOrigin(NSPoint(x: frame.maxX - panel.frame.width - 20, y: frame.minY + 20))  // 右下
            }
            self.panel = panel
            self.host = host
            // 高さが変わるのは、警告の数・波形をたたむ・仕上げ中の時だけ（文字起こしの欄は決め打ち）。その時に下の端を保って合わせる
            let recorder = MeetingRecorder.shared
            sizeWatch = Publishers.Merge3(
                recorder.$warnings.map { _ in () }.eraseToAnyPublisher(),
                MeetingPageModel.shared.$panelCollapsed.map { _ in () }.eraseToAnyPublisher(),
                recorder.$phase.map { _ in () }.eraseToAnyPublisher()
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in DispatchQueue.main.async { self?.fit() } }
            // 録音が終わったら閉じる
            // 今の値はすぐ流れてくるので飛ばす（始める前に小窓を作ると、その時の「止まっている」で閉じてしまっていた）
            watch = MeetingRecorder.shared.$phase.dropFirst().removeDuplicates().sink { [weak self] phase in
                if phase == .idle { DispatchQueue.main.async { self?.panel?.orderOut(nil) } }
            }
        }
        panel?.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }
    var visible: Bool { panel?.isVisible == true }
    private var host: NSHostingView<MeetingPanelView>?

    /// 中身の高さに合わせる（下の端と右の端はそのまま）
    func fit() {
        guard let panel, let host else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        guard abs(size.height - panel.frame.height) > 0.5 || abs(size.width - panel.frame.width) > 0.5 else { return }
        panel.setFrame(NSRect(x: panel.frame.maxX - size.width, y: panel.frame.minY, width: size.width, height: size.height), display: true)
    }
    /// 確かめ用
    var size: NSSize { panel?.frame.size ?? .zero }
    var contentFits: Bool {
        guard let host, let panel else { return false }
        let need = host.fittingSize
        return abs(need.height - panel.frame.height) < 1 && abs(need.width - panel.frame.width) < 1
    }
    func snapshot(_ out: String) {
        guard let host, let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
    }
}

/// 確かめ用: 画面を PNG に写す（--meetingcheck の MEETING_SNAP）
func renderMeetingSnapshot<V: View>(_ view: V, size: NSSize, out: String) {
    NSApplication.shared.setActivationPolicy(.accessory)
    let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
}

func renderMeetingPanelSnapshot(_ meeting: MeetingRecorder, out: String) {
    renderMeetingSnapshot(MeetingPanelView(meeting: meeting).padding(24).background(LinearGradient(colors: [Color(white: 0.25), Color(red: 0.2, green: 0.3, blue: 0.45)], startPoint: .top, endPoint: .bottom)),
                          size: NSSize(width: 368, height: 280), out: out)
}

/// 録音を聞く帯（書き出さずに、開きながら鳴らす）
struct MeetingPlayerBar: View {
    @ObservedObject var player: MeetingPlayer
    let session: MeetingSession

    private var mine: Bool { player.sessionID == session.id }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                player.open(session)
                player.toggle()
            } label: {
                Image(systemName: mine && player.playing ? "pause.fill" : "play.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30).background(Circle().fill(Color.accentColor))
            }
            .buttonStyle(.plain)
            .help(mine && player.playing ? "止める" : "聞く")
            Text(MeetingStatusCard.clock(mine ? player.position : 0)).font(.caption.monospacedDigit()).frame(width: 44, alignment: .trailing)
            Slider(value: Binding(get: { mine ? player.position : 0 }, set: { player.open(session); player.seek($0) }), in: 0 ... max(1, session.seconds))
                .controlSize(.small)
            Text(MeetingStatusCard.clock(session.seconds)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
            Menu {
                ForEach([Float(1), 1.25, 1.5, 2], id: \.self) { value in
                    Button(value == 1 ? "1倍" : String(format: "%g倍", value)) { player.rate = value }
                }
            } label: {
                Text(player.rate == 1 ? "1倍" : String(format: "%g倍", player.rate)).font(.caption)
            }
            .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(alignment: .bottomLeading) {
            if mine && !player.failed.isEmpty { Text(player.failed).font(.caption).foregroundStyle(.orange).offset(y: 16) }
        }
    }
}
