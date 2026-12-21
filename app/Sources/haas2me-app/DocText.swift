import AppKit
import Foundation
import PDFKit

/// チャットに付けた書類から文字を取り出す（2.0.0b8）。
/// 部品は足さない: PDF は PDFKit、Word・RTF・ODT は NSAttributedString、Excel（.xlsx）と PowerPoint（.pptx）は
/// macOS に入っている /usr/bin/unzip で中の XML を出し、XMLParser で読む。
enum DocText {
    static let wordTypes: Set<String> = ["docx", "doc", "rtf", "rtfd", "odt", "html", "htm", "webarchive"]
    static let plainTypes: Set<String> = ["txt", "md", "markdown", "csv", "tsv", "json", "log", "xml", "yaml", "yml"]
    static let sheetTypes: Set<String> = ["xlsx", "xlsm"]
    static let slideTypes: Set<String> = ["pptx"]
    static var allTypes: Set<String> { wordTypes.union(plainTypes).union(sheetTypes).union(slideTypes).union(["pdf"]) }
    /// 取り出して残す文字の上限（モデルに渡すのは、さらに会話の長さに合わせて削る）
    static let keepChars = 200_000
    static let maxBytes = 100 * 1024 * 1024

    enum Failure: Error, Equatable {
        case unsupported(String)
        case empty
        case tooLarge
    }

    /// 文字を取り出す。PDF に文字が無い（スキャン）時は .empty（呼ぶ側でページを画像にする）
    static func read(_ url: URL) -> Result<String, Failure> {
        let ext = url.pathExtension.lowercased()
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes { return .failure(.tooLarge) }
        var text: String?
        switch ext {
        case "pdf": text = PDFDocument(url: url)?.string
        case _ where wordTypes.contains(ext): text = try? NSAttributedString(url: url, options: [:], documentAttributes: nil).string
        case _ where plainTypes.contains(ext):
            if let data = try? Data(contentsOf: url) {
                text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .shiftJIS) ?? String(data: data, encoding: .japaneseEUC)
            }
        case _ where sheetTypes.contains(ext): text = sheets(url)
        case _ where slideTypes.contains(ext): text = slides(url)
        case "xls": return .failure(.unsupported("古い Excel の形式（.xls）は読めません。Excel で .xlsx に保存し直してください"))
        case "ppt": return .failure(.unsupported("古い PowerPoint の形式（.ppt）は読めません。.pptx に保存し直してください"))
        case "pages", "numbers", "key": return .failure(.unsupported("Pages・Numbers・Keynote のファイルは読めません。PDF か Word・Excel の形で書き出してください"))
        default: return .failure(.unsupported("この種類のファイル（.\(ext)）は読めません"))
        }
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= (ext == "pdf" ? 20 : 1) else { return .failure(.empty) }
        return .success(String(trimmed.prefix(keepChars)))
    }

    // MARK: zip の中の XML

    static func unzip(_ url: URL, _ entry: String) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", url.path, entry]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 && !data.isEmpty ? data : nil
    }

    static func entries(_ url: URL) -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-Z1", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// 数字の順（sheet2 が sheet10 より前）
    private static func numbered(_ names: [String], prefix: String, suffix: String) -> [String] {
        names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }
            .sorted { (Int($0.dropFirst(prefix.count).dropLast(suffix.count)) ?? 0) < (Int($1.dropFirst(prefix.count).dropLast(suffix.count)) ?? 0) }
    }

    /// Excel: シートごとに「## シート名」と、行を「 | 」でつないだ表
    static func sheets(_ url: URL) -> String? {
        let names = entries(url)
        guard !names.isEmpty else { return nil }
        let shared = unzip(url, "xl/sharedStrings.xml").map { SharedStrings.parse($0) } ?? []
        let titles = unzip(url, "xl/workbook.xml").map { SheetNames.parse($0) } ?? []
        var out: [String] = []
        for (i, entry) in numbered(names, prefix: "xl/worksheets/sheet", suffix: ".xml").enumerated() {
            guard let data = unzip(url, entry) else { continue }
            let rows = SheetCells.parse(data, shared: shared)
            guard !rows.isEmpty else { continue }
            out.append("## " + (i < titles.count ? titles[i] : "シート\(i + 1)"))
            out.append(contentsOf: rows.map { "| " + $0.joined(separator: " | ") + " |" })
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    /// PowerPoint: スライドごとに「## スライド N」と、文字の段落
    static func slides(_ url: URL) -> String? {
        var out: [String] = []
        for (i, entry) in numbered(entries(url), prefix: "ppt/slides/slide", suffix: ".xml").enumerated() {
            guard let data = unzip(url, entry) else { continue }
            let lines = Paragraphs.parse(data)
            guard !lines.isEmpty else { continue }
            out.append("## スライド \(i + 1)")
            out.append(contentsOf: lines)
            out.append("")
        }
        return out.joined(separator: "\n")
    }
}

/// xl/sharedStrings.xml: <si> ごとに、中の <t> をつないだ文字
private final class SharedStrings: NSObject, XMLParserDelegate {
    var items: [String] = []
    var current = ""
    var inText = false
    var inPhonetic = false  // <rPh>（ふりがな）は飛ばす

    static func parse(_ data: Data) -> [String] {
        let me = SharedStrings()
        let parser = XMLParser(data: data)
        parser.delegate = me
        parser.parse()
        return me.items
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        switch name {
        case "si": current = ""
        case "rPh": inPhonetic = true
        case "t": inText = !inPhonetic
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { if inText { current += string } }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch name {
        case "si": items.append(current)
        case "rPh": inPhonetic = false
        case "t": inText = false
        default: break
        }
    }
}

/// xl/workbook.xml: <sheet name="…"> の順
private final class SheetNames: NSObject, XMLParserDelegate {
    var names: [String] = []

    static func parse(_ data: Data) -> [String] {
        let me = SheetNames()
        let parser = XMLParser(data: data)
        parser.delegate = me
        parser.parse()
        return me.names
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        if name == "sheet", let title = attributes["name"] { names.append(title) }
    }
}

/// xl/worksheets/sheetN.xml: 行ごとのセル。t="s" は共有文字の番号、inlineStr は中の <t>、ほかは <v> のまま。空いた列は空のセルで埋める
private final class SheetCells: NSObject, XMLParserDelegate {
    let shared: [String]
    var rows: [[String]] = []
    var row: [String] = []
    var column = 0
    var type = ""
    var value = ""
    var inValue = false

    init(shared: [String]) { self.shared = shared }

    static func parse(_ data: Data, shared: [String]) -> [[String]] {
        let me = SheetCells(shared: shared)
        let parser = XMLParser(data: data)
        parser.delegate = me
        parser.parse()
        // 末尾の空の行・列を落とす
        var rows = me.rows.map { r -> [String] in
            var r = r
            while r.last?.isEmpty == true { r.removeLast() }
            return r
        }
        while rows.last?.isEmpty == true { rows.removeLast() }
        return rows
    }

    static func columnIndex(_ ref: String) -> Int {
        var n = 0
        for c in ref.unicodeScalars {
            guard c.value >= 65, c.value <= 90 else { break }
            n = n * 26 + Int(c.value - 64)
        }
        return max(n - 1, 0)
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        switch name {
        case "row": row = []
        case "c":
            type = attributes["t"] ?? ""
            column = attributes["r"].map(Self.columnIndex) ?? row.count
            value = ""
        case "v", "t": inValue = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { if inValue { value += string } }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch name {
        case "v", "t": inValue = false
        case "c":
            var text = value
            if type == "s", let i = Int(value), i < shared.count { text = shared[i] }
            if type == "b" { text = value == "1" ? "TRUE" : "FALSE" }
            text = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "|", with: "｜")
            while row.count < column { row.append("") }
            if row.count == column { row.append(text) } else if column < row.count { row[column] = text }
        case "row": rows.append(row)
        default: break
        }
    }
}

/// ppt/slides/slideN.xml: <a:p> ごとに、中の <a:t> をつないだ段落
private final class Paragraphs: NSObject, XMLParserDelegate {
    var lines: [String] = []
    var current = ""
    var inText = false

    static func parse(_ data: Data) -> [String] {
        let me = Paragraphs()
        let parser = XMLParser(data: data)
        parser.delegate = me
        parser.parse()
        return me.lines
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        if name == "a:p" { current = "" }
        if name == "a:t" { inText = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { if inText { current += string } }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "a:t" { inText = false }
        if name == "a:p", !current.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(current) }
    }
}
