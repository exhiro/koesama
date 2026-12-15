// 読みを調べる Sudachi（sudachi.rs）。engine/sudachi の C の窓口を呼ぶ。
// Python の SudachiPy（Dictionary(dict="full").tokenizer()）と同じ設定・同じ辞書で、同じ区切りと読みになる。
import CSudachi
import Foundation

public struct Morpheme {
    public let surface: String
    public let reading: String
    public let pos: [String]
    public let oov: Bool
    var length: Int { surface.pyCount }
}

public final class Sudachi: @unchecked Sendable {
    private let handle: OpaquePointer
    private let lock = NSLock()
    private var posCache: [UInt16: [String]] = [:]

    /// system.dic を開く。開けなければ nil
    public init?(dictionary: URL) {
        guard let h = kd_sudachi_open(dictionary.path) else { return nil }
        handle = h
    }

    deinit { kd_sudachi_close(handle) }

    public func tokenize(_ text: String) -> [Morpheme] {
        lock.lock()
        defer { lock.unlock() }
        // C の文字列は NUL で終わるので、NUL を含む文字は渡せない（Python 側では起きない入力。空にして扱う）
        guard !text.unicodeScalars.contains("\0"), let p = kd_sudachi_tokenize(handle, text) else { return [] }
        defer { kd_sudachi_free(p) }
        let bytes = Array(text.utf8)
        let out = Array(UnsafeBufferPointer(start: UnsafeRawPointer(p).assumingMemoryBound(to: UInt8.self), count: strlen(p)))
        var result: [Morpheme] = []
        var i = 0
        func number() -> Int {
            var n = 0
            while i < out.count, out[i] >= 0x30, out[i] <= 0x39 { n = n * 10 + Int(out[i] - 0x30); i += 1 }
            i += 1  // , か :
            return n
        }
        while i < out.count {
            let begin = number(), end = number(), pos = number(), oov = number(), length = number()
            let reading = String(decoding: out[i..<(i + length)], as: UTF8.self)
            i += length
            let surface = String(decoding: bytes[begin..<end], as: UTF8.self)
            result.append(Morpheme(surface: surface, reading: reading, pos: partOfSpeech(UInt16(pos)), oov: oov == 1))
        }
        return result
    }

    private func partOfSpeech(_ id: UInt16) -> [String] {
        if let cached = posCache[id] { return cached }
        var pos: [String] = []
        if let p = kd_sudachi_pos(handle, id) {
            pos = String(cString: p).components(separatedBy: ",")
            kd_sudachi_free(p)
        }
        posCache[id] = pos
        return pos
    }

    /// 文章の読み（カタカナ）。polish.reading と同じ
    public func reading(_ text: String) -> String {
        tokenize(text).map(\.reading).joined()
    }
}
