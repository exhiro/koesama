// 2.0 の試し: Gemma 4 を「文字だけ」（MLXLLM、今の整え）と「画像も」（MLXVLM）で読んだ時のメモリを比べる
import Darwin
import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXVLM

/// アクティビティモニタの「メモリ」と同じ値（phys_footprint）
func footprint() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let r = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return r == KERN_SUCCESS ? Double(info.phys_footprint) / 1e9 : 0
}

public func memoryCheck(_ dir: URL, vision: Bool, image: URL?) throws {
    func show(_ label: String) {
        print(String(format: "%@: 使用中 %.2fGB、最大 %.2fGB、プロセス %.2fGB", label,
            Double(GPU.activeMemory) / 1e9, Double(GPU.peakMemory) / 1e9, footprint()))
    }
    let context = try waitFor {
        vision
            ? try await VLMModelFactory.shared.load(from: dir, using: FolderTokenizerLoader())
            : try await LLMModelFactory.shared.load(from: dir, using: FolderTokenizerLoader())
    }
    eval(context.model.parameters())
    GPU.clearCache()
    show(vision ? "画像も・読み込み後" : "文字だけ・読み込み後")
    // 整えと同じくらいの仕事（短い文を直す）
    GPU.resetPeakMemory()
    nonisolated(unsafe) let processor = context.processor
    let text = UserInput(
        chat: [.user("次の文に句読点を付けて整えてください。明日の打ち合わせなんですけどちょっと遅れるかもしれないので先に始めといてもらえると助かります")],
        additionalContext: ["enable_thinking": false])
    nonisolated(unsafe) let r1 = text
    let input = try waitFor { try await processor.prepare(input: r1) }
    let out = try generate(input: input, parameters: GenerateParameters(maxTokens: 80, temperature: 0), context: context) { (_: [Int]) -> GenerateDisposition in .more }
    print("  整えの答え: \(out.output.replacingOccurrences(of: "\n", with: " "))")
    GPU.clearCache()
    show("  文を整えた後")
    if let image {
        GPU.resetPeakMemory()
        let user = UserInput(chat: [.user("この画像に書いてあることを短くまとめてください。", images: [.url(image)])], additionalContext: ["enable_thinking": false])
        nonisolated(unsafe) let r2 = user
        let input = try waitFor { try await processor.prepare(input: r2) }
        _ = try generate(input: input, parameters: GenerateParameters(maxTokens: 120, temperature: 0), context: context) { (_: [Int]) -> GenerateDisposition in .more }
        show("  画像を読んだ直後（最大は読んでいる間）")
        GPU.clearCache()
        show("  画像の後、片付け後")
    }
}
