// SentencePiece（Apache-2.0、Google）の、Haas のトークナイザに要る分だけを写したもの:
// model ファイルの読み込み、正規化（埋め込みの変換表 precompiled_charsmap）、BPE での分割、バイトへの戻し、解読。
// 手順は sentencepiece の normalizer.cc・bpe_model.cc・sentencepiece_processor.cc と同じにしてある
// （語彙の後押しのトークン列が Python 版と同じになるように）。
import Foundation

public final class SentencePiece: @unchecked Sendable {
    enum PieceType: Int { case normal = 1, unknown = 2, control = 3, userDefined = 4, unused = 5, byte = 6 }

    struct Piece {
        var piece: String
        var score: Float
        var type: PieceType
    }

    private(set) var pieces: [Piece] = []
    private var normalIDs: [String: Int] = [:]  // NORMAL / USER_DEFINED / UNUSED
    private var reservedIDs: [String: Int] = [:]  // それ以外（UNKNOWN、CONTROL、BYTE）
    private(set) var unkID = 0
    private var byteFallback = false
    private var modelType = 1
    // 正規化
    private var addDummyPrefix = true
    private var removeExtraWhitespaces = true
    private var escapeWhitespaces = true
    private var trie: [UInt32] = []
    private var normalized: [UInt8] = []

    public var vocabSize: Int { pieces.count }

    public init(url: URL) throws {
        try parse([UInt8](Data(contentsOf: url)))
        for (i, p) in pieces.enumerated() {
            let normal = p.type == .normal || p.type == .userDefined || p.type == .unused
            if normal { normalIDs[p.piece] = normalIDs[p.piece] ?? i } else { reservedIDs[p.piece] = reservedIDs[p.piece] ?? i }
            if p.type == .unknown { unkID = i }
        }
        guard modelType == 2 else { throw SentencePieceError.unsupported("model_type \(modelType)（BPE だけに対応）") }
        if pieces.contains(where: { $0.type == .userDefined }) { throw SentencePieceError.unsupported("user_defined の piece") }
    }

    enum SentencePieceError: Error { case badModel, unsupported(String) }

    // MARK: 読み込み（protobuf）

    private func parse(_ data: [UInt8]) throws {
        var i = 0
        try readMessage(data, &i, data.count) { field, wire, bytes in
            switch (field, wire) {
            case (1, 2): try self.readPiece(bytes)
            case (2, 2): try self.readTrainer(bytes)
            case (3, 2): try self.readNormalizer(bytes)
            default: break
            }
        }
    }

    private func readPiece(_ b: ArraySlice<UInt8>) throws {
        var p = Piece(piece: "", score: 0, type: .normal)
        let bytes = Array(b)
        var i = 0
        try readMessage(bytes, &i, bytes.count) { field, wire, bytes in
            switch (field, wire) {
            case (1, 2): p.piece = String(decoding: bytes, as: UTF8.self)
            case (2, 5): p.score = bytes.withUnsafeBytes { Float(bitPattern: UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            case (3, 0): p.type = PieceType(rawValue: Int(SentencePiece.varint(bytes))) ?? .normal
            default: break
            }
        }
        pieces.append(p)
    }

    private func readTrainer(_ b: ArraySlice<UInt8>) throws {
        let bytes = Array(b)
        var i = 0
        try readMessage(bytes, &i, bytes.count) { field, wire, bytes in
            switch (field, wire) {
            case (3, 0): self.modelType = Int(SentencePiece.varint(bytes))
            case (35, 0): self.byteFallback = SentencePiece.varint(bytes) != 0
            default: break
            }
        }
    }

    private func readNormalizer(_ b: ArraySlice<UInt8>) throws {
        let message = Array(b)
        var i = 0
        var charsmap: [UInt8] = []
        try readMessage(message, &i, message.count) { field, wire, bytes in
            switch (field, wire) {
            case (2, 2): charsmap = Array(bytes)
            case (3, 0): self.addDummyPrefix = SentencePiece.varint(bytes) != 0
            case (4, 0): self.removeExtraWhitespaces = SentencePiece.varint(bytes) != 0
            case (5, 0): self.escapeWhitespaces = SentencePiece.varint(bytes) != 0
            default: break
            }
        }
        guard charsmap.count >= 4 else { return }
        let trieSize = Int(UInt32(charsmap[0]) | UInt32(charsmap[1]) << 8 | UInt32(charsmap[2]) << 16 | UInt32(charsmap[3]) << 24)
        guard trieSize % 4 == 0, 4 + trieSize <= charsmap.count else { throw SentencePieceError.badModel }
        trie = (0..<(trieSize / 4)).map { k in
            let o = 4 + k * 4
            return UInt32(charsmap[o]) | UInt32(charsmap[o + 1]) << 8 | UInt32(charsmap[o + 2]) << 16 | UInt32(charsmap[o + 3]) << 24
        }
        normalized = Array(charsmap[(4 + trieSize)...])
    }

    /// varint の値。field の中身（varint の時は、その varint のバイト）を渡す
    static func varint(_ b: ArraySlice<UInt8>) -> UInt64 {
        var v: UInt64 = 0, shift: UInt64 = 0
        for x in b {
            v |= UInt64(x & 0x7F) << shift
            if x < 0x80 { break }
            shift += 7
        }
        return v
    }

    private func readMessage(_ data: [UInt8], _ i: inout Int, _ end: Int, _ each: (Int, Int, ArraySlice<UInt8>) throws -> Void) throws {
        func next() throws -> UInt64 {
            var v: UInt64 = 0, shift: UInt64 = 0
            while true {
                guard i < end else { throw SentencePieceError.badModel }
                let b = data[i]; i += 1
                v |= UInt64(b & 0x7F) << shift
                if b < 0x80 { return v }
                shift += 7
            }
        }
        while i < end {
            let key = try next()
            let field = Int(key >> 3), wire = Int(key & 7)
            switch wire {
            case 0:
                let start = i
                _ = try next()
                try each(field, wire, data[start..<i])
            case 1:
                guard i + 8 <= end else { throw SentencePieceError.badModel }
                try each(field, wire, data[i..<(i + 8)]); i += 8
            case 2:
                let n = Int(try next())
                guard i + n <= end else { throw SentencePieceError.badModel }
                try each(field, wire, data[i..<(i + n)]); i += n
            case 5:
                guard i + 4 <= end else { throw SentencePieceError.badModel }
                try each(field, wire, data[i..<(i + 4)]); i += 4
            default:
                throw SentencePieceError.badModel
            }
        }
    }

    // MARK: 正規化（normalizer.cc）

    /// Darts の double array で、先頭から一致する最長の規則を探す。(長さ, 置き換え先の位置)
    private func longestRule(_ key: ArraySlice<UInt8>) -> (Int, Int) {
        if trie.isEmpty { return (0, 0) }
        func offset(_ u: UInt32) -> UInt32 { (u >> 10) << ((u & (1 << 9)) >> 6) }
        func label(_ u: UInt32) -> UInt32 { u & ((1 << 31) | 0xFF) }
        func hasLeaf(_ u: UInt32) -> Bool { (u >> 8) & 1 == 1 }
        func value(_ u: UInt32) -> UInt32 { u & ((1 << 31) - 1) }
        var longest = (0, 0)
        var pos = Int(offset(trie[0]))
        for (n, byte) in key.enumerated() {
            pos ^= Int(byte)
            guard pos < trie.count else { break }
            let unit = trie[pos]
            if label(unit) != UInt32(byte) { break }
            pos ^= Int(offset(unit))
            if hasLeaf(unit) {
                guard pos < trie.count else { break }
                if longest.0 == 0 || n + 1 > longest.0 { longest = (n + 1, Int(value(trie[pos]))) }
            }
        }
        return longest
    }

    /// UTF-8 の1文字の長さ。正しくない並びなら nil（string_util::IsValidDecodeUTF8）
    static func utf8Length(_ b: ArraySlice<UInt8>) -> Int? {
        guard let first = b.first else { return nil }
        let n: Int
        switch first {
        case 0x00...0x7F: return 1
        case 0xC2...0xDF: n = 2
        case 0xE0...0xEF: n = 3
        case 0xF0...0xF4: n = 4
        default: return nil
        }
        guard b.count >= n else { return nil }
        // 2バイト目以降は 10xxxxxx。過長な表し方・サロゲート・範囲外を除く
        let s = b.startIndex
        for k in 1..<n where b[s + k] & 0xC0 != 0x80 { return nil }
        let second = b[s + 1]
        if first == 0xE0 && second < 0xA0 { return nil }
        if first == 0xED && second > 0x9F { return nil }
        if first == 0xF0 && second < 0x90 { return nil }
        if first == 0xF4 && second > 0x8F { return nil }
        return n
    }

    static let space = Array("▁".utf8)

    func normalize(_ text: String) -> [UInt8] {
        var input = Array(text.utf8)[...]
        var out: [UInt8] = []
        if input.isEmpty { return out }
        if removeExtraWhitespaces {
            while input.first == 0x20 { input = input.dropFirst() }
            if input.isEmpty { return out }
        }
        var prevSpace = removeExtraWhitespaces
        if addDummyPrefix { out += escapeWhitespaces ? SentencePiece.space : [0x20] }
        while !input.isEmpty {
            var piece: [UInt8]
            let consumed: Int
            let (length, at) = longestRule(input)
            if length > 0 {
                var end = at
                while end < normalized.count && normalized[end] != 0 { end += 1 }
                piece = Array(normalized[at..<end])
                consumed = length
            } else if let n = SentencePiece.utf8Length(input) {
                piece = Array(input.prefix(n))
                consumed = n
            } else {
                piece = [0xEF, 0xBF, 0xBD]
                consumed = 1
            }
            if prevSpace { while piece.first == 0x20 { piece.removeFirst() } }
            if !piece.isEmpty {
                for b in piece {
                    if escapeWhitespaces && b == 0x20 { out += SentencePiece.space } else { out.append(b) }
                }
                prevSpace = piece.last == 0x20
            }
            input = input.dropFirst(consumed)
            prevSpace = prevSpace && removeExtraWhitespaces
        }
        if removeExtraWhitespaces {
            let s = escapeWhitespaces ? SentencePiece.space : [0x20]
            while out.count >= s.count && Array(out.suffix(s.count)) == s { out.removeLast(s.count) }
        }
        return out
    }

    // MARK: 分割（bpe_model.cc）

    public func pieceToID(_ piece: String) -> Int {
        reservedIDs[piece] ?? normalIDs[piece] ?? unkID
    }

    public func idToPiece(_ id: Int) -> String { id >= 0 && id < pieces.count ? pieces[id].piece : "" }

    public func encode(_ input: String) -> [Int] {
        let norm = normalize(input)
        if norm.isEmpty { return [] }
        // 1文字ずつの記号にする
        struct Symbol { var start: Int; var length: Int; var prev: Int; var next: Int }
        var symbols: [Symbol] = []
        var i = 0
        while i < norm.count {
            let n = min(SentencePiece.oneCharLength(norm[i]), norm.count - i)
            symbols.append(Symbol(start: i, length: n, prev: symbols.count - 1, next: i + n < norm.count ? symbols.count + 1 : -1))
            i += n
        }
        func slice(_ start: Int, _ length: Int) -> String { String(decoding: norm[start..<(start + length)], as: UTF8.self) }
        struct Pair { let left: Int; let right: Int; let score: Float; let size: Int }
        var agenda = Heap<Pair> { a, b in a.score > b.score || (a.score == b.score && a.left < b.left) }
        func addPair(_ left: Int, _ right: Int) {
            if left == -1 || right == -1 { return }
            let s = symbols[left], size = s.length + symbols[right].length
            guard let id = normalIDs[slice(s.start, size)] else { return }
            agenda.push(Pair(left: left, right: right, score: pieces[id].score, size: size))
        }
        for k in 1..<max(symbols.count, 1) { addPair(k - 1, k) }
        while let top = agenda.pop() {
            let l = symbols[top.left], r = symbols[top.right]
            if l.length == 0 || r.length == 0 || l.length + r.length != top.size { continue }
            symbols[top.left].length = l.length + r.length
            symbols[top.left].next = r.next
            if r.next >= 0 { symbols[r.next].prev = top.left }
            symbols[top.right].length = 0
            addPair(symbols[top.left].prev, top.left)
            addPair(top.left, symbols[top.left].next)
        }
        var ids: [Int] = []
        var k = 0
        while k != -1 {
            let s = symbols[k]
            let piece = slice(s.start, s.length)
            let id = pieceToID(piece)
            if id == unkID && byteFallback {
                // 分からない piece は、UTF-8 のバイトに分ける（<0xE9> のような piece）
                for b in norm[s.start..<(s.start + s.length)] { ids.append(pieceToID(String(format: "<0x%02X>", b))) }
            } else {
                ids.append(id)
            }
            k = s.next
        }
        return ids
    }

    /// string_util::OneCharLen（先頭のバイトだけで決める）
    static func oneCharLength(_ b: UInt8) -> Int {
        switch b >> 4 {
        case 0xC, 0xD: return 2
        case 0xE: return 3
        case 0xF: return 4
        default: return 1
        }
    }

    // MARK: 解読

    public func decode(_ ids: [Int]) -> String {
        var bytes: [UInt8] = []
        var out = ""
        func flush() {
            if !bytes.isEmpty { out += String(decoding: bytes, as: UTF8.self); bytes.removeAll() }
        }
        for id in ids where id >= 0 && id < pieces.count {
            let p = pieces[id]
            switch p.type {
            case .control: continue
            case .byte:
                bytes.append(UInt8(p.piece.dropFirst(3).dropLast(), radix: 16) ?? 0)
            case .unknown:
                flush(); out += " ⁇ "
            default:
                flush(); out += p.piece.replacingOccurrences(of: "▁", with: " ")
            }
        }
        flush()
        if addDummyPrefix && out.hasPrefix(" ") { out.removeFirst() }
        return out
    }
}

/// 優先度つきの待ち行列（std::priority_queue と同じく、いちばん「先」のものを出す）
struct Heap<T> {
    private var items: [T] = []
    let before: (T, T) -> Bool

    init(_ before: @escaping (T, T) -> Bool) { self.before = before }

    mutating func push(_ x: T) {
        items.append(x)
        var i = items.count - 1
        while i > 0 {
            let parent = (i - 1) / 2
            if !before(items[i], items[parent]) { break }
            items.swapAt(i, parent)
            i = parent
        }
    }

    mutating func pop() -> T? {
        guard !items.isEmpty else { return nil }
        let top = items[0]
        let last = items.removeLast()
        if !items.isEmpty {
            items[0] = last
            var i = 0
            while true {
                let l = 2 * i + 1, r = l + 1
                var best = i
                if l < items.count && before(items[l], items[best]) { best = l }
                if r < items.count && before(items[r], items[best]) { best = r }
                if best == i { break }
                items.swapAt(i, best)
                i = best
            }
        }
        return top
    }
}
