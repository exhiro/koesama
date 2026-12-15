import Foundation

/// アプリの名前と版。画面に出す名前はここだけで決める。
/// （プロジェクトのフォルダ、Python のパッケージ、識別子 `haas2me-app` は haas2me のまま。
///   識別子を変えると、設定と Mac の許可を引き継げなくなる）
enum AppInfo {
    static let name = "Kotodama"

    /// 版。.app のときは Info.plist（make-app.sh が pyproject.toml から写す）。ターミナルから動かしているときは nil
    static var version: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    /// 作った日時（make-app.sh が入れる、年月日時分の数字）
    static var build: String? {
        guard version != nil else { return nil }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    static var versionLabel: String { version.map { "バージョン \($0)" } ?? "開発版（ターミナルから起動）" }
    static var title: String { version.map { "\(name) \($0)" } ?? "\(name)（開発版）" }
}
