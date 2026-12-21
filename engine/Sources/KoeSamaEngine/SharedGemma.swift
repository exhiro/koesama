// 2.0: Gemma 4 の重みを1回だけ読み、2つの実装で同じ重みを使う。
// 画像は MLXVLM の Gemma4Unified、整えとチャットは MLXLLM の Gemma4Model（Python の mlx-lm と結果を合わせてきた方）。
// 2つの実装は計算の細部が少し違い、整えの結果が43件中2件で変わった（docs/dev/llm-glimmer-2026-12.md）。重みの配列は同じものを指すので、メモリは増えない
import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXNN
import MLXVLM

enum SharedGemma {
    /// 画像の作りで読み込み済みのモデルから、同じ重みを使う文字だけの Gemma4Model を作る
    static func textModel(sharingWith vision: any LanguageModel, directory: URL) throws -> Gemma4Model {
        let data = try Data(contentsOf: directory.appendingPathComponent("config.json"))
        let config = try JSONDecoder().decode(MLXLLM.Gemma4Configuration.self, from: data)
        let model = Gemma4Model(config)
        // 画像の作りの重みのうち、文字の部分（language_model.）だけを使う
        let weights = Dictionary(uniqueKeysWithValues:
            vision.parameters().flattened().filter { $0.0.hasPrefix("language_model.") })
        // 量子化された層の形を合わせる（scales がある層だけ）
        let base = try JSONDecoder().decode(BaseConfiguration.self, from: data)
        let groupSize = base.quantization?.groupSize ?? 64, bits = base.quantization?.bits ?? 4
        quantize(model: model) { path, _ in
            weights["\(path).scales"] != nil ? (groupSize, bits, .affine) : nil
        }
        try model.update(parameters: ModuleParameters.unflattened(weights), verify: .all)
        try model.prepare()
        eval(model)
        return model
    }

    /// 画像を細かく読む処理（max_soft_tokens を 1120 に）。既定の 280 では、レシートの小さい字を読み違えた
    static func detailedProcessor(directory: URL, tokenizer: any Tokenizer) -> (any UserInputProcessor)? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("processor_config.json")),
            var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            json["processor_class"] as? String == "Gemma4UnifiedProcessor"
        else { return nil }
        json["max_soft_tokens"] = 1120
        guard let patched = try? JSONSerialization.data(withJSONObject: json),
            let config = try? JSONDecoder().decode(Gemma4UnifiedProcessorConfiguration.self, from: patched)
        else { return nil }
        return Gemma4UnifiedProcessor(config, tokenizer: tokenizer)
    }
}
