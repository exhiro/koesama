// 2.0 の試し: Gemma 4（gemma4_unified）に、Swift のエンジン（MLXVLM）で画像を読ませる
import Foundation
import MLX
import MLXLMCommon
import MLXVLM

public func visionCheck(_ dir: URL, _ image: URL, _ question: String) throws {
    let t0 = Date()
    let context = try waitFor { try await VLMModelFactory.shared.load(from: dir, using: FolderTokenizerLoader()) }
    print("読み込み \(String(format: "%.1f", Date().timeIntervalSince(t0)))秒")
    let user = UserInput(
        chat: [.user(question, images: [.url(image)])], additionalContext: ["enable_thinking": false])
    let t1 = Date()
    nonisolated(unsafe) let processor = context.processor
    nonisolated(unsafe) let request = user
    let input = try waitFor { try await processor.prepare(input: request) }
    print("入力 \(input.text.tokens.size)語（画像の準備 \(String(format: "%.1f", Date().timeIntervalSince(t1)))秒）")
    var params = GenerateParameters(maxTokens: 700, temperature: 0)
    params.prefillStepSize = 2048
    let t2 = Date()
    var count = 0
    var spaces = 0
    let result = try generate(input: input, parameters: params, context: context) { tokens in
        count = tokens.count
        // 空白が続いたら止める見張り（docs/dev/llm-glimmer-2026-12.md のレシートの失敗）
        let tail = context.tokenizer.decode(tokenIds: Array(tokens.suffix(8)))
        spaces = tail.allSatisfy { $0 == "　" || $0 == " " } && !tail.isEmpty ? spaces + 1 : 0
        return spaces > 8 ? .stop : .more
    }
    let s = Date().timeIntervalSince(t2)
    print(result.output)
    print("出力 \(count)語 \(String(format: "%.1f", s))秒（\(String(format: "%.0f", Double(count) / s))語/秒）\(spaces > 8 ? " 空白で止めた" : "")")
    print("メモリの最大 \(String(format: "%.1f", Double(GPU.peakMemory) / 1e9))GB")
}
