// 語彙の後押しの仕上げ（Python の boost.has_speech と boost.guarded。もとは Haas-ASR の boosting.py、Apache-2.0）
import Foundation

let speechRMS: Float = 0.012
let speechFrame = Int(0.03 * Double(sampleRate))

/// 30ms のフレームのどれかが rms 以上の大きさか
func hasSpeech(_ audio: [Float], rms: Float = speechRMS) -> Bool {
    if audio.isEmpty { return false }
    var i = 0
    while i < audio.count {
        // 最後の半端なフレームは 0 で埋めて 30ms として平均する（np.pad と同じ）。比べるのは float32 どうし（numpy の規則）
        var frame = Array(audio[i..<min(i + speechFrame, audio.count)])
        if frame.count < speechFrame { frame += [Float](repeating: 0, count: speechFrame - frame.count) }
        if npRMS(frame[...]) >= rms { return true }
        i += speechFrame
    }
    return false
}

/// boosted のうち、plain と同じ所と、登録語を丸ごと含む変更だけを取り入れ、他は plain に戻す
func guarded(_ plain: String, _ boosted: String, _ vocabulary: Vocabulary) -> String {
    let found = vocabulary.find(boosted).map { ($0.0, $0.1) }
    let a = plain.scalars, b = boosted.scalars
    var out = Scalars()
    for (tag, i1, i2, j1, j2) in SequenceMatcher(a, b).opcodes() {
        if tag == .equal || ((tag == .replace || tag == .insert) && found.contains { $0.0 < j2 && $0.1 > j1 }) {
            out += b[j1..<j2]
        } else if tag == .delete && i2 - i1 <= 1 && found.contains(where: { $0.0 == j1 || $0.1 == j1 }) {
            continue
        } else {
            out += a[i1..<i2]
        }
    }
    return String(out)
}

/// numpy の float32 の合計（pairwise_sum。8つずつ足し、128 を超えると半分に分ける）と同じ順で足す
func npSum32(_ a: ArraySlice<Float>) -> Float {
    let n = a.count
    let s = a.startIndex
    if n < 8 {
        var res: Float = 0
        for i in 0..<n { res += a[s + i] }
        return res
    }
    if n <= 128 {
        var r = (0..<8).map { a[s + $0] }
        var i = 8
        while i < n - (n % 8) {
            for j in 0..<8 { r[j] += a[s + i + j] }
            i += 8
        }
        var res = ((r[0] + r[1]) + (r[2] + r[3])) + ((r[4] + r[5]) + (r[6] + r[7]))
        while i < n { res += a[s + i]; i += 1 }
        return res
    }
    var n2 = n / 2
    n2 -= n2 % 8
    return npSum32(a[s..<(s + n2)]) + npSum32(a[(s + n2)...])
}

/// float(np.sqrt(np.mean(np.square(frame))))（float32 で計算する）
func npRMS(_ frame: ArraySlice<Float>) -> Float {
    if frame.isEmpty { return .nan }
    let squares = frame.map { $0 * $0 }
    return (npSum32(squares[...]) / Float(frame.count)).squareRoot()
}

/// numpy の float64 の合計（pairwise_sum）と同じ順で足す
func npSum64(_ a: ArraySlice<Double>) -> Double {
    let n = a.count
    let s = a.startIndex
    if n < 8 {
        var res = 0.0
        for i in 0..<n { res += a[s + i] }
        return res
    }
    if n <= 128 {
        var r = (0..<8).map { a[s + $0] }
        var i = 8
        while i < n - (n % 8) {
            for j in 0..<8 { r[j] += a[s + i + j] }
            i += 8
        }
        var res = ((r[0] + r[1]) + (r[2] + r[3])) + ((r[4] + r[5]) + (r[6] + r[7]))
        while i < n { res += a[s + i]; i += 1 }
        return res
    }
    var n2 = n / 2
    n2 -= n2 % 8
    return npSum64(a[s..<(s + n2)]) + npSum64(a[(s + n2)...])
}

/// 話していないのに入った短い結果か（0.12.8）。結果が短く（記号を除いて5文字以下）、録音のどこにも、部屋の雑音よりはっきり大きい音が無い時。
/// 利用者の報告「何も喋ってないのに、うん。とか人の名前とかが入る」。保存した録音 1,299件で決めた:
/// - 30ms ごとの音の大きさ（RMS）で、部屋の雑音（下から20%）の2.5倍、かつ 0.02 以上のフレームが3つ（90ms）未満なら「声なし」
/// - 誤って入った「うん。」・人の名前・「ふむ。」15件のうち14件が「声なし」。音の大きさだけで決めると、小声の長い文（1,210件中22件）も落ちるので、短い結果に限る
/// - 記号だけの結果（「[]」など）も捨てる
func quietShort(_ raw: String, _ audio: [Float]) -> Bool {
    let core = raw.unicodeScalars.filter { !punctuation.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0) && !"[]［］()（）「」『』".unicodeScalars.contains($0) }
    if raw.isEmpty { return false }
    if core.isEmpty { return true }
    guard core.count <= 5 else { return false }
    let frame = speechFrame
    guard audio.count >= frame else { return true }
    var levels: [Float] = []
    levels.reserveCapacity(audio.count / frame)
    var i = 0
    while i + frame <= audio.count {
        levels.append(npRMS(audio[i ..< i + frame]))
        i += frame
    }
    let floor = levels.sorted()[levels.count / 5]
    let line = max(Float(0.02), floor * 2.5)
    return levels.filter { $0 >= line }.count < 3
}
