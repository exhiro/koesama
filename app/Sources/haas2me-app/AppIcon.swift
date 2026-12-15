import AppKit

/// アプリのアイコンを描く。言霊の「霊」の字。藍の地に青海波、白い字。
/// macOS の作法どおり、1024px の中に 824px の角丸の板を置く。
func writeAppIcon(to path: String) -> Bool {
    let size = 1024
    guard
        let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return false }
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: plate, cornerWidth: 186, cornerHeight: 186, transform: nil)

    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    // 板の影
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0, 0, 0, 0.35))
    context.addPath(shape)
    context.setFillColor(color(12, 20, 44))
    context.fillPath()
    context.restoreGState()

    // 板: 藍色（深い藍から、ほとんど黒に近い藍へ）
    context.saveGState()
    context.addPath(shape)
    context.clip()
    let back = CGGradient(
        colorsSpace: space, colors: [color(40, 62, 120), color(22, 36, 78), color(11, 19, 44)] as CFArray,
        locations: [0, 0.5, 1])!
    context.drawLinearGradient(back, start: CGPoint(x: plate.minX, y: plate.maxY), end: CGPoint(x: plate.maxX, y: plate.minY), options: [])

    // 青海波（せいがいは）: 波の文様を、地にうっすら敷く。上の段から描き、下の段が重なっていく
    context.saveGState()
    context.setAlpha(0.24)
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    let wave: CGFloat = 72
    var row = 0
    var y = plate.maxY + wave
    while y > plate.minY - wave {
        var x = plate.minX - wave + (row % 2 == 0 ? 0 : wave)
        while x < plate.maxX + wave * 2 {
            let center = CGPoint(x: x, y: y)
            context.setFillColor(color(20, 33, 74))
            context.fillEllipse(in: CGRect(x: center.x - wave, y: center.y - wave, width: wave * 2, height: wave * 2))
            context.setStrokeColor(color(150, 172, 226))
            context.setLineWidth(5)
            for ring in [1.0, 0.74, 0.48, 0.22] {
                let r = wave * ring - 2.5
                context.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            }
            x += wave * 2
        }
        y -= wave / 2
        row += 1
    }
    context.endTransparencyLayer()
    context.restoreGState()

    // 上からのやわらかい光と、文字のまわりを少し沈める影（文様が文字の邪魔をしないように）
    let glow = CGGradient(
        colorsSpace: space, colors: [color(120, 150, 230, 0.30), color(120, 150, 230, 0)] as CFArray, locations: [0, 1])!
    context.drawRadialGradient(
        glow, startCenter: CGPoint(x: 360, y: 840), startRadius: 0, endCenter: CGPoint(x: 360, y: 840), endRadius: 620, options: [])
    let hush = CGGradient(
        colorsSpace: space, colors: [color(13, 22, 52, 0.60), color(13, 22, 52, 0.45), color(13, 22, 52, 0)] as CFArray, locations: [0, 0.4, 1])!
    context.drawRadialGradient(
        hush, startCenter: CGPoint(x: 512, y: 512), startRadius: 0, endCenter: CGPoint(x: 512, y: 512), endRadius: 460, options: [])
    context.restoreGState()

    // 「霊」の字: 胡粉（ごふん）の白
    guard let letter = ReiGlyph.path(fonts: ReiGlyph.display, fitting: CGRect(x: 252, y: 252, width: 520, height: 520))
    else { return false }
    let ink = CGGradient(colorsSpace: space, colors: [color(253, 250, 242), color(233, 227, 212)] as CFArray, locations: [0, 1])!
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8), blur: 26, color: color(4, 8, 26, 0.55))
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    context.addPath(letter)
    context.clip()
    context.drawLinearGradient(ink, start: CGPoint(x: 0, y: 780), end: CGPoint(x: 0, y: 250), options: [])
    context.endTransparencyLayer()
    context.restoreGState()

    guard let image = context.makeImage(),
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { return false }
    return (try? png.write(to: URL(fileURLWithPath: path))) != nil
}
