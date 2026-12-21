// エージェント（2.0）の1つ目: フォルダの整理の計画を作る。
// 計画を作るだけで、ファイルには触らない（移すのはアプリ。利用者が確かめてから。消さない。元に戻せる）
import Foundation

enum AgentFiles {
    /// files: [["name": 名前, "kind": 種類, "size": 大きさ, "modified": 更新日]]
    static func planRequest(instruction: String, files: [[String: String]], existing: [String]) -> [[String: String]] {
        // 名前を書き写させると、表記を変えることがあった（「ウェブ」→「Web」）。番号で指させる
        let list = files.enumerated().map { i, f in
            "\(i + 1). \(f["name"] ?? "")（\(f["kind"] ?? "")、\(f["size"] ?? "")、\(f["modified"] ?? "")）"
        }.joined(separator: "\n")
        let folders = existing.isEmpty ? "（なし）" : existing.map { "- \($0)/" }.joined(separator: "\n")
        return [
            ["role": "system", "content": """
                あなたは Mac のフォルダ整理を手伝うエージェントです。ファイルの移し先の計画を作ります。
                - 計画は JSON だけで答える。説明の文や ``` は書かない
                - 形: {"summary": "利用者への短い説明", "moves": [{"n": 番号, "to": "移し先のフォルダ"}]}
                - n は一覧の番号。to はフォルダの名前（2段まで。例: "請求書" や "写真/2026"）。ファイル名は入れない
                - 今あるフォルダに合うなら、そこを使う。新しいフォルダの名前は短い日本語
                - どこにも合わないファイルは moves に入れない（そのまま残る）
                - ファイルを消す計画は作らない
                """],
            ["role": "user", "content": """
                頼み: \(instruction)

                今あるフォルダ:
                \(folders)

                整理するファイル（\(files.count)件）:
                \(list)
                """],
        ]
    }

    /// 1件ずつ中身を読む仕事（2.0）: 名前の付け直し・書類から表・まとめ。アプリがファイルを1件ずつ送り、答えを集めて計画にする。
    /// text: アプリが取り出した文（PDF・文書）。画像のファイルは ChatJob に画像として渡す（ここでは「画像を付けた」と書くだけ）
    static func askRequest(task: String, name: String, instruction: String, text: String, hasImage: Bool) -> (messages: [[String: String]], maxTokens: Int)? {
        let system: String
        let maxTokens: Int
        switch task {
        case "rename":
            system = """
                あなたはファイルの中身を見て、内容がわかる短いファイル名を付けます。
                - 名前だけを1行で答える。説明・引用符・拡張子は書かない
                - 日本語で30文字以内。何の書類・画像か、相手や題名がわかるように
                - 中身に日付がはっきり書いてある時だけ、先頭に YYYY-MM-DD と空白を付ける
                - / や : は使わない
                - 利用者の「頼み」（言葉・長さ・日付の付け方など）があれば、上の決まりより頼みを守る
                """
            maxTokens = 60
        case "extract":
            system = """
                あなたは書類（レシート・請求書・領収書など）から、表に入れる項目を読み取ります。
                - JSON だけで答える。説明の文や ``` は書かない
                - 形: {"kind": "レシート|請求書|領収書|見積書|その他", "date": "YYYY-MM-DD", "party": "店や相手の名前", "total": "合計金額の数字だけ", "currency": "JPY など", "note": "品目などを短く"}
                - 書いていない項目は空の文字 ""。読めない文字や数字を作らない
                - 書類でなければ kind を "その他" にして、ほかは空
                """
            maxTokens = 300
        case "summary":
            system = """
                あなたはファイルの中身を日本語で短くまとめます。
                - 「- 」で始まる3〜5行の箇条書きだけを答える
                - 書かれていないことは足さない。数字・日付・名前はそのまま
                - 利用者の「頼み」があれば、それに合うことだけを書く。当てはまることが無ければ「- 該当なし」の1行だけ
                """
            maxTokens = 400
        case "redact":
            system = """
                あなたは、人に渡す前の書類から、隠すべき個人情報を探します。中身は書類から読み取った文字の行で、先頭に行の番号があります。
                - JSON だけで答える。説明の文や ``` は書かない
                - 形: {"items": [{"line": 行の番号, "text": "その行の中の、隠す部分をそのまま", "kind": "氏名|住所|電話|メール|生年月日|口座|番号"}]}
                - 隠すもの: 個人の氏名、住所（番地・建物名・部屋番号を含む部分）、電話番号、メールアドレス、生年月日、口座番号・カード番号、マイナンバー・保険証・免許証・会員番号などの個人の番号
                - 隠さないもの: 会社名・店名・役所の名前、商品名、金額、日付（生年月日以外）、見出し（「氏名」「住所」などの項目名そのもの）
                - text は行の文字をそのまま写す（言い換えない、項目名は含めない）。無ければ {"items": []}
                - 利用者の「頼み」があれば、上の決まりより頼みを守る（例:「会社名も隠して」なら会社名・店名も kind "会社" で入れる。「電話は残して」なら電話は入れない）
                """
            maxTokens = 800
        case "records":
            system = """
                あなたは、健康診断・検査の結果や、カードの明細・給与明細・公共料金などの書類から、数字の記録を表の行にします。
                - JSON だけで答える。説明の文や ``` は書かない
                - 形: {"rows": [{"date": "YYYY-MM-DD か YYYY-MM", "item": "項目の名前", "value": "数字だけ", "unit": "単位", "note": "短いメモ"}]}
                - 健康の書類: 身長・体重・血圧・血液検査などの項目ごとに1行。value は測った値、note に基準外の印（H・L など）があれば書く
                - お金の書類: 明細の1件ごとに1行（item は店や内容、value は金額）。給与明細は支給・控除の項目ごとと、総支給額・控除合計・差引支給額（書いてある名前のまま）。明細の合計の行も item を「合計」で1行
                - date は書類に書かれた検査日・利用日・支給日。書いていなければ ""
                - 読めない数字を作らない。記録が無い書類なら {"rows": []}
                - 利用者の「頼み」（項目をしぼるなど）があれば、それに合う行だけ
                """
            maxTokens = 2000
        default:
            return nil
        }
        var user = "ファイル名: \(name)"
        let wish = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if !wish.isEmpty { user += "\n頼み: \(wish)" }
        if hasImage { user += "\n（中身は付けた画像）" }
        if !text.isEmpty { user += "\n\n中身:\n\(text.prefix(task == "redact" ? 8000 : 6000))" }
        return ([["role": "system", "content": system], ["role": "user", "content": user]], maxTokens)
    }
}
