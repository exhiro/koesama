// 2.0 の試し: 同じ Gemma 4 を文字だけ（MLXLLM）と画像も（MLXVLM）で読み、同じ入力での点（logits）を比べる
import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXVLM

public func logitsCompare(_ dir: URL, _ text: String) throws {
    let a = try waitFor { try await LLMModelFactory.shared.load(from: dir, using: FolderTokenizerLoader()) }
    let b = try waitFor { try await VLMModelFactory.shared.load(from: dir, using: FolderTokenizerLoader()) }
    let shared = try SharedGemma.textModel(sharingWith: b.model, directory: dir)
    print(String(format: "共有の後: 使用中 %.2fGB（2つ読み込んだので、ここは2倍が正しい）", Double(GPU.activeMemory) / 1e9))
    let prompt = try a.tokenizer.applyChatTemplate(
        messages: [["role": "user", "content": text]], tools: nil, additionalContext: ["enable_thinking": false])
    print("入力 \(prompt.count)語、型: \(type(of: a.model)) / \(type(of: b.model))")
    let tokens = MLXArray(prompt.map { Int32($0) })[.newAxis]
    let la = a.model(LMInput.Text(tokens: tokens), cache: try a.model.newCache(parameters: nil), state: nil).logits.asType(.float32)
    let lb = b.model(LMInput.Text(tokens: tokens), cache: try b.model.newCache(parameters: nil), state: nil).logits.asType(.float32)
    print("dtype: \(la.dtype) 形: \(la.shape) / \(lb.shape)")
    let d = abs(la - lb)
    print(String(format: "最大の差 %.4f、平均の差 %.5f、値の幅 %.1f", d.max().item(Float.self), d.mean().item(Float.self), abs(la).max().item(Float.self)))
    let lc = shared(LMInput.Text(tokens: tokens), cache: try shared.newCache(parameters: nil), state: nil).logits.asType(.float32)
    print(String(format: "共有した文字だけ vs 文字だけ: 最大の差 %.6f", abs(la - lc).max().item(Float.self)))
    let same = (argMax(la, axis: -1) .== argMax(lb, axis: -1)).asType(.float32).mean().item(Float.self)
    print(String(format: "各位置の1位が同じ割合 %.3f", same))
}
