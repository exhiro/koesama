// 利用者の設定ファイル（vocab.txt、commands.txt、models.txt）の読み込みと、待ち時間の見積もり。
// Python の engine.load_vocabulary、polish.load_commands、remote.load_remotes、timing.Estimator を写したもの。
import Foundation

/// 「#」より前を、前後の空白を除いて
func withoutComment(_ line: String) -> String {
    Py.strip(String(line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""))
}

func readLines(_ url: URL?) -> [String] {
    guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return Py.splitlines(text)
}

/// 語彙ファイル（1行に「表記=読み,読み」）と追加の登録を読む
public func loadVocabulary(_ url: URL?, extra: [String] = [], alpha: Double = 2.0) throws -> Vocabulary {
    var entries = readLines(url).map(withoutComment).filter { !$0.isEmpty }
    entries += extra
    return try Vocabulary.parse(entries, alpha: alpha)
}

public struct CommandSet {
    public var commands = OrderedDict<String, String>()  // 合言葉 → 指示
    public var keyword: [String] = []  // 自由な指示の合言葉
    public var routes: [String: String] = [:]  // 合言葉 → models.txt の名前
}

/// commands.txt を読む。1行に「合言葉=指示」。「自由指示=言葉,言葉」は自由な指示の合言葉。「合言葉@名前=指示」は別のLLMで実行する
public func loadCommands(_ url: URL?) -> CommandSet {
    var set = CommandSet()
    for raw in readLines(url) {
        let line = withoutComment(raw)
        let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { continue }
        let head = parts[0].split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let trigger = Py.strip(String(head[0]))
        let model = head.count > 1 ? Py.strip(String(head[1])) : ""
        let instruction = Py.strip(String(parts[1]))
        if trigger.isEmpty || instruction.isEmpty { continue }
        if trigger == "自由指示" {
            set.keyword += instruction.split(separator: ",", omittingEmptySubsequences: false).map { Py.strip(String($0)) }.filter { !$0.isEmpty }
        } else {
            set.commands[trigger] = instruction
            if !model.isEmpty { set.routes[trigger] = model }
        }
    }
    return set
}

/// models.txt を読む。1行に「名前=URL,モデル名,APIキーを入れた環境変数の名前,頼みに足す項目（JSON）」
public func loadRemotes(_ url: URL?) -> [String: Remote] {
    var remotes: [String: Remote] = [:]
    for raw in readLines(url) {
        let line = withoutComment(raw)
        let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { continue }
        let name = Py.strip(String(parts[0]))
        // 4つ目（0.8.5）は頼みに足す項目の JSON。中に「,」があるので、最初の3つの「,」でだけ分ける
        let fields = parts[1].split(separator: ",", maxSplits: 3, omittingEmptySubsequences: false).map { Py.strip(String($0)) }
        if name.isEmpty || fields.count < 2 || fields[0].isEmpty || fields[1].isEmpty { continue }
        remotes[name] = Remote(name: name, url: fields[0], model: fields[1], keyEnv: fields.count > 2 ? fields[2] : "",
                               extra: fields.count > 3 ? fields[3] : "")
    }
    return remotes
}

/// 待ち時間の見積もり: 録音の終わりの処理に何秒かかったかを貯め、次は何秒かかりそうかを出す
public final class Estimator {
    static let defaultRate: [String: Double] = ["whole": 0.013, "instruct": 0.03, "remote": 0.03]
    static let minSamples = 3
    var samples: [String: [(Int, Double)]] = [:]
    let keep: Int

    public init(sessions: URL? = nil, keep: Int = 50) {
        self.keep = keep
        guard let sessions, let text = try? String(contentsOf: sessions, encoding: .utf8) else { return }
        for line in Py.splitlines(text).suffix(400) {
            guard let timing = (try? JSON.parse(line))?["timing"], case .object(let kinds) = timing else { continue }
            for (kind, t) in kinds {
                guard case .object = t, let chars = t["chars"]?.number, chars != 0, let seconds = t["seconds"]?.number else { continue }
                add(kind, Int(chars), seconds)
            }
        }
    }

    func add(_ kind: String, _ chars: Int, _ seconds: Double) {
        guard chars > 0, seconds >= 0 else { return }
        var list = samples[kind] ?? []
        list.append((chars, seconds))
        if list.count > keep { list.removeFirst(list.count - keep) }
        samples[kind] = list
    }

    func estimate(_ kind: String, _ chars: Int) -> Double {
        let list = samples[kind] ?? []
        let rate: Double
        if list.count >= Estimator.minSamples {
            rate = list.map(\.1).reduce(0, +) / Double(list.map(\.0).reduce(0, +))
        } else {
            rate = Estimator.defaultRate[kind] ?? 0.02
        }
        return pyRound(rate * Double(max(chars, 0)), 2)
    }
}
