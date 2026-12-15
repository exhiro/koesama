// 項目の順を保つ JSON。書き方は Python の json.dumps(ensure_ascii=False) と同じ（区切りは ", " と ": "）。
import Foundation

public indirect enum JSON: Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSON])
    case object([(String, JSON)])

    public static func == (a: JSON, b: JSON) -> Bool {
        switch (a, b) {
        case (.null, .null): return true
        case let (.bool(x), .bool(y)): return x == y
        case let (.int(x), .int(y)): return x == y
        case let (.double(x), .double(y)): return x == y
        case let (.int(x), .double(y)), let (.double(y), .int(x)): return Double(x) == y
        case let (.string(x), .string(y)): return x == y
        case let (.array(x), .array(y)): return x == y
        case let (.object(x), .object(y)):
            return x.count == y.count && x.allSatisfy { k, v in y.first(where: { $0.0 == k })?.1 == v }
        default: return false
        }
    }

    public subscript(key: String) -> JSON? {
        if case .object(let items) = self { return items.last(where: { $0.0 == key })?.1 }
        return nil
    }

    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    /// 整数（Python の isinstance(x, int) and not isinstance(x, bool)）
    public var int: Int? { if case .int(let i) = self { return i }; return nil }
    public var number: Double? {
        switch self {
        case .int(let i): return Double(i)
        case .double(let d): return d
        default: return nil
        }
    }
    public var isNull: Bool { if case .null = self { return true }; return false }

    // MARK: 書き出し

    public var text: String {
        var out = ""
        write(&out)
        return out
    }

    func write(_ out: inout String) {
        switch self {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .int(let i): out += String(i)
        case .double(let d): out += JSON.pythonFloat(d)
        case .string(let s): JSON.quote(s, &out)
        case .array(let items):
            out += "["
            for (i, v) in items.enumerated() {
                if i > 0 { out += ", " }
                v.write(&out)
            }
            out += "]"
        case .object(let items):
            out += "{"
            for (i, (k, v)) in items.enumerated() {
                if i > 0 { out += ", " }
                JSON.quote(k, &out)
                out += ": "
                v.write(&out)
            }
            out += "}"
        }
    }

    /// Python の repr(float) と同じ書き方（1.0、0.25、1e-05、1e+16）。Swift の description は同じ最短の表し方をする
    static func pythonFloat(_ d: Double) -> String {
        if d.isNaN { return "NaN" }
        if d.isInfinite { return d > 0 ? "Infinity" : "-Infinity" }
        return "\(d)"
    }

    static func quote(_ s: String, _ out: inout String) {
        out += "\""
        for c in s.unicodeScalars {
            switch c {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if c.value < 0x20 {
                    out += String(format: "\\u%04x", c.value)
                } else if (0xD800...0xDFFF).contains(c.value) {
                    out += String(format: "\\u%04x", c.value)
                } else {
                    out.unicodeScalars.append(c)
                }
            }
        }
        out += "\""
    }

    // MARK: 読み込み

    public static func parse(_ text: String) throws -> JSON {
        var p = Parser(Array(text.utf8))
        p.space()
        let v = try p.value()
        p.space()
        if p.i != p.b.count { throw JSONError.trailing }
        return v
    }

    enum JSONError: Error, CustomStringConvertible {
        case unexpected(Int), trailing, badString, badNumber
        var description: String {
            switch self {
            case .unexpected(let i): return "Expecting value: char \(i)"
            case .trailing: return "Extra data"
            case .badString: return "Invalid string"
            case .badNumber: return "Invalid number"
            }
        }
    }

    struct Parser {
        let b: [UInt8]
        var i = 0
        init(_ b: [UInt8]) { self.b = b }

        mutating func space() { while i < b.count, [0x20, 0x09, 0x0A, 0x0D].contains(b[i]) { i += 1 } }

        mutating func literal(_ s: String) -> Bool {
            let u = Array(s.utf8)
            if i + u.count <= b.count && Array(b[i..<(i + u.count)]) == u { i += u.count; return true }
            return false
        }

        mutating func value() throws -> JSON {
            guard i < b.count else { throw JSONError.unexpected(i) }
            switch b[i] {
            case UInt8(ascii: "{"):
                i += 1; space()
                var items: [(String, JSON)] = []
                if i < b.count, b[i] == UInt8(ascii: "}") { i += 1; return .object(items) }
                while true {
                    space()
                    guard i < b.count, b[i] == UInt8(ascii: "\"") else { throw JSONError.unexpected(i) }
                    let k = try string()
                    space()
                    guard i < b.count, b[i] == UInt8(ascii: ":") else { throw JSONError.unexpected(i) }
                    i += 1; space()
                    items.append((k, try value()))
                    space()
                    guard i < b.count else { throw JSONError.unexpected(i) }
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    if b[i] == UInt8(ascii: "}") { i += 1; return .object(items) }
                    throw JSONError.unexpected(i)
                }
            case UInt8(ascii: "["):
                i += 1; space()
                var items: [JSON] = []
                if i < b.count, b[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                while true {
                    space()
                    items.append(try value())
                    space()
                    guard i < b.count else { throw JSONError.unexpected(i) }
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    if b[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                    throw JSONError.unexpected(i)
                }
            case UInt8(ascii: "\""):
                return .string(try string())
            default:
                if literal("null") { return .null }
                if literal("true") { return .bool(true) }
                if literal("false") { return .bool(false) }
                if literal("NaN") { return .double(.nan) }
                if literal("Infinity") { return .double(.infinity) }
                if literal("-Infinity") { return .double(-.infinity) }
                return try number()
            }
        }

        mutating func number() throws -> JSON {
            let start = i
            if i < b.count, b[i] == UInt8(ascii: "-") { i += 1 }
            var isFloat = false
            while i < b.count {
                let c = b[i]
                if (0x30...0x39).contains(c) { i += 1 } else if c == UInt8(ascii: ".") || c == UInt8(ascii: "e") || c == UInt8(ascii: "E") || ((c == UInt8(ascii: "+") || c == UInt8(ascii: "-")) && isFloat) {
                    isFloat = true; i += 1
                } else { break }
            }
            let s = String(decoding: b[start..<i], as: UTF8.self)
            if s.isEmpty || s == "-" { throw JSONError.unexpected(start) }
            if !isFloat, let v = Int(s) { return .int(v) }
            guard let d = Double(s) else { throw JSONError.badNumber }
            return .double(d)
        }

        mutating func string() throws -> String {
            i += 1
            var out = [UInt8]()
            var scalars = String.UnicodeScalarView()
            func flush() { scalars.append(contentsOf: String(decoding: out, as: UTF8.self).unicodeScalars); out.removeAll() }
            while i < b.count {
                let c = b[i]
                if c == UInt8(ascii: "\"") { i += 1; flush(); return String(scalars) }
                if c == UInt8(ascii: "\\") {
                    i += 1
                    guard i < b.count else { throw JSONError.badString }
                    let e = b[i]; i += 1
                    switch e {
                    case UInt8(ascii: "n"): out.append(0x0A)
                    case UInt8(ascii: "t"): out.append(0x09)
                    case UInt8(ascii: "r"): out.append(0x0D)
                    case UInt8(ascii: "b"): out.append(0x08)
                    case UInt8(ascii: "f"): out.append(0x0C)
                    case UInt8(ascii: "/"): out.append(0x2F)
                    case UInt8(ascii: "\\"): out.append(0x5C)
                    case UInt8(ascii: "\""): out.append(0x22)
                    case UInt8(ascii: "u"):
                        guard i + 4 <= b.count, var v = UInt32(String(decoding: b[i..<(i + 4)], as: UTF8.self), radix: 16) else { throw JSONError.badString }
                        i += 4
                        if (0xD800...0xDBFF).contains(v), i + 6 <= b.count, b[i] == UInt8(ascii: "\\"), b[i + 1] == UInt8(ascii: "u"),
                           let low = UInt32(String(decoding: b[(i + 2)..<(i + 6)], as: UTF8.self), radix: 16), (0xDC00...0xDFFF).contains(low) {
                            v = 0x10000 + ((v - 0xD800) << 10) + (low - 0xDC00)
                            i += 6
                        }
                        flush()
                        // 対にならないサロゲートは Swift の文字列に入らないので、置き換え文字にする
                        scalars.append(Unicode.Scalar(v) ?? "\u{FFFD}")
                    default: throw JSONError.badString
                    }
                    continue
                }
                if c < 0x20 { throw JSONError.badString }
                out.append(c)
                i += 1
            }
            throw JSONError.badString
        }
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral, ExpressibleByNilLiteral, ExpressibleByFloatLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(nilLiteral: ()) { self = .null }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(_ s: String?) { self = s.map { .string($0) } ?? .null }
}

/// Python の round(x, n)（偶数への丸め。小数の表し方の誤差まで同じにはならないが、記録の値には十分）
func pyRound(_ x: Double, _ digits: Int) -> Double {
    let m = pow(10.0, Double(digits))
    return (x * m).rounded(.toNearestOrEven) / m
}
