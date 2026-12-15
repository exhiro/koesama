import AppKit
import SwiftUI

/// 入力先（文字カーソル）が無いときに、認識した文章を捨てずに画面の左下へ浮かせておく小さな札。
/// 「コピー」「入力」「閉じる」を選ぶまで消えない。押しても前面のアプリは変わらない（入力先を選び直してから「入力」を押せる）。
final class KeepCard {
    private var panel: NSPanel?
    private var generation = 0

    func show(_ text: String, note: String, onType: @escaping () -> Void) {
        hide()
        generation += 1
        let mine = generation
        let view = KeepCardView(
            text: text, note: note,
            onCopy: { [weak self] in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                // 「コピーしました」を少し見せてから閉じる
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { if self?.generation == mine { self?.hide() } }
            },
            onType: { [weak self] in
                self?.hide()
                onType()
            },
            onClose: { [weak self] in self?.hide() })
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = host
        // マウスのある画面の左下
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        panel.setFrameOrigin(NSPoint(x: area.minX + 20, y: area.minY + 20))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; panel.animator().alphaValue = 1 }
        self.panel = panel
    }

    func hide() {
        generation += 1
        panel?.orderOut(nil)
        panel = nil
    }

    /// 見た目の確認用: 札を画像にする
    static func snapshot(_ text: String, note: String) -> NSImage? {
        let host = NSHostingView(rootView: KeepCardView(text: text, note: note, onCopy: {}, onType: {}, onClose: {}))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = NSImage(size: host.bounds.size)
        image.addRepresentation(rep)
        return image
    }
}

private final class KeepCardState: ObservableObject {
    @Published var copied = false
}

private struct KeepCardView: View {
    let text: String
    let note: String
    let onCopy: () -> Void
    let onType: () -> Void
    let onClose: () -> Void
    // @State はこのビルド環境（Xcode なし）では使えないので、小さな入れ物で持つ
    @ObservedObject private var state = KeepCardState()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "text.cursor").foregroundStyle(.secondary)
                Text(note).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button(action: onClose) { Image(systemName: "xmark").font(.caption.weight(.semibold)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("閉じる（文章は捨てる）")
            }
            Text(text)
                .font(.system(size: 13))
                .lineLimit(5)
                .truncationMode(.head)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button(action: {
                    state.copied = true
                    onCopy()
                }) {
                    Label(state.copied ? "コピーしました" : "コピー", systemImage: state.copied ? "checkmark" : "doc.on.doc")
                }
                .keyboardShortcut(.defaultAction)
                Button(action: onType) { Label("入力", systemImage: "keyboard") }
                    .help("入力したい場所をクリックしてから押すと、そこへ入力します")
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(width: 300)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12)))
    }
}
