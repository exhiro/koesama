import AppKit
import QuartzCore

/// 別のLLMの返事を待つ間に出す、小さなカプセル。
/// 3つの点が順にふわっと波打つ（メッセージアプリの「入力中」と同じ言葉づかい）。右に小さくモデルの名前。
final class ThinkingBubble {
    static let height: CGFloat = 34
    private let panel: NSPanel
    private let content = ThinkingView()
    private var generation = 0

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: Self.height),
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
        background.layer?.cornerRadius = Self.height / 2
        background.layer?.masksToBounds = true
        panel.contentView = background
        content.autoresizingMask = [.width, .height]
        background.addSubview(content)
    }

    /// topLeft: カプセルの左上の角を置く位置（画面座標）。
    func show(name: String, topLeft: NSPoint) {
        generation += 1
        let width = content.prepare(name: name)
        panel.setFrame(NSRect(x: topLeft.x, y: topLeft.y - Self.height, width: width, height: Self.height), display: true)
        content.frame = NSRect(x: 0, y: 0, width: width, height: Self.height)
        content.startAnimating()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        guard panel.isVisible else { return }
        generation += 1
        let mine = generation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.22
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.generation == mine else { return }
            self.content.stopAnimating()
            self.panel.orderOut(nil)
        })
    }

    /// 見た目の確認用: 動きの途中の1コマを画像にする。
    static func snapshot(name: String) -> NSImage {
        let view = ThinkingView()
        let width = view.prepare(name: name)
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        view.pose()
        let image = NSImage(size: view.bounds.size)
        image.lockFocus()
        NSColor(white: 0.16, alpha: 1).setFill()
        NSBezierPath(roundedRect: view.bounds, xRadius: height / 2, yRadius: height / 2).fill()
        if let context = NSGraphicsContext.current?.cgContext { view.layer?.render(in: context) }
        image.unlockFocus()
        return image
    }
}

private final class ThinkingView: NSView {
    private let dots: [CALayer] = (0..<3).map { _ in CALayer() }
    private let name = CATextLayer()
    private let dot: CGFloat = 6
    private let gap: CGFloat = 5
    private let pad: CGFloat = 14

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for layer in dots {
            layer.cornerRadius = dot / 2
            layer.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
            self.layer?.addSublayer(layer)
        }
        name.fontSize = 12
        name.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        name.foregroundColor = NSColor.white.withAlphaComponent(0.55).cgColor
        name.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        self.layer?.addSublayer(name)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 名前を入れて、必要な幅を返す。
    func prepare(name text: String) -> CGFloat {
        let shown = text.count > 24 ? String(text.prefix(23)) + "…" : text
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]
        let size = (shown as NSString).size(withAttributes: attributes)
        let height = ThinkingBubble.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, layer) in dots.enumerated() {
            layer.frame = NSRect(x: pad + CGFloat(index) * (dot + gap), y: (height - dot) / 2, width: dot, height: dot)
        }
        let dotsWidth = 3 * dot + 2 * gap
        name.string = shown
        name.frame = NSRect(
            x: pad + dotsWidth + 10, y: (height - ceil(size.height)) / 2, width: ceil(size.width) + 2,
            height: ceil(size.height))
        CATransaction.commit()
        // 名前が無いとき（手元のLLMの待ち）は、点だけの小さなカプセル
        return shown.isEmpty ? pad + dotsWidth + pad : pad + dotsWidth + 10 + ceil(size.width) + 2 + pad
    }

    func startAnimating() {
        stopAnimating()
        let now = CACurrentMediaTime()
        for (index, layer) in dots.enumerated() {
            // 1.2秒で一巡。前半で持ち上がって明るくなり、戻って、残りは休む。点ごとに0.16秒ずらす
            let rise = CAKeyframeAnimation(keyPath: "transform.translation.y")
            rise.values = [0, 5, 0, 0]
            let glow = CAKeyframeAnimation(keyPath: "opacity")
            glow.values = [0.35, 1, 0.35, 0.35]
            let group = CAAnimationGroup()
            group.animations = [rise, glow]
            for animation in [rise, glow] {
                animation.keyTimes = [0, 0.25, 0.5, 1]
                animation.timingFunctions = [.init(name: .easeOut), .init(name: .easeIn), .init(name: .linear)]
                animation.duration = 1.2
            }
            group.duration = 1.2
            group.repeatCount = .infinity
            group.beginTime = now + Double(index) * 0.16
            group.fillMode = .backwards
            layer.opacity = 0.35
            layer.add(group, forKey: "wave")
        }
    }

    func stopAnimating() {
        dots.forEach { $0.removeAnimation(forKey: "wave") }
    }

    /// 動きの途中の形に固定する（snapshot 用）。
    func pose() {
        let lift: [CGFloat] = [1.5, 5, 2.5]
        let opacity: [Float] = [0.5, 1, 0.6]
        for (index, layer) in dots.enumerated() {
            layer.frame.origin.y += lift[index]
            layer.opacity = opacity[index]
        }
    }
}
