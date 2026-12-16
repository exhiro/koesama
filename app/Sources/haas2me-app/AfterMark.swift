import AppKit
import QuartzCore

/// 送った後の印（0.10.0）。入れた文章の終わりのそばに、小さな丸い印（「声」の字。0.16.0 まで「霊」）を少しの間出す（秒数と出す・出さないは設定で。最初は3秒）。
/// 押すと、直前の文の操作（もう一度整える・コピー・入力・戻す）のメニュー。押しても前面のアプリは変わらない。
/// マウスを乗せている間とメニューを開いている間は消えない。
final class AfterMark {
    static let size: CGFloat = 26
    /// 出す・出さないと、出す秒数（設定 › 録音中の小窓。0.12.4 から。最初は出す・3秒）
    static let showKey = "afterMarkShow"
    static let secondsKey = "afterMarkSeconds"
    static var enabled: Bool { UserDefaults.standard.object(forKey: showKey) as? Bool ?? false }  // 0.19.0 から既定はオフ（利用者:「デフォルトで非表示にして」）
    static var lifetime: TimeInterval {
        let value = UserDefaults.standard.double(forKey: secondsKey)
        return value > 0 ? value : 3
    }

    /// 押した時に出すメニュー（その時の直前の文から作る）
    var menu: () -> NSMenu? = { nil }

    private var panel: NSPanel?
    private var timer: Timer?
    private var generation = 0

    var isVisible: Bool { panel != nil }

    func show(at center: NSPoint, in screen: NSRect) {
        hide(animated: false)
        guard Self.enabled else { return }
        generation += 1
        let size = Self.size
        var origin = NSPoint(x: center.x - size / 2, y: center.y - size / 2)
        origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - size - 4)
        origin.y = min(max(origin.y, screen.minY + 4), screen.maxY - size - 4)
        let panel = MarkPanel(
            contentRect: NSRect(origin: origin, size: NSSize(width: size, height: size)),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let view = MarkView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        view.onClick = { [weak self, weak view] in
            guard let self, let view, let menu = self.menu() else { return }
            self.timer?.invalidate()
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: view)
            self.hide()  // 選んだ後（または閉じた後）は役目を終える
        }
        view.onHover = { [weak self] inside in
            guard let self else { return }
            if inside { self.timer?.invalidate() } else { self.schedule(after: 1.5) }
        }
        panel.contentView = view
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        view.pop()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; panel.animator().alphaValue = 1 }
        self.panel = panel
        schedule(after: Self.lifetime)
    }

    private func schedule(after seconds: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in self?.hide() }
    }

    func hide(animated: Bool = true) {
        timer?.invalidate()
        timer = nil
        guard let panel else { return }
        self.panel = nil
        generation += 1
        guard animated else {
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.35; panel.animator().alphaValue = 0 }, completionHandler: {
            panel.orderOut(nil)
        })
    }

    /// 確かめ用: 印を画像にする
    static func snapshot(hover: Bool) -> NSImage? {
        let view = MarkView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        view.setHover(hover)
        let image = NSImage(size: NSSize(width: size + 8, height: size + 8))
        image.lockFocus()
        NSColor(white: 0.93, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: size + 8, height: size + 8).fill()
        if let context = NSGraphicsContext.current?.cgContext {
            context.translateBy(x: 4, y: 4)
            view.layer?.render(in: context)
        }
        image.unlockFocus()
        return image
    }
}

/// 押せるが、前面にならない（キーの窓にならない）パネル。
private final class MarkPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class MarkView: NSView {
    var onClick: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }
    private let disc = CALayer()
    private let glyph = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let size = frame.width
        disc.frame = bounds
        disc.cornerRadius = size / 2
        disc.backgroundColor = NSColor(white: 0.12, alpha: 0.86).cgColor
        disc.borderColor = NSColor(white: 1, alpha: 0.18).cgColor
        disc.borderWidth = 0.5
        layer?.addSublayer(disc)
        let inset = size * 0.27
        glyph.path = KoeGlyph.path(fitting: bounds.insetBy(dx: inset, dy: inset))
        glyph.fillColor = NSColor(white: 1, alpha: 0.9).cgColor
        glyph.frame = bounds
        layer?.addSublayer(glyph)
        addTrackingArea(NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        toolTip = "直前の文の操作"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { onClick() }

    override func mouseEntered(with event: NSEvent) {
        setHover(true)
        onHover(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHover(false)
        onHover(false)
    }

    func setHover(_ on: Bool) {
        disc.backgroundColor = (on ? NSColor.controlAccentColor.withAlphaComponent(0.92) : NSColor(white: 0.12, alpha: 0.86)).cgColor
    }

    /// 出る時に、小さく弾む
    func pop() {
        let animation = CAKeyframeAnimation(keyPath: "transform.scale")
        animation.values = [0.4, 1.12, 0.96, 1]
        animation.keyTimes = [0, 0.5, 0.8, 1]
        animation.duration = 0.32
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        for item in [disc, glyph] {
            item.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            item.position = CGPoint(x: bounds.midX, y: bounds.midY)
            item.add(animation, forKey: "pop")
        }
    }
}
