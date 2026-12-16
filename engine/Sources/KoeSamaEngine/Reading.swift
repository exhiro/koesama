// 認識の1回分の結果（Python の engine.Reading）
public struct Reading: Sendable {
    public let text: String  // 最終結果（ガード済み・表記置き換え済み）
    public let plain: String  // 後押しなしの認識結果そのまま
    public let boosted: String  // 後押しありの認識結果そのまま（語彙なしなら plain と同じ）
    public let seconds: Double  // 認識にかかった時間

    public init(text: String, plain: String, boosted: String, seconds: Double) {
        self.text = text
        self.plain = plain
        self.boosted = boosted
        self.seconds = seconds
    }
}
