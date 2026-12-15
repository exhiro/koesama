import AppKit
import ApplicationServices

/// 入力先の窓に出ている文字を、アクセシビリティで読む（画面の語。エンジンの screen.py が固有名詞を直すのに使う）。
///
/// - 読むだけ。相手のアプリの設定や状態は変えない（中身を出さないアプリは、読めないままにする）
/// - スクリーンショットは撮らない。読んだ文字はエンジンへ渡すだけで、ここでは保存もログ出力もしない
/// - 秘密の欄（パスワード）がある窓は、丸ごと読まない（ログイン画面のユーザー名なども拾わないように）。自分のアプリの窓も読まない
/// 録音と認識結果の保存（設定の「開発者向け」）。既定は保存しない。保存するときは、既定で30日たったものを消す。
enum Recordings {
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "saveRecordings") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "saveRecordings") }
    }
    /// 何日たったら消すか。0 は消さない
    static var days: Int {
        get { UserDefaults.standard.object(forKey: "recordingDays") as? Int ?? 30 }
        set { UserDefaults.standard.set(newValue, forKey: "recordingDays") }
    }
}

/// 話す言語。ふだんの言語で聞き、録音中に E を押すと、もう一方の言語に切り替わる。
enum Language: String {
    case ja, en
    var title: String { self == .ja ? "日本語" : "English" }
    var other: Language { self == .ja ? .en : .ja }

    /// ふだんの言語（既定は日本語）
    static var main: Language {
        get { Language(rawValue: UserDefaults.standard.string(forKey: "mainLanguage") ?? "") ?? .ja }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "mainLanguage") }
    }
    /// 切り替えたままにするか（既定は、切り替えた録音の1回だけ）
    static var keepSwitched: Bool {
        get { UserDefaults.standard.bool(forKey: "keepLanguage") }
        set { UserDefaults.standard.set(newValue, forKey: "keepLanguage") }
    }
}

enum ScreenText {
    static let key = "screenWords"  // 設定: 画面の言葉を手がかりにする（既定はオン）
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    private static let roles: Set<String> = ["AXStaticText", "AXTextArea", "AXTextField", "AXHeading", "AXLink"]
    private static let maxElements = 4000  // たどる部品の数の上限
    /// たどる深さの上限。Chrome はページの領域が8段目にあり、本文はさらに30段ほど下まである（12 では本文に届かなかった）
    private static let maxDepth = 48
    private static let maxCharacters = 20000  // 渡す文字数の上限
    private static let maxSeconds = 0.3  // かける時間の上限

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// 前面のアプリの、いまの窓に出ている文字。読めなければ nil。呼ぶのはメインスレッド以外から。
    static func frontWindowText() -> String? {
        guard let front = NSWorkspace.shared.frontmostApplication,
            front.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return nil }
        let application = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.15)
        guard let window = attribute(application, kAXFocusedWindowAttribute),
            CFGetTypeID(window) == AXUIElementGetTypeID()
        else { return nil }
        let deadline = Date().addingTimeInterval(maxSeconds)
        var parts: [String] = []
        var characters = 0
        var budget = maxElements
        var secret = false  // 秘密の欄が見つかった
        func walk(_ element: AXUIElement, _ depth: Int) {
            guard !secret, depth <= maxDepth, budget > 0, characters < maxCharacters, Date() < deadline else { return }
            budget -= 1
            if attribute(element, kAXSubroleAttribute) as? String == "AXSecureTextField" {
                secret = true
                return
            }
            if let role = attribute(element, kAXRoleAttribute) as? String, roles.contains(role) {
                let text = (attribute(element, kAXValueAttribute) as? String) ?? (attribute(element, kAXTitleAttribute) as? String) ?? ""
                if !text.isEmpty {
                    parts.append(String(text.suffix(maxCharacters - characters)))  // 長い欄（ターミナル）は終わりの側を取る
                    characters += parts.last!.count
                }
            }
            for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
        }
        walk(window as! AXUIElement, 0)
        return secret || parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}
