import AppKit

/// アプリのアイコンを描く（0.16.0 から KoeSama）。若草の地に白い吹き出し、Klee One の「声さま」。
/// macOS の作法どおり、1024px の中に 824px の角丸の板を置く。
func writeAppIcon(to path: String) -> Bool {
    let size = 1024
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard
        let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return false }
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: plate, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // 板の影
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0, 0, 0, 0.35))
    context.addPath(shape)
    context.setFillColor(color(20, 20, 20))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(shape)
    context.clip()
    // 板: 若草（左上の明るい緑から、右下の深い青緑へ）
    let back = CGGradient(colorsSpace: space, colors: [color(122, 210, 170), color(46, 160, 140)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(
        back, start: CGPoint(x: plate.minX, y: plate.maxY), end: CGPoint(x: plate.maxX, y: plate.minY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

    // 白い吹き出し（左下に尾）
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: color(10, 60, 50, 0.35))
    context.setFillColor(color(255, 255, 255))
    context.addPath(CGPath(roundedRect: CGRect(x: 170, y: 280, width: 684, height: 470), cornerWidth: 220, cornerHeight: 220, transform: nil))
    context.move(to: CGPoint(x: 310, y: 320))
    context.addLine(to: CGPoint(x: 250, y: 190))
    context.addLine(to: CGPoint(x: 430, y: 300))
    context.fillPath()
    context.restoreGState()

    // 「声」と「さま」: 声を大きく、さまは少し小さく並べる
    guard let koe = KoeGlyph.path("声", fitting: CGRect(x: 250, y: 410, width: 220, height: 220)),
        let sama = KoeGlyph.path("さま", fitting: CGRect(x: 492, y: 432, width: 290, height: 150))
    else { return false }
    context.addPath(koe)
    context.addPath(sama)
    context.setFillColor(color(40, 140, 120))
    context.fillPath()
    context.restoreGState()

    guard let image = context.makeImage(),
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { return false }
    return (try? png.write(to: URL(fileURLWithPath: path))) != nil
}
