import AppKit

/// メニューバーのアイコン: 「声」の字（アプリのアイコンと同じ字。0.16.0 まで言霊の「霊」）。
/// - 待機中: そのままの形（メニューバーの色に合わせて白か黒になる）
/// - 音声入力中: 赤。声の大きさに合わせて、字が下から満ちる
/// - 指示の録音中: 紫。同じく声に合わせて動く
/// - 結果待ち: 光の帯が字の上を左から右へ流れる
/// - 会議の録音中: 赤い字（2.0.0b11。録音の小窓を閉じても録っていることが分かるように）
final class StatusIcon {
    enum Mode: Equatable { case loading, idle, dictating, commanding, working, meeting }
    /// 1コマの見た目
    enum Look { case plain, dim, filled(CGFloat), sweep(CGFloat) }

    private weak var button: NSStatusBarButton?
    private var timer: Timer?
    private var mode = Mode.loading
    private var phase = 0.0
    private var loud: CGFloat = 0  // なめらかにした声の大きさ（0〜1）
    /// 録音中の声の大きさ（0〜1）を返す
    var level: () -> CGFloat = { 0 }

    init(button: NSStatusBarButton?) {
        self.button = button
        button?.title = ""
        button?.imagePosition = .imageOnly
        render()
    }

    func set(_ new: Mode) {
        guard new != mode else { return }
        mode = new
        let animated = mode == .dictating || mode == .commanding || mode == .working
        if animated, timer == nil {
            let timer = Timer(timeInterval: 1.0 / 24, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !animated {
            timer?.invalidate()
            timer = nil
            loud = 0
        }
        render()
    }

    private func tick() {
        phase += 1
        if mode == .dictating || mode == .commanding {
            // 上がるときは速く、下がるときはゆっくり
            let target = max(0, min(1, level() * 1.25))
            loud += (target - loud) * (target > loud ? 0.6 : 0.22)
        }
        render()
    }

    private func render() {
        let color: NSColor?
        let look: Look
        switch mode {
        case .loading: (color, look) = (nil, .dim)
        case .idle: (color, look) = (nil, .plain)
        case .dictating: (color, look) = (.systemRed, .filled(loud))
        case .commanding: (color, look) = (.systemPurple, .filled(loud))
        case .meeting: (color, look) = (.systemRed, .plain)
        case .working: (color, look) = (nil, .sweep(CGFloat((phase * 0.04).truncatingRemainder(dividingBy: 1))))
        }
        let image = Self.draw(look, color: color)
        image.isTemplate = color == nil  // 色なしのときは、メニューバーの明暗に合わせて白か黒で描かれる
        button?.image = image
    }

    static let size = NSSize(width: 18, height: 17)
    private static let glyphBox = CGRect(x: 1, y: 0.5, width: 16, height: 16)
    private static let glyph = KoeGlyph.path(fitting: glyphBox)

    static func draw(_ look: Look, color: NSColor?) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext, let glyph else { return false }
            let ink = (color ?? NSColor.black).cgColor
            func fillGlyph(alpha: CGFloat, clip: CGRect? = nil) {
                context.saveGState()
                if let clip { context.clip(to: clip) }
                context.setFillColor(ink.copy(alpha: alpha) ?? ink)
                context.addPath(glyph)
                context.fillPath()
                context.restoreGState()
            }
            switch look {
            case .plain:
                fillGlyph(alpha: 1)
            case .dim:
                fillGlyph(alpha: 0.4)
            case .filled(let value):
                // うすい字の上に、声の大きさのぶんだけ下から濃い字を重ねる
                let v = max(0, min(1, value))
                fillGlyph(alpha: 0.38)
                fillGlyph(
                    alpha: 1,
                    clip: CGRect(x: 0, y: 0, width: rect.width, height: glyphBox.minY + glyphBox.height * (0.14 + 0.86 * v)))
            case .sweep(let position):
                let band: CGFloat = 7
                let x = -band + position * (glyphBox.maxX + band * 2)
                fillGlyph(alpha: 0.38)
                fillGlyph(alpha: 1, clip: CGRect(x: x - band / 2, y: 0, width: band, height: rect.height))
            }
            return true
        }
    }
}
