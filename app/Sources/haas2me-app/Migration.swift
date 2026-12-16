import AppKit

/// Kotodama から KoeSama への改名（0.16.0）の引き継ぎ。
/// 識別子（com.exhiro.kotodama → com.exhiro.koesama）とデータの置き場（Application Support/Kotodama → KoeSama）が変わったので、
/// 配る形の初めての起動で、前のアプリの設定・データ・API キーをこちらへ移す。
/// - 移すもの: データのフォルダ（単語帳、指示、履歴、取得したモデル、ログ）、設定（UserDefaults）、API キー（キーチェーン）
/// - 移さないもの: Mac の許可（マイク・アクセシビリティ）。識別子ごとに Mac が覚えるので、取り直しになる。
///   そのため、案内（初めての案内）を「許可」の段から出し直す
/// - ログイン時の自動起動: 前のアプリの登録は前のアプリのもの。こちらは「決めた」の印を写さず、既定どおり登録する
/// 前のアプリが動いていると、録音と入力が二重になる。起動のたびに、前のアプリが動いていれば終わらせる
enum Migration {
    static let legacyID = "com.exhiro.kotodama"
    static let doneKey = "migratedFromKotodama"
    /// 前のアプリから移した時に立てる。前のアプリの片づけの案内を1回だけ出す
    static let noticeKey = "kotodamaCleanupNotice"

    /// 配る形の KoeSama のときだけ（開発の形 haas2me-app と、前のアプリ自身では何もしない）
    static var applies: Bool {
        guard Bundle.main.bundlePath.hasSuffix(".app"), let id = Bundle.main.bundleIdentifier else { return false }
        return id != "haas2me-app" && id != legacyID
    }

    /// 起動の最初（ログを開く前）に呼ぶ
    static func run() {
        guard applies else { return }
        stopLegacyApp()
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        defer { defaults.set(true, forKey: doneKey) }
        var moved: [String] = []

        // 1. データのフォルダ: こちらがまだ無い時だけ、名前を変えて移す（中身は同じ Mac の中で動かすだけ）
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let old = base.appendingPathComponent("Kotodama", isDirectory: true)
        let new = Places.support
        // こちらのフォルダが、中身の無いまま先にできていることがある（確かめ用の --rootcheck などが作る）。
        // ログのほかに何も無ければ、無いものとして扱い、前のフォルダと入れ替える
        if fm.fileExists(atPath: old.path), fm.fileExists(atPath: new.path), isEmptyish(new) {
            try? fm.removeItem(at: new)
        }
        if fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) {
            do {
                try fm.moveItem(at: old, to: new)
                let oldLog = new.appendingPathComponent("Logs/kotodama.log")
                if fm.fileExists(atPath: oldLog.path) { try? fm.moveItem(at: oldLog, to: Places.logFile) }
                moved.append("データ")
            } catch {
                FileHandle.standardError.write(Data("前のデータのフォルダを移せません: \(error.localizedDescription)\n".utf8))
            }
        }

        // 2. 設定: こちらに無い値だけ写す
        if let legacy = defaults.persistentDomain(forName: legacyID), !legacy.isEmpty {
            // 写さないもの: 自動起動を「決めた」の印（こちらは既定どおり登録する）、案内の進み具合（許可の段から出し直す）、
            // Mac が書く窓の位置など（NS で始まるもの）
            let skip: Set<String> = ["launchAtLoginDecided", OnboardingModel.doneKey, OnboardingModel.stepKey, OnboardingModel.oldStepKey]
            for (key, value) in legacy where !skip.contains(key) && !key.hasPrefix("NS") && defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
            // 許可は取り直しになるので、案内を「許可」の段から出す（許可もモデルもそろえば、そのまま終わる）
            defaults.set(OnboardingModel.Step.permissions.rawValue, forKey: OnboardingModel.stepKey)
            moved.append("設定")
        }

        // 3. 外部の LLM の API キー
        if Keychain.importLegacy(service: "\(legacyID).llm-key") > 0 { moved.append("API キー") }

        if !moved.isEmpty {
            defaults.set(true, forKey: noticeKey)
            FileHandle.standardError.write(Data("Kotodama から引き継ぎ: \(moved.joined(separator: "・"))\n".utf8))
        }
    }

    /// 中身が無いか、ログのフォルダと .DS_Store だけ
    private static func isEmptyish(_ folder: URL) -> Bool {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: folder.path) else { return false }
        for item in items where item != ".DS_Store" {
            guard item == "Logs" else { return false }
        }
        return true
    }

    /// 前のアプリ（Kotodama）が動いていれば終わらせる。ログイン項目に残っていると、ログインのたびに起動するため、毎回見る
    static func stopLegacyApp() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: legacyID)
        guard !running.isEmpty else { return }
        for app in running { app.terminate() }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, running.contains(where: { !$0.isTerminated }) { usleep(100_000) }
        for app in running where !app.isTerminated { app.forceTerminate() }
        FileHandle.standardError.write(Data("前のアプリ（Kotodama）を終了しました\n".utf8))
    }

    /// 前のアプリの本体の場所（ゴミ箱へ入れる案内に使う）
    static var legacyAppURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: legacyID) }

    /// 引き継いだ後の1回だけ: 前のアプリをゴミ箱へ入れるかを聞く（ログイン項目に残った前のアプリが起動しないように）
    static func offerCleanup() {
        guard applies, UserDefaults.standard.bool(forKey: noticeKey) else { return }
        UserDefaults.standard.set(false, forKey: noticeKey)
        guard let url = legacyAppURL, url.path != Bundle.main.bundleURL.path else { return }
        let alert = NSAlert()
        alert.messageText = "Kotodama は KoeSama に名前が変わりました"
        alert.informativeText = """
            設定・単語帳・履歴・モデルは KoeSama に引き継ぎました。
            前のアプリ（\(url.path)）が残っていると、ログインの時に一緒に起動します。ゴミ箱に入れますか？

            マイクとアクセシビリティの許可は、KoeSama にもう一度出してください（このあと案内が出ます）。
            """
        alert.addButton(withTitle: "ゴミ箱に入れる")
        alert.addButton(withTitle: "そのままにする")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSWorkspace.shared.recycle([url]) { _, error in
            if let error { FileHandle.standardError.write(Data("前のアプリをゴミ箱に入れられません: \(error.localizedDescription)\n".utf8)) }
        }
    }
}
