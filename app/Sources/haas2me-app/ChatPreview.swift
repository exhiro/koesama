import AppKit
import PDFKit
import SwiftUI

// チャットに付けた画像と書類を、アプリの中で見る（2.0.0b10）。
// 前は平文の写しを一時フォルダに置いてプレビューなどで開いていた。極めて機密な書類を扱う前提で、
// 利用者が選んでいない場所に平文を書かないため、メモリの中で開いて表示する。
// ファイルにしたい時は「書き出す…」で、利用者が選んだ場所にだけ平文で書く。

enum ChatPreview {
    enum Content {
        case image(NSImage)
        case pdf(PDFDocument)
        case text(String)
    }

    private static var windows: [NSWindow] = []

    static func show(image name: String) {
        guard let data = ChatVault.openFile(ChatModel.imageURL(name)), let image = NSImage(data: data) else { return NSSound.beep() }
        open(title: "付けた画像", content: .image(image), exportName: name, exportData: data)
    }

    static func show(file: ChatFile) {
        guard let original = ChatVault.openFile(ChatModel.imageURL(file.original)) else { return NSSound.beep() }
        let content: Content
        if file.ext.lowercased() == "pdf", let document = PDFDocument(data: original) {
            content = .pdf(document)
        } else {
            let text = ChatVault.openFile(ChatModel.imageURL(file.textFile)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            content = .text(text.isEmpty ? "（文字を取り出せませんでした）" : text)
        }
        open(title: file.name, content: content, exportName: file.name, exportData: original)
    }

    private static func open(title: String, content: Content, exportName: String, exportData: Data) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 640),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChatPreviewView(content: content, exportName: exportName, exportData: exportData) { [weak window] in
            window?.close()
        })
        window.center()
        windows.append(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { note in
            windows.removeAll { $0 === note.object as AnyObject }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// 利用者が選んだ場所にだけ、平文で書き出す
    static func export(name: String, data: Data) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.message = "ここに書き出すファイルは暗号化されません"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? data.write(to: url, options: .atomic)
    }
}

struct ChatPreviewView: View {
    let content: ChatPreview.Content
    let exportName: String
    let exportData: Data
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch content {
                case .image(let image):
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 1400).padding(12)
                    }
                case .pdf(let document):
                    PDFPreview(document: document)
                case .text(let text):
                    ScrollView {
                        Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Spacer()
                Button("書き出す…") { ChatPreview.export(name: exportName, data: exportData) }
                Button("閉じる", action: close).keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(minWidth: 420, minHeight: 360)
    }
}

/// PDF のページを絵にして縦に並べる（PDFView は画面の外で描かれず、写して確かめられないため。ページはメモリの中で描く）
struct PDFPreview: View {
    let document: PDFDocument

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(0 ..< document.pageCount, id: \.self) { index in
                    if let page = document.page(at: index) {
                        let bounds = page.bounds(for: .mediaBox)
                        let scale = 1400 / max(bounds.width, 1)
                        Image(nsImage: page.thumbnail(of: NSSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox))
                            .resizable().aspectRatio(contentMode: .fit)
                            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                    }
                }
            }
            .padding(16)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

/// 確かめ用: プレビューの窓の中身を PNG に写す（--previewcheck 出力.png 元のファイル）。PDF・画像・それ以外は文
func renderPreviewCheck(out: String, source: URL) -> Bool {
    NSApplication.shared.setActivationPolicy(.accessory)
    guard let data = try? Data(contentsOf: source) else { return false }
    let content: ChatPreview.Content
    switch source.pathExtension.lowercased() {
    case "pdf": guard let document = PDFDocument(data: data) else { return false }; content = .pdf(document)
    case "png", "jpg", "jpeg", "heic": guard let image = NSImage(data: data) else { return false }; content = .image(image)
    default: content = .text((try? DocText.read(source).get()) ?? String(decoding: data, as: UTF8.self))
    }
    let host = NSHostingView(rootView: ChatPreviewView(content: content, exportName: source.lastPathComponent, exportData: data) {}
        .background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560), styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = host
    host.frame = NSRect(x: 0, y: 0, width: 720, height: 560)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.8))
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
    host.cacheDisplay(in: host.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { return false }
    return (try? png.write(to: URL(fileURLWithPath: out))) != nil
}
