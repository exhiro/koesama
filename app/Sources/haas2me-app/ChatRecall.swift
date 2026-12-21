import Foundation

/// 過去の会話を参照する（2.0.0b6）。
/// 会話ごとのチェック（`ChatConversation.recall`）がオンの時だけ、送るたびに、ほかの会話から関係のありそうな所を探して、
/// 「利用者が参照を許した過去の会話」としてモデルに渡す。どの会話を使ったかは返事の下に出す（開ける）。
/// 探し方は文字の2字組（日本語は語の切れ目が無いので）の重なり。珍しい2字組ほど重くする。モデルに選ばせる形（道具の呼び出し）は次の段
enum ChatRecall {
    struct Hit {
        var conversation: ChatConversation
        var score: Double
        var excerpt: String
    }

    /// 1回に渡す会話の数と、1つの会話から渡す字数
    static let maxHits = 3
    static let excerptChars = 1500

    static func grams(_ text: String) -> Set<String> {
        let chars = Array(text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation && !$0.isSymbol })
        guard chars.count >= 2 else { return chars.isEmpty ? [] : [String(chars)] }
        var out = Set<String>()
        for i in 0 ..< chars.count - 1 { out.insert(String(chars[i ... i + 1])) }
        return out
    }

    static func text(of conversation: ChatConversation) -> String {
        ([conversation.summary ?? ""] + conversation.messages.map(\.text)).joined(separator: "\n")
    }

    /// 前の会話をそのまま指す言い方（「前回」「この前話した」など）なら、関係の重なりが少なくても新しい会話から渡す
    static func pointsBack(_ question: String) -> Bool {
        ["前回", "前の会話", "この前", "以前話", "前に話", "前に聞", "さっきの会話", "過去の会話", "前のチャット"].contains { question.contains($0) }
    }

    static func find(question: String, in conversations: [ChatConversation], excluding current: UUID) -> [Hit] {
        let others = conversations.filter { $0.id != current && !$0.messages.isEmpty }
        guard !others.isEmpty else { return [] }
        let asked = grams(question)
        let docs = others.map { grams(text(of: $0)) }
        // 珍しい2字組ほど重く（どの会話にもある「です」などは軽い）
        var df: [String: Int] = [:]
        for doc in docs { for g in asked where doc.contains(g) { df[g, default: 0] += 1 } }
        let n = Double(others.count)
        var hits: [Hit] = []
        for (index, conversation) in others.enumerated() {
            let matched = asked.filter { docs[index].contains($0) }
            let score = matched.reduce(0.0) { $0 + log(1 + n / Double(df[$1] ?? 1)) }
            if matched.count >= 2, score >= 2.5 {
                hits.append(Hit(conversation: conversation, score: score, excerpt: excerpt(conversation, asked)))
            }
        }
        hits.sort { $0.score > $1.score }
        if hits.isEmpty, pointsBack(question) {
            hits = others.sorted { $0.updated > $1.updated }.prefix(2).map { Hit(conversation: $0, score: 0, excerpt: excerpt($0, asked)) }
        }
        return Array(hits.prefix(maxHits))
    }

    /// 会話から、問いに近いやりとりを抜く（要約があれば先に。近いメッセージとその返事を、元の順で）
    static func excerpt(_ conversation: ChatConversation, _ asked: Set<String>) -> String {
        let messages = conversation.messages.filter { !$0.text.isEmpty }
        var budget = excerptChars
        var parts: [String] = []
        if let summary = conversation.summary, !summary.isEmpty {
            let s = String(summary.prefix(budget / 3))
            parts.append("（要約）" + s)
            budget -= s.count
        }
        let ranked = messages.indices.sorted { a, b in
            grams(messages[a].text).intersection(asked).count > grams(messages[b].text).intersection(asked).count
        }
        var chosen = Set<Int>()
        for i in ranked {
            for j in [i, i + 1] where j < messages.count && !chosen.contains(j) {
                let cost = min(messages[j].text.count, 500)
                if cost > budget { continue }
                chosen.insert(j)
                budget -= cost
            }
            if budget < 80 { break }
        }
        for i in chosen.sorted() {
            let who = messages[i].role == "user" ? "利用者" : "AI"
            parts.append("\(who): \(messages[i].text.prefix(500))")
        }
        return parts.joined(separator: "\n")
    }

    /// モデルに渡す文
    static func systemNote(_ hits: [Hit]) -> String {
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        let body = hits.map { "### 「\($0.conversation.title)」（\(day.string(from: $0.conversation.updated))）\n\($0.excerpt)" }.joined(separator: "\n\n")
        return """
            利用者は、過去の会話を参照することを許可しています。次は、今の質問に関係がありそうな過去の会話の抜粋です。
            役に立つ時だけ使い、使った時は「前の会話（題名）では〜」のように触れてください。関係が無ければ無視してください。

            \(body)
            """
    }
}
