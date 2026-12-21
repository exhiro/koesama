import AppKit
import PDFKit
import Vision

/// 黒塗り（2.0.0b6、利用者が選んだ「人に渡す前の黒塗り」）。
/// 1. 文字を読む: 画像・PDF は Mac の文字認識（Vision、部品の追加なし）で、行ごとの文字と位置。文書は行そのまま
/// 2. 個人情報を探す: 形の決まったもの（電話・メール・郵便番号・カードやマイナンバーの桁）は決まりで、氏名・住所などは手元の LLM に行の番号で指させる
/// 3. 写しを作る: 画像は見つけた所を黒く塗った PNG、PDF はページを画像にして塗った PDF（下の文字が残らない）、文書は ■ に置き換えた文
/// 元のファイルには触らない。見つけた所は案として見せ、利用者が外せる
enum AgentRedact {
    struct Line {
        var text: String
        var page: Int
        var candidate: VNRecognizedText?  // 文書の時は nil
        var box: CGRect = .zero  // 行の枠（0〜1、左下が原点）
    }

    /// 1つのファイルの読み取り結果（塗る時に使う）
    struct Document {
        var url: URL
        var lines: [Line]
        var pages: [CGImage]  // 画像・PDF のページ（文書は空）
        var pageSizes: [CGSize]  // PDF のページの大きさ（ポイント）
        var isText: Bool { pages.isEmpty }
    }

    /// 見つけた1か所
    struct Finding: Equatable {
        var line: Int
        var text: String
        var kind: String
    }

    static let maxPages = 20

    enum Failure: Error, CustomStringConvertible {
        case unreadable, tooManyPages(Int)
        var description: String {
            switch self {
            case .unreadable: return "読めませんでした"
            case .tooManyPages(let n): return "ページが多すぎます（\(n)ページ。\(maxPages)ページまで）"
            }
        }
    }

    // MARK: 読む

    static func read(_ url: URL) throws -> Document {
        let ext = url.pathExtension.lowercased()
        if AgentModel.plainTypes.contains(ext) || AgentModel.richTypes.contains(ext) {
            guard let text = AgentModel.content(of: url)?.text, !text.isEmpty else { throw Failure.unreadable }
            let all = (try? String(contentsOf: url, encoding: .utf8)) ?? text  // 6,000字で切らずに全部
            return Document(url: url, lines: all.components(separatedBy: "\n").map { Line(text: $0, page: 0) }, pages: [], pageSizes: [])
        }
        var pages: [CGImage] = []
        var sizes: [CGSize] = []
        if ext == "pdf" {
            guard let pdf = PDFDocument(url: url) else { throw Failure.unreadable }
            if pdf.pageCount > maxPages { throw Failure.tooManyPages(pdf.pageCount) }
            for i in 0 ..< pdf.pageCount {
                guard let page = pdf.page(at: i), let image = render(page) else { throw Failure.unreadable }
                pages.append(image)
                sizes.append(page.bounds(for: .mediaBox).size)
            }
        } else {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { throw Failure.unreadable }
            pages = [orient(image, source)]
        }
        var lines: [Line] = []
        for (index, page) in pages.enumerated() { lines += recognize(page, page: index) }
        return Document(url: url, lines: lines, pages: pages, pageSizes: sizes)
    }

    /// PDF のページを、文字を読める細かさ（長い辺 2,200 ピクセルほど）の画像に
    static func render(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let scale = min(3, 2200 / max(bounds.width, bounds.height, 1))
        let width = Int(bounds.width * scale), height = Int(bounds.height * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }

    /// 写真の向き（EXIF）を直した画像にする（塗る位置と見た目を合わせるため）
    static func orient(_ image: CGImage, _ source: CGImageSource) -> CGImage {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32) ?? 1
        guard orientation != 1 else { return image }
        let ci = CIImage(cgImage: image).oriented(forExifOrientation: Int32(orientation))
        return CIContext().createCGImage(ci, from: ci.extent) ?? image
    }

    static func recognize(_ image: CGImage, page: Int) -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ja-JP", "en-US"]
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let observations = (request.results ?? []).sorted {
            abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.01 ? $0.boundingBox.midY > $1.boundingBox.midY : $0.boundingBox.minX < $1.boundingBox.minX
        }
        return observations.compactMap { observation in
            guard let best = observation.topCandidates(1).first else { return nil }
            return Line(text: best.string, page: page, candidate: best, box: observation.boundingBox)
        }
    }

    /// LLM に渡す文: 行の番号と文字（空の行は飛ばすが番号はそのまま）
    static func numbered(_ document: Document) -> String {
        document.lines.enumerated().compactMap { i, line in
            line.text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : "\(i + 1): \(line.text)"
        }.joined(separator: "\n")
    }

    // MARK: 探す

    /// 全角の英数字・記号を半角に（字数は変えない。位置を合わせるため）
    static func narrow(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { u in
            if (0xFF01 ... 0xFF5E).contains(u.value) { return Unicode.Scalar(u.value - 0xFEE0)! }
            if [0x2010, 0x2011, 0x2012, 0x2013, 0x2212, 0x30FC, 0xFF70].contains(u.value) { return "-" }
            return u
        }))
    }

    static let patterns: [(String, String)] = [
        ("メール", #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#),
        ("電話", #"(?<![\d-])(?:\+81[- ]?|0)[1-9]\d{0,3}[- (]?\d{1,4}[- )]?\d{3,4}(?![\d-])"#),  // 0 の次は 1〜9（「0012-…」のようなお客さま番号を電話にしない）
        ("住所", #"〒\s?\d{3}-?\d{4}|(?<![\d-])\d{3}-\d{4}(?![\d-])"#),
        ("番号", #"(?<![\d-])\d{4}[- ]?\d{4}[- ]?\d{4}(?:[- ]?\d{1,4})?(?![\d-])"#),
    ]

    /// 形の決まった個人情報を、決まりで探す
    static func patternFindings(_ document: Document) -> [Finding] {
        var found: [Finding] = []
        for (index, line) in document.lines.enumerated() {
            let narrowed = narrow(line.text)
            for (kind, pattern) in patterns {
                guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
                let ns = narrowed as NSString
                for match in regex.matches(in: narrowed, range: NSRange(location: 0, length: ns.length)) {
                    // 位置は同じなので、元の文字で切り出す
                    let original = (line.text as NSString).substring(with: match.range)
                    if kind == "番号", looksLikeDate(original) { continue }
                    found.append(Finding(line: index, text: original, kind: kind))
                }
            }
        }
        return found
    }

    /// 頼みで「残す」と言われた種類（「電話番号は残して」「メール以外」など）。決まりで見つけた分も外す
    static func keptKinds(_ wish: String) -> Set<String> {
        guard ["残", "隠さな", "塗らな", "除", "以外", "そのまま"].contains(where: { wish.contains($0) }) else { return [] }
        // 長い言葉から先に見て、見つけた言葉は消す（「電話番号」の「番号」で、マイナンバーなどの番号まで残さないように）
        let words: [(String, [String])] = [("電話", ["電話番号", "電話", "TEL", "携帯"]), ("メール", ["メールアドレス", "メール"]),
                                           ("住所", ["住所", "郵便番号"]), ("生年月日", ["生年月日", "誕生日"]), ("氏名", ["氏名", "名前"]),
                                           ("番号", ["マイナンバー", "番号"])]
        var rest = wish
        var kept = Set<String>()
        for (kind, keys) in words {
            for key in keys where rest.contains(key) {
                kept.insert(kind)
                rest = rest.replacingOccurrences(of: key, with: "")
            }
        }
        return kept
    }

    static func looksLikeDate(_ s: String) -> Bool { s.range(of: #"^(19|20)\d{2}[-/年]"#, options: .regularExpression) != nil }

    /// LLM の答え（{"items":[{"line","text","kind"}]}）を読む。行に無い文字は、空白を除いて探し直し、それでも無ければ捨てる
    static func modelFindings(_ answer: String, _ document: Document) -> [Finding] {
        let fields = AgentModel.parseJSON(answer)
        var found: [Finding] = []
        for item in fields?["items"] as? [[String: Any]] ?? [] {
            let number = (item["line"] as? Int) ?? Int(item["line"] as? String ?? "") ?? 0
            let text = (item["text"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard number >= 1, number <= document.lines.count, text.count >= 2 else { continue }
            let kind = item["kind"] as? String ?? "その他"
            let line = document.lines[number - 1].text
            if line.contains(text) {
                found.append(Finding(line: number - 1, text: text, kind: kind))
            } else if let near = document.lines.firstIndex(where: { $0.text.contains(text) }) {
                found.append(Finding(line: near, text: text, kind: kind))  // 番号がずれていた
            } else if line.replacingOccurrences(of: " ", with: "").contains(text.replacingOccurrences(of: " ", with: "")) {
                found.append(Finding(line: number - 1, text: line, kind: kind))  // 空白の違い。行ごと塗る
            }
        }
        return found
    }

    /// 同じ所を二度数えない（短い方が長い方に含まれていれば、長い方だけ）
    static func merge(_ findings: [Finding]) -> [Finding] {
        var out: [Finding] = []
        for f in findings.sorted(by: { $0.text.count > $1.text.count }) {
            if out.contains(where: { $0.line == f.line && $0.text.contains(f.text) }) { continue }
            out.append(f)
        }
        return out.sorted { ($0.line, $0.text) < ($1.line, $1.text) }
    }

    // MARK: 塗る

    /// 見つけた所の枠（0〜1、左下が原点）。文字の位置が取れなければ行ごと
    static func boxes(_ findings: [Finding], _ document: Document, page: Int) -> [CGRect] {
        var out: [CGRect] = []
        for f in findings where f.line < document.lines.count && document.lines[f.line].page == page {
            let line = document.lines[f.line]
            var start = line.text.startIndex
            var any = false
            while let range = line.text.range(of: f.text, range: start ..< line.text.endIndex) {
                if let box = try? line.candidate?.boundingBox(for: range)?.boundingBox {
                    out.append(box)
                    any = true
                }
                start = range.upperBound
            }
            if !any { out.append(line.box) }
        }
        return out
    }

    static func paint(_ image: CGImage, _ boxes: [CGRect]) -> CGImage? {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(.black)
        for box in boxes {
            let pad = max(2, box.height * CGFloat(height) * 0.15)
            context.fill(CGRect(x: box.minX * CGFloat(width) - pad, y: box.minY * CGFloat(height) - pad,
                                width: box.width * CGFloat(width) + pad * 2, height: box.height * CGFloat(height) + pad * 2))
        }
        return context.makeImage()
    }

    /// 塗った写しを作る（「名前（黒塗り）.拡張子」、同じ名前があればずらす）
    static func write(_ document: Document, _ findings: [Finding]) throws -> URL {
        let url = document.url
        let base = url.deletingPathExtension().lastPathComponent + "（黒塗り）"
        let folder = url.deletingLastPathComponent()
        if document.isText {
            var lines = document.lines.map(\.text)
            for f in findings where f.line < lines.count {
                lines[f.line] = lines[f.line].replacingOccurrences(of: f.text, with: String(repeating: "■", count: f.text.count))
            }
            let out = AgentModel.freeName(folder.appendingPathComponent(base + ".txt"))
            try Data(lines.joined(separator: "\n").utf8).write(to: out, options: .withoutOverwriting)
            return out
        }
        let painted = try document.pages.indices.map { page -> CGImage in
            guard let image = paint(document.pages[page], boxes(findings, document, page: page)) else { throw Failure.unreadable }
            return image
        }
        if url.pathExtension.lowercased() == "pdf" {
            let out = AgentModel.freeName(folder.appendingPathComponent(base + ".pdf"))
            let data = NSMutableData()
            guard let consumer = CGDataConsumer(data: data as CFMutableData), let pdf = CGContext(consumer: consumer, mediaBox: nil, nil)
            else { throw Failure.unreadable }
            for (i, image) in painted.enumerated() {
                var box = CGRect(origin: .zero, size: document.pageSizes[i])
                pdf.beginPage(mediaBox: &box)
                pdf.draw(image, in: box)
                pdf.endPage()
            }
            pdf.closePDF()
            try (data as Data).write(to: out, options: .withoutOverwriting)
            return out
        }
        let out = AgentModel.freeName(folder.appendingPathComponent(base + ".png"))
        let png = NSBitmapImageRep(cgImage: painted[0]).representation(using: .png, properties: [:])
        guard let png else { throw Failure.unreadable }
        try png.write(to: out, options: .withoutOverwriting)
        return out
    }
}
