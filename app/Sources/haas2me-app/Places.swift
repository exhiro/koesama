import Foundation

/// 置き場所。2つの形がある。
/// - 配る形: .app の中（Contents/Resources/engine）にエンジン（kotodama-engine と部品）、Contents/Resources/models に日本語の認識モデルがある。
///   利用者のデータ（単語帳、指示、記録、取得したモデル）は ~/Library/Application Support/Kotodama/ に置く
/// - 開発の形: プロジェクトのフォルダの .venv を使い、データもそのフォルダに置く（make-app.sh で作った .app と、ターミナルから）
/// ログはどちらも ~/Library/Application Support/Kotodama/Logs/ に書く。
struct Places {
    enum Kind { case bundled, development }

    let kind: Kind
    /// 利用者のデータの置き場（vocab.txt などと、data/、models/）
    let home: URL
    /// 開発の形のときの、プロジェクトのフォルダ
    let projectRoot: URL?
    /// 配る形のときの、同梱のエンジンとモデル（どちらも読むだけ）
    let engine: URL?
    let bundledModels: URL?

    /// ~/Library/Application Support/Kotodama
    static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kotodama", isDirectory: true)
    }
    static var logs: URL { support.appendingPathComponent("Logs", isDirectory: true) }
    static var logFile: URL { logs.appendingPathComponent("kotodama.log") }
    /// 0.3.1 まで使っていたログ（認識結果が残っていることがある）
    static var legacyLogFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/haas2me.log")
    }

    /// 取得したモデルの置き場
    var models: URL { home.appendingPathComponent("models", isDirectory: true) }

    /// 自分（利用者）だけが読み書きできるフォルダを作る
    static func makePrivateFolder(_ url: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    static func find() -> Places? {
        let resources = Bundle.main.resourceURL
        if let resources, FileManager.default.fileExists(atPath: resources.appendingPathComponent("engine/kotodama-engine").path) {
            // 配る形: 同梱のものだけを使い、環境変数や周りのフォルダは見ない（よそから差し替えられないように）
            makePrivateFolder(support)
            return Places(
                kind: .bundled, home: support, projectRoot: nil,
                engine: resources.appendingPathComponent("engine", isDirectory: true),
                // 0.7.0 から日本語のモデルは同梱しない（取得する）。同梱のフォルダがあれば使う
                bundledModels: FileManager.default.fileExists(atPath: resources.appendingPathComponent("models").path)
                    ? resources.appendingPathComponent("models", isDirectory: true) : nil)
        }
        guard let root = EngineProcess.findRoot() else { return nil }
        return Places(kind: .development, home: root, projectRoot: root, engine: nil, bundledModels: nil)
    }

    /// 日本語の認識モデル（取得したもの、なければ同梱のもの）
    func modelFolder(_ name: String) -> URL {
        let own = models.appendingPathComponent(name, isDirectory: true)
        if !FileManager.default.fileExists(atPath: own.path), let bundledModels {
            let bundled = bundledModels.appendingPathComponent(name, isDirectory: true)
            if FileManager.default.fileExists(atPath: bundled.path) { return bundled }
        }
        return own
    }
}

/// ログの書き込み先を開く（Finder から起動したとき）。エンジンの分も同じファイルに入る。
/// 自分だけが読めるファイル（0600）にし、5MB を超えていたら作り直す。
enum LogFile {
    static func open() {
        let fm = FileManager.default
        Places.makePrivateFolder(Places.support)
        Places.makePrivateFolder(Places.logs)
        // 前の置き場のログは消す（認識結果が残っていることがあるため）
        try? fm.removeItem(at: Places.legacyLogFile)
        let path = Places.logFile.path
        let size = (try? fm.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        if !fm.fileExists(atPath: path) || (size ?? 0) > 5_000_000 {
            fm.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        freopen(path, "a", stderr)
        setvbuf(stderr, nil, _IOLBF, 0)
    }

    /// 中身を空にする（「今すぐ全部消す」と、保存をオフにしたとき。保存オンの間は認識結果が書かれているため）
    static func clear() {
        guard isatty(2) == 0 else { return }
        fflush(stderr)
        ftruncate(fileno(stderr), 0)
    }
}
