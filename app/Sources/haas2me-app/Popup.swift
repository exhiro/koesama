import AppKit
import QuartzCore
import ApplicationServices

/// 録音中に出す小さなポップアップ。フォーカスは奪わない。
/// 文字が増えたら折り返して最大 maxLines 行まで伸び、それを超えたら末尾側だけ見せる。
/// 声の波形: 重なった数本の細い曲線が、ゆっくり流れる。声が大きいほど、波が高くなる（話し始める前の「聞いています」の表示）。
final class WaveView: NSView {
    static let size = NSSize(width: 120, height: 24)

    /// 声の大きさ（0〜1）を返す
    var level: () -> CGFloat = { 0 }
    private var loud: CGFloat = 0
    private var time = 0.0
    private var timer: Timer?
    /// 重ねる曲線: 波の細かさ、流れる速さ、高さの割合、濃さ、線の太さ
    private static let lines: [(frequency: Double, speed: Double, scale: CGFloat, alpha: CGFloat, width: CGFloat)] = [
        (1.6, 0.9, 1.0, 0.42, 1.4),
        (2.3, -0.6, 0.7, 0.26, 1.1),
        (3.1, 0.4, 0.45, 0.16, 1.0),
    ]

    override var intrinsicContentSize: NSSize { Self.size }

    func start() {
        guard timer == nil else { return }
        loud = 0
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// 1コマ進める。声の大きさは、ゆっくり追いかける（せわしなく動かさない）。
    func tick() {
        time += 1.0 / 30
        let target = max(0, min(1, level() * 1.8))
        loud += (target - loud) * (target > loud ? 0.25 : 0.07)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let mid = bounds.midY
        // 黙っている間も、小さな波がゆっくり流れる
        let amplitude = (bounds.height / 2 - 1) * (0.14 + 0.86 * loud)
        for line in Self.lines {
            let path = NSBezierPath()
            let steps = 60
            for step in 0...steps {
                let u = Double(step) / Double(steps)  // 0〜1（左端〜右端）
                let envelope = pow(sin(u * .pi), 1.6)  // 両端は細く、まんなかが高い
                let wave = sin(u * .pi * 2 * line.frequency + time * line.speed * 2.2)
                let point = NSPoint(
                    x: bounds.minX + bounds.width * CGFloat(u),
                    y: mid + amplitude * line.scale * CGFloat(envelope * wave))
                step == 0 ? path.move(to: point) : path.line(to: point)
            }
            path.lineWidth = line.width
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            NSColor.labelColor.withAlphaComponent(line.alpha).setStroke()
            path.stroke()
        }
    }
}

final class Popup {
    /// 小窓を出す場所（0.14.0。利用者:「アプリごとに位置が変わるのがいらつく。中央下に固定、をデフォルトに」）
    enum Place: String, CaseIterable {
        case bottom, caret
        static let key = "popupPlace"
        static var current: Place { Place(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .bottom }
        var title: String {
            switch self {
            case .bottom: "画面の下中央（いつも同じ場所）"
            case .caret: "文字カーソルのそば"
            }
        }
    }

    private enum Anchor {
        case top(left: CGFloat, top: CGFloat)  // カーソルの下: 上端を固定して下へ伸びる
        case bottom(left: CGFloat, bottom: CGFloat)  // カーソルの上: 下端を固定して上へ伸びる
        case bottomCentered(midX: CGFloat, bottom: CGFloat)  // 画面の下中央
    }

    private let panel: NSPanel
    private let label = NSTextField(wrappingLabelWithString: "")
    private let wave = WaveView()
    private let tagLabel = NSTextField(labelWithString: "")  // 話し始める前に出す、言語の名前
    /// 録音中だけ上に出す1行（0.10.0）: 入力先のアプリのアイコン、いまのモード、整えの設定
    struct Context: Equatable {
        var icon: NSImage?
        var text: String
    }
    /// 次に出す時から使う。録音の外（知らせなど）では nil にしておく
    var context: Context?
    private let contextIcon = NSImageView()
    private let contextLabel = NSTextField(labelWithString: "")
    private var labelTop: NSLayoutConstraint!
    private static let contextHeight: CGFloat = 22  // 1行の高さ（字 15 と、下の本文との間 7）
    private var headerHeight: CGFloat { context == nil ? 0 : Self.contextHeight }
    /// 声の大きさ（0〜1）を返す（波形の表示に使う）
    var level: () -> CGFloat {
        get { wave.level }
        set { wave.level = newValue }
    }
    private let maxWidth: CGFloat = 480
    private let maxLines = 5
    private let padX: CGFloat = 16
    private let padY: CGFloat = 12
    private var anchor = Anchor.bottomCentered(midX: 0, bottom: 0)
    private var screenFrame = NSRect.zero
    /// 最後に出したときの左上の角（待ちの表示を同じ場所に出すため）
    private(set) var lastTopLeft: NSPoint?
    private var generation = 0  // 表示・非表示のたびに進める（消えるアニメーションの後始末が古いものか見分ける）

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: maxWidth, height: 44),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true
        panel.contentView = background

        label.font = .systemFont(ofSize: 15)
        label.textColor = .labelColor
        label.lineBreakMode = .byCharWrapping
        label.maximumNumberOfLines = 0  // 行数の上限は fit で管理する（任せると末尾側が切られる）
        label.isSelectable = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.wantsLayer = true
        label.layerUsesCoreImageFilters = true  // 霧の消え方で文字をぼかすため
        background.addSubview(label)
        labelTop = label.topAnchor.constraint(equalTo: background.topAnchor, constant: padY)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: padX),
            label.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -padX),
            labelTop,
        ])
        contextIcon.imageScaling = .scaleProportionallyUpOrDown
        contextIcon.isHidden = true
        background.addSubview(contextIcon)
        contextLabel.font = .systemFont(ofSize: 11, weight: .medium)
        contextLabel.textColor = .secondaryLabelColor
        contextLabel.lineBreakMode = .byTruncatingTail
        contextLabel.isSelectable = false
        contextLabel.isHidden = true
        background.addSubview(contextLabel)
        wave.isHidden = true
        background.addSubview(wave)
        tagLabel.isHidden = true
        tagLabel.isSelectable = false
        background.addSubview(tagLabel)
    }

    /// 話し始める前の表示: 言語の名前（明朝）と、声に合わせて動く波形。
    /// 枠の高さは、文字が1行出たときと同じにする（話し始めた瞬間に高さが変わらないように）。
    func showListening(tag: String) {
        badge = nil
        let body = textSize("あ", width: maxWidth - 2 * padX).height + 2 * padY
        let height = body + headerHeight
        label.stringValue = ""
        // 細めの明朝を、淡い色で、字の間を少し空けて置く
        let font = ["HiraMinProN-W3", "YuMin-Medium"].lazy.compactMap { NSFont(name: $0, size: 13) }.first ?? .systemFont(ofSize: 13, weight: .light)
        tagLabel.attributedStringValue = NSAttributedString(
            string: tag, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor, .kern: 1.6])
        tagLabel.sizeToFit()
        let tagSize = tagLabel.frame.size
        let gap: CGFloat = 14
        var width = padX + ceil(tagSize.width) + gap + WaveView.size.width + padX
        if context != nil { width = max(width, 300) }  // 上の1行が読める幅
        present(width: width, height: height)
        // 文字も波形も、枠の上下のまんなかに置く。明朝は字の下に余白が多いので、見た目がまんなかに来るよう少し下げる
        tagLabel.frame = NSRect(
            x: padX, y: ((body - tagSize.height) / 2).rounded() - 1, width: ceil(tagSize.width), height: tagSize.height)
        wave.frame = NSRect(
            x: width - padX - WaveView.size.width, y: ((body - WaveView.size.height) / 2).rounded(),
            width: WaveView.size.width, height: WaveView.size.height)
        tagLabel.isHidden = false
        wave.isHidden = false
        wave.start()
    }

    private func stopWave() {
        wave.stop()
        wave.isHidden = true
        tagLabel.isHidden = true
    }

    private var badge: String?  // 本文の下に出す指示の札（fit が使う）

    /// 本文と、あれば指示の行（「> 指示」、少し薄い色）を組み立てる。
    private func compose(_ text: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        let out = NSMutableAttributedString(
            string: text,
            attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
        guard let badge else { return out }
        let line = NSMutableParagraphStyle()
        line.lineBreakMode = .byTruncatingTail
        line.paragraphSpacingBefore = text.isEmpty ? 0 : 4
        out.append(NSAttributedString(
            string: (text.isEmpty ? "" : "\n") + "> " + badge,
            attributes: [
                .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: line,
            ]))
        return out
    }

    private func textSize(_ text: String, width: CGFloat) -> NSSize {
        label.attributedStringValue = compose(text)
        return label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
    }

    /// 表示する文字と大きさ。maxLines 行に収まらなければ、先頭を削って末尾側を見せる。
    func fit(_ text: String) -> (shown: String, size: NSSize, lineHeight: CGFloat) {
        let textWidth = maxWidth - 2 * padX
        let held = badge
        badge = nil
        let lineHeight = textSize("あ", width: textWidth).height
        badge = held
        let limit = lineHeight * CGFloat(maxLines + (badge == nil ? 0 : 1)) + 7
        var shown = text.count > 400 ? "…" + text.suffix(400) : text
        var size = textSize(shown, width: textWidth)
        while size.height > limit, shown.count > 8 {
            shown = "…" + shown.dropFirst(5)
            size = textSize(shown, width: textWidth)
        }
        return (shown, size, lineHeight)
    }

    /// badge: 本文の下に「> 指示」として出す指示の名前。
    /// dust: 合言葉が通じた瞬間に渡す。full はそれまで出していた文章、word はその中の合言葉。合言葉が塵になって消える。
    func show(_ text: String, badge: String? = nil, dust: (full: String, word: String)? = nil) {
        let dustRect = dust.flatMap { wordRect(of: $0.word, in: $0.full) }
        self.badge = badge
        stopWave()
        let (_, size, _) = fit(text)  // label には fit が最後に測った文字が入っている
        let width = maxWidth  // 幅は固定。増えた文字は下の行へ送る
        let height = size.height + 2 * padY + headerHeight
        present(width: width, height: height)
        if let dust, let dustRect { scatter(dust.word, from: dustRect) }
    }

    /// 決めた大きさで、出す場所（カーソルの下など）に窓を置く。
    private func present(width: CGFloat, height: CGFloat) {
        if !panel.isVisible || panel.alphaValue < 1 {
            (anchor, screenFrame) = Self.place()
        }
        var frame = NSRect(x: 0, y: 0, width: width, height: height)
        switch anchor {
        case .top(let left, let top):
            frame.origin = NSPoint(x: left, y: top - height)
        case .bottom(let left, let bottom):
            frame.origin = NSPoint(x: left, y: bottom)
        case .bottomCentered(let midX, let bottom):
            frame.origin = NSPoint(x: midX - width / 2, y: bottom)
        }
        // 画面からはみ出さないように寄せる
        frame.origin.x = max(min(frame.origin.x, screenFrame.maxX - width - 8), screenFrame.minX + 8)
        frame.origin.y = min(max(frame.origin.y, screenFrame.minY + 8), screenFrame.maxY - height - 8)
        generation += 1
        resetEffects()
        layOutContext(width: width, height: height)
        lastTopLeft = NSPoint(x: frame.minX, y: frame.maxY)
        panel.setFrame(frame, display: true)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// 上の1行を置く（無ければ隠して、本文を元の位置へ）
    private func layOutContext(width: CGFloat, height: CGFloat) {
        guard let context else {
            contextIcon.isHidden = true
            contextLabel.isHidden = true
            labelTop.constant = padY
            return
        }
        let iconSize: CGFloat = 15
        let top = height - padY + 1  // 上の余白を少し詰める
        contextIcon.image = context.icon
        contextIcon.isHidden = context.icon == nil
        contextIcon.frame = NSRect(x: padX, y: top - iconSize, width: iconSize, height: iconSize)
        let left = padX + (context.icon == nil ? 0 : iconSize + 6)
        contextLabel.stringValue = context.text
        contextLabel.sizeToFit()
        let labelHeight = contextLabel.frame.height
        contextLabel.frame = NSRect(
            x: left, y: top - iconSize / 2 - labelHeight / 2, width: width - left - padX, height: labelHeight)
        contextLabel.isHidden = false
        labelTop.constant = padY + Self.contextHeight
    }

    /// 確認用: 波形の表示を、声の大きさの見本を流した状態で画像にする。
    func waveSnapshot(tag: String, levels: [CGFloat]) -> NSImage? {
        var index = 0
        level = { defer { index += 1 }; return levels[index % levels.count] }
        showListening(tag: tag)
        wave.stop()
        for _ in 0..<levels.count { wave.tick() }
        guard let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        panel.orderOut(nil)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    /// それまでの表示（札なし）の中で、word が書かれていた場所（文字の領域の左上を原点、下向き）。
    private func wordRect(of word: String, in full: String) -> NSRect? {
        guard panel.isVisible, !word.isEmpty else { return nil }
        let held = badge
        badge = nil
        defer { badge = held }
        let (shown, _, _) = fit(full)
        let range = (shown as NSString).range(of: word, options: .backwards)
        guard range.location != NSNotFound else { return nil }
        let storage = NSTextStorage(attributedString: compose(shown))
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: maxWidth - 2 * padX, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 2  // NSTextField の文字の左右の余白と同じ
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        // 折り返していたら、最後の行の分だけを使う
        var last = NSRect.zero
        layout.enumerateEnclosingRects(
            forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container
        ) { rect, _ in last = rect }
        return last.isEmpty ? nil : last
    }

    private var dustLayers: [CALayer] = []

    /// 合言葉の文字が、右上へ流れる細かい粒になって消える（0.8秒ほど）。
    private func scatter(_ word: String, from rect: NSRect) {
        guard let host = panel.contentView?.layer else { return }
        clearDust()
        let bounds = host.bounds
        // 文字の領域は上から padY。レイヤーは下が原点
        let frame = NSRect(x: padX + rect.minX, y: bounds.height - padY - rect.maxY, width: rect.width, height: rect.height)
        let color = NSColor.labelColor.usingColorSpace(.deviceRGB) ?? .white
        let scale = panel.backingScaleFactor

        // 文字そのものの名残: 少し右上へ動きながら薄れる
        let ghost = CATextLayer()
        ghost.string = NSAttributedString(
            string: word, attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: color])
        ghost.contentsScale = scale
        ghost.frame = frame.insetBy(dx: -2, dy: -1)
        ghost.opacity = 0
        host.addSublayer(ghost)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.9
        fade.toValue = 0
        let drift = CABasicAnimation(keyPath: "position")
        drift.byValue = NSValue(point: NSPoint(x: 6, y: 3))
        let group = CAAnimationGroup()
        group.animations = [fade, drift]
        group.duration = 0.32
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ghost.add(group, forKey: "dust")

        // 粒
        let emitter = CAEmitterLayer()
        emitter.emitterShape = .rectangle
        emitter.emitterMode = .surface
        emitter.emitterPosition = CGPoint(x: frame.midX, y: frame.midY)
        emitter.emitterSize = CGSize(width: frame.width, height: frame.height * 0.7)
        emitter.frame = bounds
        let cell = CAEmitterCell()
        cell.contents = Self.speck
        cell.contentsScale = scale
        cell.color = color.cgColor
        cell.birthRate = Float(min(max(frame.width * 7, 120), 700))
        cell.lifetime = 0.6
        cell.lifetimeRange = 0.3
        cell.velocity = 26
        cell.velocityRange = 20
        cell.emissionLongitude = .pi / 7  // 右上へ
        cell.emissionRange = .pi / 3
        cell.yAcceleration = 22
        cell.xAcceleration = 12
        cell.alphaRange = 0.4
        cell.alphaSpeed = -1.5
        cell.scale = 0.55
        cell.scaleRange = 0.3
        cell.scaleSpeed = -0.35
        emitter.emitterCells = [cell]
        emitter.beginTime = CACurrentMediaTime()
        host.addSublayer(emitter)
        dustLayers = [ghost, emitter]
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { emitter.birthRate = 0 }  // 出すのは最初の一瞬だけ
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.dustLayers.first === ghost else { return }
            self.clearDust()
        }
    }

    private func clearDust() {
        dustLayers.forEach { $0.removeFromSuperlayer() }
        dustLayers = []
    }

    /// 粒1つ（やわらかい丸、4pt）。
    private static let speck: CGImage? = {
        let size = 8
        guard let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fillEllipse(in: CGRect(x: 1.5, y: 1.5, width: 5, height: 5))
        return context.makeImage()
    }()

    var windowNumber: Int { panel.windowNumber }

    /// 確認用: 札つきの表示を画像にする。
    func snapshot(_ text: String, badge: String?) -> NSImage? {
        show(text, badge: badge)
        guard let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        panel.orderOut(nil)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    func hide() {
        stopWave()
        clearDust()
        generation += 1
        panel.orderOut(nil)
        resetEffects()
    }

    /// 話し終わったときの、プレビューの閉じ方。設定画面で選ぶ。
    enum DismissStyle: String, CaseIterable {
        case mist, float, zip, none

        var title: String {
            switch self {
            case .mist: return "霧のように薄れる"
            case .float: return "ふわっと浮いて消える"
            case .zip: return "すっと縮む"
            case .none: return "演出なし（すぐ消える）"
            }
        }

        static var current: DismissStyle {
            get { DismissStyle(rawValue: UserDefaults.standard.string(forKey: "dismissStyle") ?? "") ?? .mist }
            set { UserDefaults.standard.set(newValue.rawValue, forKey: "dismissStyle") }
        }
    }

    func dismiss(_ style: DismissStyle = .current) {
        guard panel.isVisible else { return }
        wave.stop()  // 動きは止めるが、消えるまで形は残す
        generation += 1
        let mine = generation
        let frame = panel.frame
        var target = frame
        var duration = 0.3
        var timing = CAMediaTimingFunctionName.easeOut
        switch style {
        case .none:
            hide()
            return
        case .zip:
            // 出した位置（カーソル側の角）へ縮む
            target = NSRect(x: frame.minX, y: frame.maxY - 6, width: 24, height: 6)
            if case .top = anchor {} else { target.origin.y = frame.minY }
            duration = 0.16
            timing = .easeIn
        case .float:
            // 大きさはそのまま、少し浮き上がりながら薄くなる
            target.origin.y += 12
            duration = 0.32
        case .mist:
            // 文字がにじんでぼやけ、全体が少し広がりながらゆっくり薄れる
            target = frame.insetBy(dx: -frame.width * 0.04, dy: -frame.height * 0.10)
            target.origin.y += 6
            duration = 0.55
            blurLabel(to: 9, duration: duration)
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: timing)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.generation == mine else { return }  // 途中で次の表示が始まっていたら何もしない
            self.panel.orderOut(nil)
            self.resetEffects()
        })
    }

    /// 文字をぼかしていく（霧）。
    private func blurLabel(to radius: Double, duration: Double) {
        guard let layer = label.layer, let blur = CIFilter(name: "CIGaussianBlur") else { return }
        blur.name = "mist"
        blur.setValue(0, forKey: kCIInputRadiusKey)
        layer.masksToBounds = false
        layer.filters = [blur]
        let animation = CABasicAnimation(keyPath: "filters.mist.inputRadius")
        animation.fromValue = 0
        animation.toValue = radius
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeIn)
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: "mist")
    }

    private func resetEffects() {
        panel.alphaValue = 1
        label.layer?.removeAnimation(forKey: "mist")
        label.layer?.filters = nil
    }

    /// 出す場所を決める。順に試す:
    /// 1. 文字カーソルのすぐ下（下に余裕がなければ上）。右にはみ出すときは、右端が画面の端に来るよう左へ寄せる
    /// 2. 入力欄が小さければ、その入力欄のすぐ下
    /// 3. 入力中のウィンドウの左下の内側
    /// 4. マウスのある画面の下中央
    private static func place() -> (Anchor, NSRect) {
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        func screen(for rect: NSRect) -> NSRect? {
            NSScreen.screens.first(where: { $0.frame.intersects(rect) })?.visibleFrame
        }
        // 画面の下中央に固定（0.14.0 から、最初の設定）。画面は、入力中の窓のある画面（無ければマウスのある画面）
        if Place.current == .bottom {
            let screen = focusedWindowFrame().flatMap { screen(for: $0) }
                ?? (NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.screens[0]).visibleFrame
            log("ポップアップ[\(app)]: 画面の下中央（固定）")
            return (.bottomCentered(midX: screen.midX, bottom: screen.minY + 80), screen)
        }
        /// 縦は rect のすぐ下（下に余裕がなければ上）、横は left から始める
        func beside(_ rect: NSRect, left: CGFloat, _ screen: NSRect) -> Anchor {
            rect.minY - 6 - 100 >= screen.minY
                ? .top(left: left, top: rect.minY - 6) : .bottom(left: left, bottom: rect.maxY + 6)
        }
        let focused = focusedElement()
        let field = focused.flatMap { frame(of: $0) }
        let window = focusedWindowFrame()
        if let focused, let caret = caretRect(focused), let screen = screen(for: caret) {
            log("ポップアップ[\(app)]: 文字カーソル \(caret) の位置")
            return (beside(caret, left: caret.minX, screen), screen)
        }
        // 高さがほとんど無い入力欄は、見えない所に置かれた受け口（Google ドキュメントなど）なので、目印にしない
        if let field, field.height >= 8, field.height <= 120, let screen = screen(for: field) {
            log("ポップアップ[\(app)]: カーソル位置は取れず、入力欄 \(field) の下")
            return (beside(field, left: field.minX, screen), screen)
        }
        if let window, let screen = screen(for: window) {
            log("ポップアップ[\(app)]: カーソル位置は取れず、ウィンドウ \(window) の左下")
            return (.bottom(left: window.minX + 24, bottom: max(window.minY, screen.minY) + 24), screen)
        }
        let mouse = NSEvent.mouseLocation
        let screen = (NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.screens[0]).visibleFrame
        log("ポップアップ[\(app)]: 何も取れず、マウスのある画面の下中央")
        return (.bottomCentered(midX: screen.midX, bottom: screen.minY + 80), screen)
    }

    /// 送った後の印（0.10.0）を置く所: 文字カーソルの右（入れた文章の終わり）。取れなければ入力欄・窓の右下
    /// 返すのは印の中心と、その画面の使える範囲
    /// 印の中心: カーソルの行の下（行に重ならないよう、印の上端が行の下端より少し下）、カーソルの少し右（0.12.6。
    /// 前は行の高さの真ん中で、メモなどでは上下の行の文字に重なって、入れた文字が読めなかった）
    static func markCenter(below caret: NSRect) -> NSPoint {
        NSPoint(x: caret.maxX + 6, y: caret.minY - AfterMark.size / 2 - 3)
    }

    static func markSpot(fallback: NSPoint? = nil, typed: String = "") -> (center: NSPoint, screen: NSRect) {
        func screen(for rect: NSRect) -> NSRect? {
            NSScreen.screens.first(where: { $0.frame.intersects(rect) })?.visibleFrame
        }
        var focused = focusedElement()
        // カーソルの位置が取れない時: Electron のアプリなら教えてくれるよう頼んで、もう一度
        if focused.flatMap({ caretRect($0) }) == nil, enableManualAccessibility() { focused = focusedElement() }
        if let focused, let caret = caretRect(focused), let screen = screen(for: caret) {
            return (markCenter(below: caret), screen)
        }
        // ターミナル: 位置は教えないが、画面の文字は升目どおりに教えるので、入れた文の終わりの升から位置を割り出す（0.12.5）
        if let focused, !typed.isEmpty, let caret = terminalCaret(focused, typed: typed), let screen = screen(for: caret) {
            return (markCenter(below: caret), screen)
        }
        if let fallback, let screen = screen(for: NSRect(origin: fallback, size: NSSize(width: 1, height: 1))) {
            return (fallback, screen)
        }
        if let field = focused.flatMap({ frame(of: $0) }), field.height >= 8, let screen = screen(for: field) {
            return (NSPoint(x: field.maxX - 20, y: field.minY + 20), screen)
        }
        if let window = focusedWindowFrame(), let screen = screen(for: window) {
            return (NSPoint(x: window.maxX - 36, y: max(window.minY, screen.minY) + 36), screen)
        }
        let mouse = NSEvent.mouseLocation
        let screen = (NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.screens[0]).visibleFrame
        return (NSPoint(x: screen.midX, y: screen.minY + 80), screen)
    }

    // MARK: アクセシビリティ経由の位置取得（対応していないアプリでは nil）

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// アクセシビリティの座標（主画面の左上が原点）を AppKit の座標（左下が原点）に直す
    private static func flipped(_ rect: CGRect) -> NSRect? {
        guard let primary = NSScreen.screens.first else { return nil }
        return NSRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        if let found = element(attribute(system, kAXFocusedUIElementAttribute)) { return found }
        // システム全体から取れないアプリは、前面のアプリに直接たずねる
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.15)
        return element(attribute(application, kAXFocusedUIElementAttribute))
    }

    private static func frame(of element: AXUIElement) -> NSRect? {
        guard let position = attribute(element, kAXPositionAttribute), let size = attribute(element, kAXSizeAttribute),
            CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
            AXValueGetValue(size as! AXValue, .cgSize, &extent), extent.width > 0, extent.height > 0
        else { return nil }
        return flipped(CGRect(origin: origin, size: extent))
    }

    private static func focusedWindowFrame() -> NSRect? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.15)
        guard let window = element(attribute(application, kAXFocusedWindowAttribute)) else { return nil }
        return frame(of: window)
    }

    private static func bounds(_ element: AXUIElement, location: Int, length: Int) -> CGRect? {
        var range = CFRange(location: location, length: length)
        guard let value = AXValueCreate(.cfRange, &range) else { return nil }
        var result: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(
                element, kAXBoundsForRangeParameterizedAttribute as CFString, value, &result) == .success,
            let result, CFGetTypeID(result) == AXValueGetTypeID()
        else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(result as! AXValue, .cgRect, &rect), rect.height > 0 else { return nil }
        return rect
    }

    /// 文字カーソルの位置。長さ0の範囲に答えないアプリがあるので、前後の1文字でも試す。
    private static func caretRect(_ element: AXUIElement) -> NSRect? {
        guard let value = attribute(element, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        let end = range.location + range.length
        if let rect = bounds(element, location: end, length: 0) { return flipped(rect) }
        if end > 0, let rect = bounds(element, location: end - 1, length: 1) {
            // 直前の文字の右端がカーソル位置
            return flipped(CGRect(x: rect.maxX, y: rect.minY, width: 1, height: rect.height))
        }
        if let rect = bounds(element, location: end, length: 1) {
            return flipped(CGRect(x: rect.minX, y: rect.minY, width: 1, height: rect.height))
        }
        return markerCaret(element)
    }

    /// ターミナルの文字の升の幅（全角は2升）
    static func cells(_ text: Substring) -> Int {
        text.unicodeScalars.reduce(0) { sum, scalar in
            let v = scalar.value
            if scalar.properties.generalCategory == .nonspacingMark || v == 0x200B { return sum }
            let wide = scalar.properties.isIdeographic || (0x1100 ... 0x115F).contains(v) || (0x2E80 ... 0x303E).contains(v)
                || (0x3041 ... 0x33FF).contains(v) || (0xAC00 ... 0xD7A3).contains(v) || (0xF900 ... 0xFAFF).contains(v)
                || (0xFE30 ... 0xFE4F).contains(v) || (0xFF00 ... 0xFF60).contains(v) || (0xFFE0 ... 0xFFE6).contains(v)
                || (0x1F300 ... 0x1FAFF).contains(v)
            return sum + (wide ? 2 : 1)
        }
    }

    /// ターミナル（Ghostty など）のカーソルの位置の見積もり: 見えている画面の文字（1行が升目の1段）から、入れた文の終わりを探し、
    /// 段と升の数に、入力欄の大きさを段の数・升の数で割った大きさを掛ける。見つからなければ nil
    private static func terminalCaret(_ element: AXUIElement, typed: String, app given: String? = nil) -> NSRect? {
        guard let app = given ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              ["com.mitchellh.ghostty", "com.googlecode.iterm2", "com.apple.Terminal", "net.kovidgoyal.kitty",
               "com.github.wez.wezterm", "org.alacritty"].contains(app),
              let value = attribute(element, kAXValueAttribute) as? String, !value.isEmpty,
              let area = frame(of: element), area.height > 0, area.width > 0
        else { return nil }
        // 見えている所だけ（スクロールして見えない行を含めない）
        var visible = value
        if let rangeValue = attribute(element, "AXVisibleCharacterRange"), CFGetTypeID(rangeValue) == AXValueGetTypeID() {
            var range = CFRange()
            if AXValueGetValue(rangeValue as! AXValue, .cfRange, &range), range.length > 0, range.location + range.length <= (value as NSString).length {
                visible = (value as NSString).substring(with: NSRange(location: range.location, length: range.length))
            }
        }
        let lines = visible.components(separatedBy: "\n")
        guard lines.count >= 3 else { return nil }
        // 入れた文の最後の行の、終わりの数文字（空白を除く）。ターミナルが折り返しても、最後の数文字は1行に収まる
        let lastLine = typed.components(separatedBy: "\n").last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
        let needle = String(lastLine.trimmingCharacters(in: .whitespaces).suffix(8))
        guard !needle.isEmpty, let row = lines.lastIndex(where: { $0.contains(needle) }),
              let found = lines[row].range(of: needle, options: .backwards)
        else { return nil }
        let column = cells(lines[row][..<found.upperBound])
        let rowHeight = area.height / CGFloat(lines.count)
        // 升の幅: 端まで埋まった行があれば、その升の数で割る。無さそうなら（升が縦の 0.35〜0.7 倍の範囲外）、縦の半分とみなす
        let widest = lines.map { cells($0[...]) }.max() ?? 0
        var cellWidth = widest > 0 ? area.width / CGFloat(widest) : 0
        if cellWidth < rowHeight * 0.35 || cellWidth > rowHeight * 0.7 { cellWidth = rowHeight * 0.5 }
        // frame は左下が原点の座標。行は上から数える
        let top = area.maxY - CGFloat(row) * rowHeight
        return NSRect(x: area.minX + CGFloat(column) * cellWidth, y: top - rowHeight, width: 1, height: rowHeight)
    }

    /// 確かめ用: 前面でなくても、指定のアプリの入力欄で見積もる
    static func terminalCaretCheck(bundleID: String, typed: String) -> NSRect? {
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }) else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        guard let focused = self.element(attribute(element, kAXFocusedUIElementAttribute)) else { return nil }
        return terminalCaret(focused, typed: typed, app: bundleID)
    }

    /// Web の中身（Safari・Chrome の入力欄など）は、文字の番号ではなく「テキストマーカー」でカーソルを教える（0.12.4）
    private static func markerCaret(_ element: AXUIElement) -> NSRect? {
        guard let range = attribute(element, "AXSelectedTextMarkerRange") else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, "AXBoundsForTextMarkerRange" as CFString, range, &result) == .success,
              let result, CFGetTypeID(result) == AXValueGetTypeID()
        else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(result as! AXValue, .cgRect, &rect), rect.height > 0 else { return nil }
        // 範囲の右端がカーソル（選択していなければ幅0）
        return flipped(CGRect(x: rect.maxX, y: rect.minY, width: 1, height: rect.height))
    }

    /// Electron のアプリ（Slack・VS Code など）は、頼まれるまで文字の位置を教えない。
    /// AXManualAccessibility を立てると教えるようになる（アプリごとに1回だけ頼む。ほかのアプリは無視するだけ）
    private static var askedManualAccessibility = Set<pid_t>()

    static func enableManualAccessibility() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, !askedManualAccessibility.contains(app.processIdentifier)
        else { return false }
        askedManualAccessibility.insert(app.processIdentifier)
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.15)
        return AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
    }
}
