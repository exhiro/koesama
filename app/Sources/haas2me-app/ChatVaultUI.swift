import AppKit
import CryptoKit
import LocalAuthentication
import SwiftUI
import UniformTypeIdentifiers

/// 会話の書き出し・読み込み、回復キーの表示・入力（2.0.0b7）
enum ChatVaultSheet: Identifiable, Equatable {
    case showKey(String)
    case enterKey(importing: URL?)  // URL があれば、そのファイルを開くための回復キー（鍵は切り替えない）

    var id: String {
        switch self {
        case .showKey: return "show"
        case .enterKey(let url): return "enter" + (url?.path ?? "")
        }
    }
}

enum ChatVaultFlow {
    static let fileType = UTType(filenameExtension: "koesamachat") ?? .data

    static func export(_ chat: ChatModel, _ confirm: ChatDeleteConfirm) {
        let panel = NSSavePanel()
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "KoeSama の会話 \(day.string(from: Date())).koesamachat"
        panel.allowedContentTypes = [fileType]
        panel.message = "会話と付けた画像を1つのファイルに書き出します。ファイルは暗号化され、開くにはこの Mac の回復キーが要ります"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let count = try chat.exportArchive(to: url)
            confirm.notice = "\(count)件の会話を書き出しました。別の Mac で読み込む時は、この Mac の回復キー（「…」の「回復キーを表示」）も控えておいてください"
        } catch {
            confirm.notice = "書き出せませんでした: \(error.localizedDescription)"
        }
    }

    static func chooseImport(_ chat: ChatModel, _ confirm: ChatDeleteConfirm) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [fileType]
        panel.allowsMultipleSelection = false
        panel.message = "KoeSama で書き出した会話のファイルを選んでください"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        finish(chat.importArchive(from: url), url: url, confirm)
    }

    static func finish(_ outcome: ChatModel.ImportOutcome, url: URL, _ confirm: ChatDeleteConfirm) {
        switch outcome {
        case .needKey: confirm.sheet = .enterKey(importing: url)
        case .failed(let message): confirm.notice = message
        case .done(let added, let updated, let same):
            var parts = ["\(added)件の会話を足しました"]
            if updated > 0 { parts.append("\(updated)件を新しい方に置き換えました") }
            if same > 0 { parts.append("\(same)件は同じか古いので、そのままにしました") }
            confirm.notice = parts.joined(separator: "。")
        }
    }

    /// Mac のパスワードか Touch ID で確かめてから出す（会話を読める鍵なので）
    static func showKey(_ confirm: ChatDeleteConfirm) {
        guard let key = ChatVault.key else {
            confirm.notice = ChatModel.noKeyMessage
            return
        }
        let code = ChatVault.recoveryCode(for: key)
        if ProcessInfo.processInfo.environment["KOESAMA_CHAT_KEY"] == "test" {
            confirm.sheet = .showKey(code)
            return
        }
        LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "チャットの回復キーを表示します") { ok, _ in
            DispatchQueue.main.async { if ok { confirm.sheet = .showKey(code) } }
        }
    }
}

struct ChatVaultSheetView: View {
    let sheet: ChatVaultSheet
    @ObservedObject var chat: ChatModel
    @ObservedObject var confirm: ChatDeleteConfirm
    @StateObject private var input = ChatKeyInput()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch sheet {
            case .showKey(let code): show(code)
            case .enterKey(let url): enter(url)
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    @ViewBuilder private func show(_ code: String) -> some View {
        Label("回復キー", systemImage: "key").font(.title3.weight(.semibold))
        Text("この Mac のチャットの暗号鍵です。別の Mac に会話を写す時や、キーチェーンを作り直した時に入力すると、会話を開けます。")
            .fixedSize(horizontal: false, vertical: true)
        Text(code.split(separator: "-").enumerated().map { ($0.offset == 6 ? "\n" : $0.offset == 0 ? "" : "-") + $0.element }.joined())
            .font(.system(.body, design: .monospaced))
            .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
        Label("パスワード管理アプリなど、安全な所に控えてください。人に見せないでください（このキーと会話のファイルがあれば、会話を読めます）。", systemImage: "exclamationmark.triangle")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
            Button("コピー") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
                input.copied = true
            }
            if input.copied { Text("コピー済み").font(.callout).foregroundStyle(.secondary) }
            Spacer()
            Button("閉じる") { confirm.sheet = nil }.keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private func enter(_ url: URL?) -> some View {
        let key = ChatVault.key(fromRecovery: input.text)
        Label(url == nil ? "回復キーを入力" : "書き出した Mac の回復キー", systemImage: "key").font(.title3.weight(.semibold))
        Text(url == nil
             ? "前の Mac（またはキーチェーンを作り直す前）の回復キーを入れると、この Mac の鍵をそれに切り替えます。今読める会話は新しい鍵で封じ直すので、消えません。今の回復キーは使えなくなります。"
             : "このファイルは別の鍵で書き出されています。書き出した Mac の回復キーを入れてください。読み込んだ会話は、この Mac の鍵で封じ直します（この Mac の鍵は変わりません）。")
            .fixedSize(horizontal: false, vertical: true)
        TextField("XXXXX-XXXXX-…", text: $input.text)
            .font(.system(.body, design: .monospaced))
            .textFieldStyle(.roundedBorder)
        Text(input.text.isEmpty ? "区切りの「-」や空白、大文字・小文字は問いません" : key == nil ? "まだ正しい回復キーになっていません（足りないか、打ち間違い）" : "正しい形の回復キーです")
            .font(.callout).foregroundStyle(input.text.isEmpty ? Color.secondary : key == nil ? Color.orange : Color.green)
        HStack {
            Spacer()
            Button("やめる") { confirm.sheet = nil }.keyboardShortcut(.cancelAction)
            Button(url == nil ? "この鍵に切り替える" : "読み込む") {
                guard let key else { return }
                confirm.sheet = nil
                if let url {
                    ChatVaultFlow.finish(chat.importArchive(from: url, key: key), url: url, confirm)
                } else if let opened = chat.adoptKey(key) {
                    confirm.notice = "回復キーの鍵に切り替えました。" + (opened > 0 ? "開けるようになった会話: \(opened)件" : "")
                } else {
                    confirm.notice = "キーチェーンの鍵を入れ替えられませんでした。会話はそのままです"
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(key == nil)
        }
    }
}

/// シートの入力（@State が使えない環境なので、小さなモデルで持つ）
final class ChatKeyInput: ObservableObject {
    @Published var text = ""
    @Published var copied = false
}

/// 見た目の確かめ用（--vaultsheetcheck 出力.png show|enter|import）。KOESAMA_CHAT_KEY=test で
func renderVaultSheetCheck(out: String, mode: String) -> Bool {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let confirm = ChatDeleteConfirm()
    let sheet: ChatVaultSheet
    switch mode {
    case "show": sheet = .showKey(ChatVault.recoveryCode(for: ChatVault.key!))
    case "import": sheet = .enterKey(importing: URL(fileURLWithPath: "/tmp/x.koesamachat"))
    default: sheet = .enterKey(importing: nil)
    }
    let view = ChatVaultSheetView(sheet: sheet, chat: ChatModel.shared, confirm: confirm)
        .background(Color(nsColor: .windowBackgroundColor))
    let host = NSHostingView(rootView: view)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    window.setContentSize(host.fittingSize)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
    host.cacheDisplay(in: host.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { return false }
    return (try? png.write(to: URL(fileURLWithPath: out))) != nil
}
