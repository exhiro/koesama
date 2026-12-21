// 2.0 の試し: Glimmer を、今の部品（mlx-swift-lm 3.33.0 の MLXVLM。1.0 用の作り）で、文章だけで読めるか
import Foundation
import MLX
import MLXLMCommon
import MLXVLM

public func glimmerCheck(_ dir: URL, _ question: String) throws {
    let t0 = Date()
    let context = try waitFor { try await VLMModelFactory.shared.load(from: dir, using: FolderTokenizerLoader()) }
    print("読み込み \(String(format: "%.1f", Date().timeIntervalSince(t0)))秒")
    var prompt = try context.tokenizer.applyChatTemplate(
        messages: [["role": "user", "content": question]], tools: nil, additionalContext: ["reasoning_effort": "low"])
    // 考えを飛ばして、利用者への答えの欄から書かせる（docs/dev/llm-glimmer-2026-12.md）
    prompt += context.tokenizer.encode(text: " to=user<|message|>", addSpecialTokens: false)
    print("入力 \(prompt.count)語")
    let model = context.model
    let cache = try model.newCache(parameters: nil)
    let all = MLXArray(prompt.map { Int32($0) })
    _ = model(LMInput.Text(tokens: all[0 ..< prompt.count - 1][.newAxis]), cache: cache, state: nil)
    eval(cache.flatMap { $0.state })
    var input = all[(prompt.count - 1)...]
    let ends = Set(["<|eot|>", "<|eom|>", "<|start|>"].compactMap { context.tokenizer.convertTokenToId($0) })
    var out: [Int] = []
    let t1 = Date()
    while out.count < 400 {
        let logits = model(LMInput.Text(tokens: input[.newAxis]), cache: cache, state: nil).logits[0..., -1, 0...]
        let token = argMax(logits, axis: -1).item(Int.self)
        if ends.contains(token) { break }
        out.append(token)
        input = MLXArray([Int32(token)])
    }
    let s = Date().timeIntervalSince(t1)
    print(context.tokenizer.decode(tokenIds: out, skipSpecialTokens: true))
    print("出力 \(out.count)語 \(String(format: "%.1f", s))秒（\(String(format: "%.0f", Double(out.count) / s))語/秒）")
}
