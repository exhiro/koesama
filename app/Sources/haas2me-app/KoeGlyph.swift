import AppKit
import CoreText

/// 「声」の字の形（0.16.0 で KoeSama に改名。それまでは言霊の「霊」）。
/// アプリのアイコン、メニューバーのアイコン、送った後の印、案内の印が、同じ字を使う。
/// 書体は Klee One SemiBold（SIL OFL 1.1、Fontworks）。アプリに同梱し、起動の時にこのアプリの中だけに登録する。
/// macOS 付属の「クレー」は、配るアプリのアイコンやロゴへの使用がはっきりしないので使わない
enum KoeGlyph {
    static let fontName = "KleeOne-SemiBold"
    static let fontFile = "KleeOne-SemiBold.ttf"
    /// 書体が見つからない時の代わり（形は違うが、字は出る）
    static let fallback = ["HiraMaruProN-W4", "HiraginoSans-W6"]
    static var fonts: [String] { [fontName] + fallback }

    /// 書体の置き場: 配る形は .app の Resources/fonts、開発の形はプロジェクトの engine/.deps/fonts、
    /// アイコンを作る時（make-dist.sh が --makeicon で呼ぶ）は KOESAMA_FONT
    static func fontURL() -> URL? {
        var candidates: [URL] = []
        if let path = ProcessInfo.processInfo.environment["KOESAMA_FONT"], !path.isEmpty { candidates.append(URL(fileURLWithPath: path)) }
        if let resources = Bundle.main.resourceURL { candidates.append(resources.appendingPathComponent("fonts/\(fontFile)")) }
        if let root = EngineProcess.findRoot() { candidates.append(root.appendingPathComponent("engine/.deps/fonts/\(fontFile)")) }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static var registered = false
    /// このアプリの中だけで使えるように登録する（Mac 全体には入れない）。何度呼んでもよい
    static func register() {
        guard !registered else { return }
        registered = true
        guard let url = fontURL() else {
            FileHandle.standardError.write(Data("書体 \(fontFile) が見つかりません。代わりの書体で描きます\n".utf8))
            return
        }
        var error: Unmanaged<CFError>?
        if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
            FileHandle.standardError.write(Data("書体を登録できません: \(error?.takeRetainedValue().localizedDescription ?? "?")\n".utf8))
        }
    }

    /// 文字列の輪郭を、rect にちょうど収まる大きさと位置で返す（縦横の比は保つ）。
    static func path(_ text: String = "声", fonts: [String] = KoeGlyph.fonts, fitting rect: CGRect) -> CGPath? {
        register()
        for name in fonts {
            let font = CTFontCreateWithName(name as CFString, 200, nil)
            // 無い書体を頼むと別の書体が黙って返るので、名前を確かめる
            guard (CTFontCopyPostScriptName(font) as String) == name else { continue }
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            let raw = CGMutablePath()
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                // 書体に無い字は別の書体で描かれるので、その書体の形を使う
                let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
                for i in 0..<count {
                    if let g = CTFontCreatePathForGlyph(runFont, glyphs[i], nil) {
                        raw.addPath(g, transform: CGAffineTransform(translationX: positions[i].x, y: positions[i].y))
                    }
                }
            }
            let box = raw.boundingBoxOfPath
            guard box.width > 0, box.height > 0 else { continue }
            let scale = min(rect.width / box.width, rect.height / box.height)
            var fit = CGAffineTransform(translationX: rect.midX - box.midX * scale, y: rect.midY - box.midY * scale)
                .scaledBy(x: scale, y: scale)
            return raw.copy(using: &fit)
        }
        return nil
    }
}

import SwiftUI

/// 「声」の字を SwiftUI の図形として描く（案内の最初の段など。CoreText は上向きの座標なので、上下を返す）
struct KoeShape: Shape {
    func path(in rect: CGRect) -> Path {
        guard let glyph = KoeGlyph.path(fitting: CGRect(origin: .zero, size: rect.size)) else { return Path() }
        var flip = CGAffineTransform(translationX: rect.minX, y: rect.maxY).scaledBy(x: 1, y: -1)
        return Path(glyph.copy(using: &flip) ?? glyph)
    }
}
