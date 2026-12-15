// 文字列の扱いを Python のエンジンにそろえるための道具。
// Python の str は「コードポイントの列」なので、長さ・位置・切り出しはすべて Unicode.Scalar の配列で行う
// （Swift の String の Character は書記素のかたまりで、数え方が違う）。
import Foundation

public typealias Scalars = [Unicode.Scalar]

extension String {
    var scalars: Scalars { Array(unicodeScalars) }
    init(_ scalars: some Sequence<Unicode.Scalar>) {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        self.init(view)
    }
    /// Python の len
    var pyCount: Int { unicodeScalars.count }
}

extension Unicode.Scalar {
    var str: String { String(Character(self)) }
}

enum Py {
    /// str.lower()（1文字が複数文字になることがある）
    static func lower(_ c: Unicode.Scalar) -> Scalars { c.str.lowercased().scalars }
    static func lower(_ s: String) -> String { s.lowercased() }

    /// str.isdigit(): 数字の種類が Decimal か Digit
    static func isDigit(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.numericType {
        case .decimal?, .digit?: return true
        default: return false
        }
    }

    /// str.isalpha(): 一般カテゴリが L*（Lu Ll Lt Lm Lo）
    static func isAlpha(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    /// str.isspace(): Python の定義（双方向の種類が WS・B・S か、カテゴリが Zs）
    static func isSpace(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x09...0x0D, 0x1C...0x1F, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            return true
        default:
            return false
        }
    }

    static func isASCIIAlpha(_ c: Unicode.Scalar) -> Bool {
        (0x41...0x5A).contains(c.value) || (0x61...0x7A).contains(c.value)
    }

    static func isASCIIUpper(_ c: Unicode.Scalar) -> Bool { (0x41...0x5A).contains(c.value) }

    /// str.strip(chars)
    static func strip(_ s: Scalars, _ chars: Set<Unicode.Scalar>) -> Scalars {
        var a = 0, b = s.count
        while a < b, chars.contains(s[a]) { a += 1 }
        while b > a, chars.contains(s[b - 1]) { b -= 1 }
        return Array(s[a..<b])
    }

    static func rstrip(_ s: Scalars, _ chars: Set<Unicode.Scalar>) -> Scalars {
        var b = s.count
        while b > 0, chars.contains(s[b - 1]) { b -= 1 }
        return Array(s[..<b])
    }

    /// 空白（isspace）での strip()
    static func strip(_ s: String) -> String {
        let a = s.scalars
        var i = 0, j = a.count
        while i < j, isSpace(a[i]) { i += 1 }
        while j > i, isSpace(a[j - 1]) { j -= 1 }
        return String(a[i..<j])
    }

    /// s[:n]（n が負なら後ろから数える。Python の切り出しと同じく範囲の外は詰める）
    static func prefix(_ s: Scalars, _ n: Int) -> Scalars {
        let end = n < 0 ? max(0, s.count + n) : min(n, s.count)
        return Array(s[..<end])
    }

    /// 部分列の位置（str.find / rfind）。見つからなければ -1
    static func rfind(_ s: Scalars, _ sub: Scalars) -> Int {
        if sub.isEmpty { return s.count }
        if sub.count > s.count { return -1 }
        var i = s.count - sub.count
        while i >= 0 {
            if Array(s[i..<(i + sub.count)]) == sub { return i }
            i -= 1
        }
        return -1
    }

    static func contains(_ s: Scalars, _ sub: Scalars) -> Bool {
        if sub.isEmpty { return true }
        if sub.count > s.count { return false }
        for i in 0...(s.count - sub.count) where s[i] == sub[0] && Array(s[i..<(i + sub.count)]) == sub { return true }
        return false
    }

    static func hasSuffix(_ s: Scalars, _ suffix: Scalars) -> Bool {
        suffix.count <= s.count && Array(s[(s.count - suffix.count)...]) == suffix
    }

    /// 行に分ける（str.splitlines()。区切りは Python と同じ文字）
    static func splitlines(_ s: String) -> [String] {
        var out: [String] = []
        var line = Scalars()
        let a = s.scalars
        var i = 0
        while i < a.count {
            let c = a[i]
            switch c.value {
            case 0x0A, 0x0B, 0x0C, 0x1C, 0x1D, 0x1E, 0x85, 0x2028, 0x2029:
                out.append(String(line)); line = []
            case 0x0D:
                out.append(String(line)); line = []
                if i + 1 < a.count, a[i + 1].value == 0x0A { i += 1 }
            default:
                line.append(c)
            }
            i += 1
        }
        if !line.isEmpty { out.append(String(line)) }
        return out
    }

    /// 文字列の大小（Python の str の比較: コードポイントの辞書順）
    static func less(_ a: Scalars, _ b: Scalars) -> Bool {
        for (x, y) in zip(a, b) where x != y { return x.value < y.value }
        return a.count < b.count
    }
}

/// 足した順を覚える辞書（Python の dict と同じ並び）
public struct OrderedDict<Key: Hashable, Value> {
    private(set) var keys: [Key] = []
    private var storage: [Key: Value] = [:]

    public init() {}

    public subscript(key: Key) -> Value? {
        get { storage[key] }
        set {
            if let newValue {
                if storage.updateValue(newValue, forKey: key) == nil { keys.append(key) }
            } else if storage.removeValue(forKey: key) != nil {
                keys.removeAll { $0 == key }
            }
        }
    }

    public var count: Int { keys.count }
    public var isEmpty: Bool { keys.isEmpty }
    public var items: [(Key, Value)] { keys.map { ($0, storage[$0]!) } }
    public var values: [Value] { keys.map { storage[$0]! } }
    func contains(_ key: Key) -> Bool { storage[key] != nil }
}

/// NSRegularExpression を Python の re のように使う（位置はコードポイントで返す）
struct Regex {
    let re: NSRegularExpression

    init(_ pattern: String, multiline: Bool = false) {
        re = try! NSRegularExpression(pattern: pattern, options: multiline ? [.anchorsMatchLines] : [])
    }

    struct Match {
        let range: Range<Int>  // コードポイントの位置
        let groups: [String?]
        var text: String { groups[0]! }
        func group(_ i: Int) -> String? { groups[i] }
    }

    func finditer(_ s: String) -> [Match] {
        let ns = s as NSString
        // UTF-16 の位置 → コードポイントの位置
        var map = [Int](repeating: 0, count: ns.length + 1)
        var cp = 0, u = 0
        for c in s.unicodeScalars {
            map[u] = cp
            if c.value > 0xFFFF { map[u + 1] = cp }
            u += c.value > 0xFFFF ? 2 : 1
            cp += 1
        }
        map[ns.length] = cp
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            let groups = (0..<m.numberOfRanges).map { i -> String? in
                let r = m.range(at: i)
                return r.location == NSNotFound ? nil : ns.substring(with: r)
            }
            return Match(range: map[m.range.location]..<map[m.range.location + m.range.length], groups: groups)
        }
    }

    func fullmatch(_ s: String) -> Bool {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, options: [.anchored], range: NSRange(location: 0, length: ns.length)) else { return false }
        if m.range.length == ns.length { return true }
        // 最初の一致が短くても、全体に一致する読み方があるかもしれない（Python の fullmatch）
        let whole = try! NSRegularExpression(pattern: "(?:" + re.pattern + ")\\z", options: re.options)
        return whole.firstMatch(in: s, options: [.anchored], range: NSRange(location: 0, length: ns.length)) != nil
    }

    /// re.sub(pattern, function, s)
    func sub(_ s: String, _ replace: (Match) -> String) -> String {
        let a = s.scalars
        var out = Scalars()
        var last = 0
        for m in finditer(s) {
            out += a[last..<m.range.lowerBound]
            out += replace(m).scalars
            last = m.range.upperBound
        }
        out += a[last...]
        return String(out)
    }

    static func escape(_ s: String) -> String { NSRegularExpression.escapedPattern(for: s) }
}
