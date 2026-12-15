import AppKit
import CoreText

/// 「霊」の字の形。アプリのアイコンとメニューバーのアイコンが、同じ字を使う。
enum ReiGlyph {
    /// 大きく見せるとき: 見出し用の太い明朝。無ければヒラギノ明朝
    static let display = ["ToppanBunkyuMidashiMinchoStdN-ExtraBold", "HiraMinProN-W6"]
    /// メニューバーの大きさ（16px ほど）のとき: 画の多い字なので、つぶれにくい書体を先に試す
    static let small = ["HiraMinProN-W6", "HiraginoSans-W6"]

    /// 字の輪郭を、rect にちょうど収まる大きさと位置で返す（縦横の比は保つ）。
    static func path(fonts: [String], fitting rect: CGRect) -> CGPath? {
        var characters = Array("霊".utf16)
        for name in fonts {
            let font = CTFontCreateWithName(name as CFString, 200, nil)
            // 無い書体を頼むと別の書体が黙って返るので、名前を確かめる
            guard (CTFontCopyPostScriptName(font) as String) == name else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: characters.count)
            guard CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count),
                let raw = CTFontCreatePathForGlyph(font, glyphs[0], nil)
            else { continue }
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

/// 「霊」の字を SwiftUI の図形として描く（案内の最初の段など。CoreText は上向きの座標なので、上下を返す）
struct ReiShape: Shape {
    var fonts = ReiGlyph.display

    func path(in rect: CGRect) -> Path {
        guard let glyph = ReiGlyph.path(fonts: fonts, fitting: CGRect(origin: .zero, size: rect.size)) else { return Path() }
        var flip = CGAffineTransform(translationX: rect.minX, y: rect.maxY).scaledBy(x: 1, y: -1)
        return Path(glyph.copy(using: &flip) ?? glyph)
    }
}
