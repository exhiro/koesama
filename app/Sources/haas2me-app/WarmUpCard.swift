import SwiftUI

/// 「話してみる」の段で、音声認識の準備ができるまでの待ち時間を見せる札（0.18.0）
/// - 取得中: 「声」の字が下から満ち、帯が光りながら伸び、数字が数え上がる。速さと残りの時間、ひとことが入れ替わる
/// - 読み込み中: 満ちた字がゆっくり明滅し、帯の中を光が往復する
/// - 準備ができた: 印がはずんで「話してみてください」。少しして、試しの欄に替わる（OnboardingModel.celebrating）
/// 前は「音声認識のモデルを取得中です（42%）。終わると試せます」の1行だけで、待っている間に何も起きなかった
/// （利用者:「100% のジューっていう、見てるだけで気持ちいいアニメーションで、ユーザーを楽しませてほしい」）
struct WarmUpCard: View {
    @ObservedObject var library: ModelLibrary
    let engineReady: Bool
    /// 小さい形（モデルの段用）: 字を小さく、モデルごとの割合の行は出さない（行ごとの割合はモデルの一覧に出ている）
    var compact = false
    @StateObject private var state = WarmUpState()  // このビルド環境では @State が使えないため
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Phase { case download, loading, ready }

    /// 一続きの取得のモデル（音声認識を先に）。0.18.2 から、音声認識と Gemma を同時に取得する
    private var specs: [ModelSpec] {
        ModelCatalog.all.filter { library.batch[$0.id] != nil }.sorted { a, _ in a.id == ModelCatalog.japanese.id }
    }
    /// 音声認識が済んで、Gemma だけ残っている
    private var isLLM: Bool { library.active[ModelCatalog.japanese.id] == nil }

    private var phase: Phase {
        if library.isBusy { return .download }
        if !engineReady { return .loading }
        return .ready
    }

    // 待っている間に入れ替わるひとこと（4.5秒ごと）。プライバシーの約束も混ぜる（利用者:「あなたの声は、あなただけの物、みたいな説明表示に追加して」）
    static let llmMessages = [
        "整えのモデルを取得しています",
        "あなたの声は、インターネットに出ません",
        "句読点と言い回しを整える係を呼んでいます",
        "同じ読みの言葉、日本語には多いですよね",
        "あなたの声は、あなただけのもの",
        "もうちょっとお待ちください",
        "整えも、この Mac の中だけで動きます",
    ]
    static let messages = [
        "もうちょっとお待ちください",
        "あなたの声は、インターネットに出ません",
        "日本語の耳を用意しています",
        "日本語って、ちょっと難しいよね",
        "だから、日本語のためだけに作りました",
        "あなたの声は、あなただけのもの",
        "取るのは最初の1回だけです",
        "録音も文字も、この Mac の外に送りません",
        "終わったら、キーを押して話してみてください",
    ]

    var body: some View {
        HStack(spacing: 18) {
            glyph.frame(width: compact ? 50 : 62, height: compact ? 50 : 62)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.headline)
                        .id(title)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    Spacer(minLength: 8)
                    if phase == .download {
                        Text("\(Int((state.shown * 100).rounded(.down)))%")
                            .font(.system(size: compact ? 20 : 26, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText(value: state.shown))
                    }
                }
                bar.frame(height: 10)
                if phase == .download, !compact {
                    // モデルごとの割合（同時に取得しているので、両方を並べる）
                    HStack(spacing: 12) {
                        ForEach(specs, id: \.id) { spec in
                            let value = library.batch[spec.id] ?? 0
                            HStack(spacing: 4) {
                                Image(systemName: value >= 1 ? "checkmark.circle.fill" : "arrow.down.circle")
                                    .foregroundStyle(value >= 1 ? Self.deep : Color.secondary)
                                Text("\(spec.tier == nil ? "音声認識" : spec.name) \(Int(value * 100))%")
                            }
                        }
                    }
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .transaction { $0.animation = nil }
                }
                // 数字は毎回すぐ書き換える（動きを付けると、前の数字と重なって二重に見えた）
                Text(detail)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .transaction { $0.animation = nil }
            }
        }
        .padding(compact ? 12 : 16)
        .frame(minHeight: compact ? 0 : 128)
        .background(RoundedRectangle(cornerRadius: 14).fill(Self.deep.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Self.deep.opacity(0.3)))
        .onAppear { state.start(progress: library.batchProgress) }
        .onDisappear { state.stop() }
        .onChange(of: library.batch) { _, _ in
            state.track(library.batchProgress, size: library.batchSize, animate: !reduceMotion)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: title)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        switch phase {
        case .download:
            let list = isLLM ? Self.llmMessages : Self.messages
            return list[state.messageIndex % list.count]
        case .loading: return "耳と整えを準備しています"
        case .ready: return "準備ができました"
        }
    }

    private var detail: String {
        switch phase {
        case .download:
            let size = max(library.batchSize, 1)
            var parts = ["\(ModelLibrary.text(Int64(Double(size) * state.shown))) / \(ModelLibrary.text(size))"]
            if let speed = state.bytesPerSecond, speed > 0 {
                parts.append("\(ModelLibrary.text(Int64(speed)))/秒")
                let left = Double(size) * (1 - state.shown) / speed
                parts.append("残り \(Self.duration(left))")
            }
            return parts.joined(separator: " ・ ")
        case .loading: return "モデルを読み込んでいます（数秒〜数十秒）"
        case .ready: return "キーを押して、話してみてください"
        }
    }

    static func duration(_ seconds: Double) -> String {
        let s = max(1, Int(seconds.rounded()))
        if s < 60 { return "約\(s)秒" }
        if s < 3600 { return "約\(s / 60)分\(s % 60 >= 30 ? "半" : "")" }
        return "約\(s / 3600)時間\((s % 3600) / 60)分"
    }

    // MARK: 「声」の字

    private var glyph: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || phase == .ready)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let fill: Double = phase == .download ? state.shown : 1
            let pulse = phase == .loading && !reduceMotion ? 0.72 + 0.28 * (0.5 + 0.5 * sin(t * 2.6)) : 1
            ZStack {
                KoeShape().fill(Self.leaf.opacity(0.22))  // まだ満ちていない所（暗い表示でも字の形が見えるように、灰色でなく若草の薄い色）
                KoeShape()
                    .fill(LinearGradient(colors: [Self.leaf, Self.deep], startPoint: .top, endPoint: .bottom))
                    .opacity(pulse)
                    .mask(alignment: .bottom) {
                        GeometryReader { box in
                            VStack(spacing: 0) {
                                Spacer(minLength: 0)
                                Rectangle().frame(height: box.size.height * fill)
                            }
                        }
                    }
                if phase == .ready {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 24, weight: .bold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Self.deep)
                        .offset(x: 26, y: 24)
                        .transition(.scale(scale: 0.2).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.55), value: phase == .ready)
        }
    }

    // MARK: 帯

    private var bar: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion || phase == .ready)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            GeometryReader { box in
                let width = box.size.width
                let filled: Double = phase == .download ? state.shown : 1
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.16))
                    Capsule()
                        .fill(LinearGradient(colors: [Self.leaf, Self.deep], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(10, width * filled))
                        .overlay(alignment: .leading) {
                            if !reduceMotion, phase != .ready {
                                // 伸びた所を、光が左から右へ走り続ける
                                let sweep = phase == .loading ? 1.6 : 1.1
                                let x = (t.truncatingRemainder(dividingBy: sweep) / sweep) * (width * filled + 80) - 60
                                LinearGradient(colors: [.white.opacity(0), .white.opacity(0.55), .white.opacity(0)],
                                               startPoint: .leading, endPoint: .trailing)
                                    .frame(width: 60)
                                    .offset(x: x)
                            }
                        }
                        .clipShape(Capsule())
                        .shadow(color: Self.leaf.opacity(phase == .download ? 0.55 : 0.3), radius: 6)
                }
            }
        }
    }

    static let leaf = Color(red: 122 / 255, green: 210 / 255, blue: 170 / 255)
    static let deep = Color(red: 46 / 255, green: 160 / 255, blue: 140 / 255)
}

/// 札の動きの状態（表示用の進み具合、速さ、ひとことの入れ替え）
final class WarmUpState: ObservableObject {
    @Published var shown = 0.0
    @Published var messageIndex = 0
    @Published var bytesPerSecond: Double?
    private var samples: [(Date, Double)] = []
    private var timer: Timer?

    func start(progress: Double) {
        shown = progress
        samples = [(Date(), progress)]
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 4.5, repeats: true) { [weak self] _ in
            self?.messageIndex += 1
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func track(_ progress: Double, size: Int64, animate: Bool) {
        if animate {
            withAnimation(.easeOut(duration: 0.45)) { shown = progress }
        } else {
            shown = progress
        }
        // 速さは、直近の8秒の進み具合から
        let now = Date()
        samples.append((now, progress))
        samples.removeAll { now.timeIntervalSince($0.0) > 8 }
        if let first = samples.first, now.timeIntervalSince(first.0) > 1.5, progress > first.1 {
            bytesPerSecond = (progress - first.1) * Double(size) / now.timeIntervalSince(first.0)
        }
    }

    deinit { timer?.invalidate() }
}

extension WarmUpCard {
    /// 見た目の確認用（--warmupcheck）: 3つの形を、画面に出さずに描いて画像にする
    static func snapshots(library: ModelLibrary, out: String) -> Bool {
        var ok = true
        let llm = ModelCatalog.downloadable.first { $0.tier != nil }?.id ?? ""
        let both: [String] = [ModelCatalog.japanese.id, llm]
        let cases: [(String, [String], [Double], Bool)] = [
            ("download", both, [0.62, 0.31], false), ("llm", both, [1, 0.55], false), ("loading", [], [], false), ("ready", [], [], true)]
        for (name, ids, values, ready) in cases {
            library.previewDownloading(ids, progress: values)
            let host = NSHostingController(rootView: WarmUpCard(library: library, engineReady: ready).frame(width: 560, height: 128).padding(20).background(Color(white: 0.97)).environment(\.colorScheme, .light))
            let window = NSWindow(contentViewController: host)
            window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
            window.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.9))
            guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { ok = false; continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            window.orderOut(nil)
            let image = NSImage(size: view.bounds.size)
            image.lockFocus()
            NSColor(white: 0.97, alpha: 1).setFill()
            NSRect(origin: .zero, size: view.bounds.size).fill()
            rep.draw(in: NSRect(origin: .zero, size: view.bounds.size))
            image.unlockFocus()
            if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                ok = ((try? png.write(to: URL(fileURLWithPath: "\(out)-\(name).png"))) != nil) && ok
            } else { ok = false }
        }
        return ok
    }
}
