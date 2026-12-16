// Python の difflib.SequenceMatcher（isjunk なし、autojunk=False）を同じ手順で写したもの。
// 整え（polish）と語彙の後押し（guarded）が、Python のエンジンと同じ所を「同じ」と見なすように、手順まで同じにする。

enum Opcode: String { case equal, replace, delete, insert }

struct SequenceMatcher<T: Hashable> {
    let a: [T]
    let b: [T]
    private var b2j: [T: [Int]] = [:]

    init(_ a: [T], _ b: [T]) {
        self.a = a
        self.b = b
        for (i, elt) in b.enumerated() { b2j[elt, default: []].append(i) }
    }

    func findLongestMatch(_ alo: Int, _ ahi: Int, _ blo: Int, _ bhi: Int) -> (Int, Int, Int) {
        var besti = alo, bestj = blo, bestsize = 0
        var j2len: [Int: Int] = [:]
        if alo < ahi {
            for i in alo..<ahi {
                var newj2len: [Int: Int] = [:]
                for j in b2j[a[i]] ?? [] {
                    if j < blo { continue }
                    if j >= bhi { break }
                    let k = (j2len[j - 1] ?? 0) + 1
                    newj2len[j] = k
                    if k > bestsize { besti = i - k + 1; bestj = j - k + 1; bestsize = k }
                }
                j2len = newj2len
            }
        }
        // 前後へ延ばす（くずの無い時は何もしないが、Python と同じ手順にしておく）
        while besti > alo && bestj > blo && a[besti - 1] == b[bestj - 1] {
            besti -= 1; bestj -= 1; bestsize += 1
        }
        while besti + bestsize < ahi && bestj + bestsize < bhi && a[besti + bestsize] == b[bestj + bestsize] {
            bestsize += 1
        }
        return (besti, bestj, bestsize)
    }

    func matchingBlocks() -> [(Int, Int, Int)] {
        let la = a.count, lb = b.count
        var queue = [(0, la, 0, lb)]
        var blocks: [(Int, Int, Int)] = []
        while let (alo, ahi, blo, bhi) = queue.popLast() {
            let (i, j, k) = findLongestMatch(alo, ahi, blo, bhi)
            if k > 0 {
                blocks.append((i, j, k))
                if alo < i && blo < j { queue.append((alo, i, blo, j)) }
                if i + k < ahi && j + k < bhi { queue.append((i + k, ahi, j + k, bhi)) }
            }
        }
        blocks.sort { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }
        var i1 = 0, j1 = 0, k1 = 0
        var out: [(Int, Int, Int)] = []
        for (i2, j2, k2) in blocks {
            if i1 + k1 == i2 && j1 + k1 == j2 {
                k1 += k2
            } else {
                if k1 > 0 { out.append((i1, j1, k1)) }
                i1 = i2; j1 = j2; k1 = k2
            }
        }
        if k1 > 0 { out.append((i1, j1, k1)) }
        out.append((la, lb, 0))
        return out
    }

    func opcodes() -> [(Opcode, Int, Int, Int, Int)] {
        var i = 0, j = 0
        var out: [(Opcode, Int, Int, Int, Int)] = []
        for (ai, bj, size) in matchingBlocks() {
            var tag: Opcode?
            if i < ai && j < bj { tag = .replace } else if i < ai { tag = .delete } else if j < bj { tag = .insert }
            if let tag { out.append((tag, i, ai, j, bj)) }
            i = ai + size; j = bj + size
            if size > 0 { out.append((.equal, ai, i, bj, j)) }
        }
        return out
    }
}
