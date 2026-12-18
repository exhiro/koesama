import AppKit
import ApplicationServices
import Carbon

/// カーソル位置への文字入力と、入力欄の文章の読み取り。キー入力の合成とアクセシビリティで行う。
enum Inserter {
    enum Failure: Error {
        case notTrusted  // アクセシビリティの許可がない
        case secureInput  // パスワード欄など、保護された入力中
    }

    /// 自分が合成したキー入力に付ける印。見張り側で「人が押したキー」と区別する。
    static let marker: Int64 = 0x4861_6173  // "Haas"

    static func isOwn(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == marker
    }

    static func isTrusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    private static func check() throws {
        guard isTrusted(prompt: false) else { throw Failure.notTrusted }
        guard !IsSecureEventInputEnabled() else { throw Failure.secureInput }
    }

    private static func post(virtualKey: CGKeyCode, unicode: [UniChar]? = nil, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: keyDown) else { continue }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: marker)
            if let unicode { event.keyboardSetUnicodeString(stringLength: unicode.count, unicodeString: unicode) }
            event.post(tap: .cgSessionEventTap)
        }
    }

    /// 端末のアプリ。ここでは改行が Enter になり、打った行がそのまま実行されてしまう。
    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.mitchellh.ghostty", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty", "com.github.wez.wezterm",
    ]

    /// 送る前に、制御文字を取り除く。LLM の出力（指示の結果や、画面の文字を読んだ結果）に、
    /// Esc や改行が混ざっても、入力先で操作として効かないようにする。端末では改行も空白に替える。
    static func sanitize(_ text: String, bundleID: String?) -> String {
        let terminal = bundleID.map(terminals.contains) ?? false
        var out = String.UnicodeScalarView()
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            if scalar == "\n" || scalar == "\r" {
                out.append(terminal ? " " : "\n")
            } else if scalar == "\t" {
                out.append(" ")  // Tab は入力欄の移動や、端末の補完になる
            } else if scalar.properties.generalCategory == .control {
                continue  // C0/C1 の制御文字（Esc など）は送らない
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// 画面共有・リモートデスクトップのアプリ（0.20.2。利用者:「画面共有で接続したリモートの Mac に文字が送れない。これはまずい」）。
    /// これらは手元のキーを「キーの番号」で向こうへ送る。こちらは番号 0 に文字を載せて打っているので、向こうには届かない
    /// （届いても「a」になる）。→ クリップボードに置いて ⌘V を送る。向こうのクリップボードへは、アプリの「共有クリップボード」で渡る
    static let remoteDesktops: Set<String> = [
        "com.apple.ScreenSharing",  // macOS の「画面共有」
        "com.microsoft.rdc.macos",  // Windows App（旧 Microsoft Remote Desktop）
        "com.edovia.screens.mac", "com.edovia.screens5.mac",  // Screens
        "com.p5sys.jump.mac.viewer",  // Jump Desktop
        "com.realvnc.vncviewer",  // RealVNC Viewer
        "com.teamviewer.TeamViewer",
        "com.philandro.anydesk",
    ]

    static func isRemoteDesktop(_ bundleID: String?) -> Bool { bundleID.map(remoteDesktops.contains) ?? false }

    /// リモートの画面へ: クリップボードに置き、向こうへ渡るのを少し待って ⌘V。少し後に、前のクリップボードの中身へ戻す。
    /// 「一時的・秘密」の印は付けない（付けると、共有クリップボードで向こうへ渡らないことがある）
    private static func paste(_ text: String) {
        let board = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (board.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        board.clearContents()
        board.setString(text, forType: .string)
        let mine = board.changeCount
        usleep(450_000)  // 画面共有が、手元のクリップボードの変化を向こうへ送るのを待つ
        pressCommandV()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            // 間にほかで書き換えられていたら、戻さない
            guard board.changeCount == mine, !saved.isEmpty else { return }
            board.clearContents()
            board.writeObjects(saved.map { pairs in
                let item = NSPasteboardItem()
                for (type, data) in pairs { item.setData(data, forType: type) }
                return item
            })
        }
    }

    /// ⌘V を、⌘ キーそのものの押し下げ・離しも含めて送る（0.20.3）。
    /// 0.20.2 は V のキーに「⌘ 付き」の印だけ付けていたが、画面共有は ⌘ キーが押された知らせ（flagsChanged）を見て
    /// 向こうへ ⌘ を送るので、向こうには ⌘ なしの「v」が入った（利用者の画面の録画で確認）
    private static func pressCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        func send(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: marker)
            event.post(tap: .cgSessionEventTap)
            usleep(25_000)  // 画面共有が1つずつ拾えるよう、少し間を空ける
        }
        send(55, down: true, flags: .maskCommand)  // 左 ⌘ を押す
        send(9, down: true, flags: .maskCommand)  // V
        send(9, down: false, flags: .maskCommand)
        send(55, down: false, flags: [])  // ⌘ を離す
    }

    /// 文字をそのまま送る（キーコードではなく文字を載せるので、日本語入力がオンでも変換は挟まらない）。
    /// 画面共有などのリモートの画面へは、クリップボードと ⌘V で送る（0.20.2）。
    /// 制御文字を取り除いた、実際に送った文章を返す。
    @discardableResult
    static func type(_ raw: String) throws -> String {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let text = sanitize(raw, bundleID: front)
        guard !text.isEmpty else { return text }
        try check()
        if isRemoteDesktop(front) {
            paste(text)
            return text
        }
        let units = Array(text.utf16)
        var index = 0
        while index < units.count {
            var end = min(index + 16, units.count)
            // サロゲートペアの途中で切らない
            if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
            post(virtualKey: 0, unicode: Array(units[index..<end]))
            index = end
            usleep(2000)
        }
        return text
    }

    /// Backspace を count 回送る（自分が直前に入れた文章を消すときだけ使う）。
    static func backspace(_ count: Int) throws {
        guard count > 0 else { return }
        try check()
        for _ in 0..<count {
            post(virtualKey: 51)
            usleep(1500)
        }
        usleep(30_000)
    }

    /// いま文字を入れる先があるか。
    enum Target {
        case text(String)  // 文字の入る欄にカーソルがある
        case none(String)  // 入力先が無い（デスクトップ、ファイルの一覧、ボタンなど）。入れると文章がどこかへ消える
        case unknown(String)  // 分からない（アクセシビリティで教えてくれないアプリ）。これまで通り入力する

        var note: String {
            switch self {
            case .text(let why): return "あり（\(why)）"
            case .none(let why): return "なし（\(why)）"
            case .unknown(let why): return "不明（\(why)）"
            }
        }
    }

    /// 文字が入らないと言い切れる部品（ここにカーソルがあっても、打った文字は入らない）
    private static let nonTextRoles: Set<String> = [
        "AXList", "AXOutline", "AXTable", "AXRow", "AXCell", "AXColumn", "AXBrowser", "AXGrid", "AXImage",
        "AXMenuBar", "AXMenuBarItem", "AXMenu", "AXMenuItem", "AXToolbar", "AXTabGroup", "AXRadioButton", "AXCheckBox",
        "AXSlider", "AXPopUpButton", "AXMenuButton", "AXLink", "AXStaticText", "AXDisclosureTriangle", "AXDockItem",
        "AXLayoutArea", "AXLayoutItem", "AXSplitter", "AXProgressIndicator", "AXColorWell",
    ]
    // AXButton は入れない: 自前で描いた入力欄を「ボタン」と名乗るアプリがある（それを弾くと、入るはずの文章が止まってしまった）

    /// 「なし」と見分けたのに、利用者が札の「入力」を押して入れたアプリ。次からは止めずに入力する。
    private static let typeAnywayKey = "typeAnywayApps"
    /// 設定の「録音中の小窓」に出す一覧（bundle id）
    static var typeAnywayApps: [String] { UserDefaults.standard.stringArray(forKey: typeAnywayKey) ?? [] }

    static func forgetTypeAnyway(_ id: String) {
        UserDefaults.standard.set(typeAnywayApps.filter { $0 != id }, forKey: typeAnywayKey)
    }

    static func rememberTypeAnyway() {
        guard case .none = target(), let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            id != "com.apple.finder", id != Bundle.main.bundleIdentifier
        else { return }
        var apps = UserDefaults.standard.stringArray(forKey: typeAnywayKey) ?? []
        if !apps.contains(id) {
            apps.append(id)
            UserDefaults.standard.set(apps, forKey: typeAnywayKey)
        }
    }

    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    /// 入力先を見分ける。迷うときは unknown（入力する側）に倒す: 入るはずの文章を止めるほうが困るため。
    static func target() -> Target {
        guard let front = NSWorkspace.shared.frontmostApplication else { return .unknown("前面のアプリなし") }
        let name = front.localizedName ?? "?"
        func copy(_ element: AXUIElement, _ attribute: String) -> (AXError, CFTypeRef?) {
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
            return (error, value)
        }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        let application = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.15)
        var (error, focused) = copy(system, kAXFocusedUIElementAttribute)
        if error != .success || focused == nil { (error, focused) = copy(application, kAXFocusedUIElementAttribute) }
        guard error == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            // 部品が取れない: ウィンドウが1つも無いと分かるときだけ「なし」
            let (windowError, window) = copy(application, kAXFocusedWindowAttribute)
            if error == .noValue, windowError == .noValue || (windowError == .success && window == nil) {
                return .none("\(name): ウィンドウなし")
            }
            return .unknown("\(name): 部品が取れない \(error.rawValue)")
        }
        // 画面共有などは、向こうの入力欄を教えてくれない。入力先ありとして送る（0.20.2）
        if isRemoteDesktop(front.bundleIdentifier) { return .text("\(name): リモートの画面") }
        let element = focused as! AXUIElement
        let role = copy(element, kAXRoleAttribute).1 as? String ?? "?"
        if textRoles.contains(role) { return .text("\(name): \(role)") }
        if copy(element, kAXSelectedTextRangeAttribute).0 == .success { return .text("\(name): \(role) 選択範囲あり") }
        // KoeSama 自身（0.9.0 からメインの窓が前面に来る）: 文字の欄は上で見分けられるので、それ以外は入力先なし。
        // 「不明」にすると、窓に打ち込んで文章が消え、札も出なかった（0.11.1）
        if front.processIdentifier == ProcessInfo.processInfo.processIdentifier { return .none("\(name): \(role)") }
        if let id = front.bundleIdentifier, (UserDefaults.standard.stringArray(forKey: typeAnywayKey) ?? []).contains(id) {
            return .unknown("\(name): \(role)、前に「入力」で入れたアプリ")
        }
        if nonTextRoles.contains(role) { return .none("\(name): \(role)") }
        // Finder は、文字の欄（名前の変更、検索）以外に入力先が無い
        if front.bundleIdentifier == "com.apple.finder" { return .none("\(name): \(role)") }
        return .unknown("\(name): \(role)")
    }

    /// 文字カーソルの直前の utf16Count 文字（UTF-16 の数）。教えてくれないアプリでは nil。
    /// 直前に入れた文章を置き換える前に、カーソルが動いていないかを確かめる（0.10.0）
    static func textBeforeCaret(utf16Count: Int) -> String? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
            let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return nil }
        let element = focused as! AXUIElement
        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
            let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID()
        else { return nil }
        var selection = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &selection), selection.length == 0 else { return nil }
        let start = selection.location - utf16Count
        guard start >= 0 else { return "" }  // カーソルの前に、それだけの文字が無い
        var range = CFRange(location: start, length: utf16Count)
        if let value = AXValueCreate(.cfRange, &range) {
            var result: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, value, &result) == .success,
                let text = result as? String
            {
                return text
            }
        }
        // 範囲で答えないアプリ: 欄の全文から切り出す
        var whole: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &whole) == .success,
            let text = whole as? String
        else { return nil }
        let units = Array(text.utf16)
        guard selection.location <= units.count else { return nil }
        return String(utf16CodeUnits: Array(units[start..<selection.location]), count: utf16Count)
    }

    /// 入力中の欄で選択されている文章。選択がない、または教えてくれないアプリでは nil。
    static func selectedText() -> String? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
            let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return nil }
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &value)
                == .success, let text = value as? String, !text.isEmpty
        else { return nil }
        return text
    }
}
