import Foundation

/// 読み込んである手元の LLM の名前（2.0.0b6）。チャットとエージェントの画面に小さく出す
final class LLMName: ObservableObject {
    static let shared = LLMName()
    /// エンジンの ready で届くフォルダの名前（例: gemma-4-12B-it-4bit）。外部の LLM なら名前、使わない時は空
    @Published var current = ""

    var display: String { current.isEmpty ? "" : Self.pretty(current) }

    /// フォルダの名前を読みやすく: gemma-4-12B-it-4bit → Gemma 4 12B
    static func pretty(_ raw: String) -> String {
        var parts = raw.split(separator: "-").map(String.init)
        parts.removeAll { ["it", "4bit", "8bit", "mlx", "instruct", "bf16"].contains($0.lowercased()) }
        guard let first = parts.first else { return raw }
        let head = first.prefix(1).uppercased() + first.dropFirst()
        return ([head] + parts.dropFirst().map { $0.lowercased() == $0 && $0.hasPrefix("e") && $0.count <= 3 ? $0.uppercased() : $0 }).joined(separator: " ")
    }
}
