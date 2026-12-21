import SwiftUI

/// チャットの返事の Markdown（2.0.0b6）。部品を足さず、自前で読む。
/// 標準の読み取り（AttributedString(markdown:)）は、見出し・箇条書きを文字のまま出し、
/// 「**「絶望」**です」のように日本語のかっこの前後の ** を太字にできなかった（CommonMark の区切りの決まりが、空白で語を分ける言葉向けのため）
enum ChatMarkdown {
    enum Block: Equatable {
        case heading(Int, String)
        case paragraph(String)
        case bullet(Int, String)  // 字下げの段、文
        case numbered(Int, String, String)  // 字下げの段、番号、文
        case quote(String)
        case code(String)
        case rule
        case table([[String]])
    }

    static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        var table: [[String]] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
            if !table.isEmpty { blocks.append(.table(table)) }
            table = []
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.replacingOccurrences(of: "\t", with: "    ")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if var lines = code {
                if trimmed.hasPrefix("```") {
                    blocks.append(.code(lines.joined(separator: "\n")))
                    code = nil
                } else {
                    lines.append(raw)
                    code = lines
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                flush()
                code = []
                continue
            }
            if trimmed.isEmpty {
                flush()
                continue
            }
            // 表: | で始まる行。区切りの行（|---|）は飛ばす
            if trimmed.hasPrefix("|") {
                if !paragraph.isEmpty {
                    blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                    paragraph = []
                }
                var cells = trimmed.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.first == "" { cells.removeFirst() }
                if cells.last == "" { cells.removeLast() }
                if !cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-:".contains($0) } }) { table.append(cells) }
                continue
            }
            if !table.isEmpty { flush() }
            let indent = (line.prefix { $0 == " " }.count) / 2
            if let level = heading(trimmed) {
                flush()
                blocks.append(.heading(level, String(trimmed.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
            } else if trimmed.count >= 3, Set(trimmed.replacingOccurrences(of: " ", with: "")).count == 1, "-*_".contains(trimmed.first!) {
                flush()
                blocks.append(.rule)
            } else if let rest = bullet(trimmed) {
                flush()
                blocks.append(.bullet(min(indent, 4), rest))
            } else if let (number, rest) = numbered(trimmed) {
                flush()
                blocks.append(.numbered(min(indent, 4), number, rest))
            } else if trimmed.hasPrefix(">") {
                flush()
                blocks.append(.quote(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))
            } else if case .bullet(let level, let previous)? = blocks.last, paragraph.isEmpty, indent > 0 {
                blocks[blocks.count - 1] = .bullet(level, previous + "\n" + trimmed)  // 箇条書きの続きの行
            } else if case .numbered(let level, let n, let previous)? = blocks.last, paragraph.isEmpty, indent > 0 {
                blocks[blocks.count - 1] = .numbered(level, n, previous + "\n" + trimmed)
            } else {
                paragraph.append(trimmed)
            }
        }
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }  // 作りかけ（流れてくる途中）
        flush()
        return blocks
    }

    private static func heading(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard hashes >= 1, hashes <= 6 else { return nil }
        let rest = line.dropFirst(hashes)
        return rest.isEmpty || rest.first == " " ? hashes : nil
    }

    private static func bullet(_ line: String) -> String? {
        for mark in ["- ", "* ", "+ ", "・", "• "] where line.hasPrefix(mark) {
            let rest = String(line.dropFirst(mark.count)).trimmingCharacters(in: .whitespaces)
            // チェックリスト（「- [ ] 項目」）は印で
            if rest.hasPrefix("[ ]") { return "☐ " + rest.dropFirst(3).trimmingCharacters(in: .whitespaces) }
            if rest.lowercased().hasPrefix("[x]") { return "☑ " + rest.dropFirst(3).trimmingCharacters(in: .whitespaces) }
            return rest
        }
        return nil
    }

    private static func numbered(_ line: String) -> (String, String)? {
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let rest = line.dropFirst(digits.count)
        guard let mark = rest.first, mark == "." || mark == ")" , rest.dropFirst().first == " " else { return nil }
        return (String(digits), String(rest.dropFirst(2)))
    }

    /// 1行の中の飾り: **太字**、__太字__、*斜体*、`コード`、~~取り消し~~、[文](URL)。
    /// 日本語では区切りの前後に空白が無いので、閉じる印が同じ行にあれば、前後の文字を問わずに飾る
    static func inline(_ text: String) -> AttributedString {
        var out = AttributedString()
        let chars = Array(text)
        var plain = ""
        var i = 0
        func emit(_ s: String, _ intent: InlinePresentationIntent? = nil, link: URL? = nil) {
            if !plain.isEmpty {
                out += AttributedString(plain)
                plain = ""
            }
            var part = intent == nil ? AttributedString(s) : inline(s)
            if let intent {
                if intent == .code {
                    part = AttributedString(s)
                }
                for run in part.runs {
                    let existing = part[run.range].inlinePresentationIntent ?? []
                    part[run.range].inlinePresentationIntent = existing.union(intent)
                }
            }
            if let link { part.link = link }
            out += part
        }
        func find(_ mark: [Character], from start: Int) -> Int? {
            var j = start
            while j + mark.count <= chars.count {
                if chars[j] == "\n" { return nil }
                if Array(chars[j ..< j + mark.count]) == mark { return j }
                j += 1
            }
            return nil
        }
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count, "*_`[]~#\\".contains(chars[i + 1]) {
                plain.append(chars[i + 1])
                i += 2
                continue
            }
            if c == "`", let end = find(["`"], from: i + 1), end > i + 1 {
                emit(String(chars[i + 1 ..< end]), .code)
                i = end + 1
                continue
            }
            if (c == "*" || c == "_"), i + 1 < chars.count, chars[i + 1] == c, let end = find([c, c], from: i + 2), end > i + 2 {
                emit(String(chars[i + 2 ..< end]), .stronglyEmphasized)
                i = end + 2
                continue
            }
            if c == "~", i + 1 < chars.count, chars[i + 1] == "~", let end = find(["~", "~"], from: i + 2), end > i + 2 {
                emit(String(chars[i + 2 ..< end]), .strikethrough)
                i = end + 2
                continue
            }
            // 斜体は * だけ（_ は名前の中に多い）。開く印の後ろが空白なら飾らない（「2 * 3」など）
            if c == "*", i + 1 < chars.count, chars[i + 1] != " ", let end = find(["*"], from: i + 1), end > i + 1, chars[end - 1] != " " {
                emit(String(chars[i + 1 ..< end]), .emphasized)
                i = end + 1
                continue
            }
            if c == "[", let close = find(["]"], from: i + 1), close + 1 < chars.count, chars[close + 1] == "(",
                let paren = find([")"], from: close + 2), let url = URL(string: String(chars[close + 2 ..< paren])), url.scheme != nil
            {
                emit(String(chars[i + 1 ..< close]), link: url)
                i = paren + 1
                continue
            }
            plain.append(c)
            i += 1
        }
        if !plain.isEmpty { out += AttributedString(plain) }
        return out
    }
}

struct ChatMarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(ChatMarkdown.blocks(text).enumerated()), id: \.offset) { _, block in
                view(block)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func view(_ block: ChatMarkdown.Block) -> some View {
        switch block {
        case .heading(let level, let s):
            Text(ChatMarkdown.inline(s))
                .font(level <= 1 ? .title3.bold() : level == 2 ? .headline : .callout.bold())
                .padding(.top, 4)
                .fixedSize(horizontal: false, vertical: true)
        case .paragraph(let s):
            Text(ChatMarkdown.inline(s)).fixedSize(horizontal: false, vertical: true)
        case .bullet(let level, let s):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(level == 0 ? "•" : "◦").foregroundStyle(.secondary)
                Text(ChatMarkdown.inline(s)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(level) * 16 + 2)
        case .numbered(let level, let n, let s):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(n + ".").foregroundStyle(.secondary).monospacedDigit()
                Text(ChatMarkdown.inline(s)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(level) * 16)
        case .quote(let s):
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1).fill(Color.secondary.opacity(0.5)).frame(width: 3)
                Text(ChatMarkdown.inline(s)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .code(let s):
            Text(s)
                .font(.system(.callout, design: .monospaced))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
                .fixedSize(horizontal: false, vertical: true)
        case .rule:
            Divider().padding(.vertical, 2)
        case .table(let rows):
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(ChatMarkdown.inline(cell))
                                .fontWeight(index == 0 ? .semibold : .regular)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if index == 0 { Divider() }
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.secondary.opacity(0.25)))
        }
    }
}
