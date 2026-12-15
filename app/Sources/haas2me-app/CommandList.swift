import AppKit
import SwiftUI

/// 録音中に 0 を押している間だけ、画面の中央に出す指示の一覧（0.8.7）。
/// 1〜9 と、10個目からの2桁の番号（0.8.8。1 → 2 と続けて押すと12番）を並べる。
final class CommandList {
    struct Item: Equatable {
        var title: String
        var model: String?  // 外部の LLM を割り当てていれば、その名前
    }

    private var panel: NSPanel?

    var isVisible: Bool { panel != nil }

    /// selected: いま選んでいる指示の番号（1から。無ければ nil）
    func show(_ items: [Item], selected: Int?) {
        let host = NSHostingView(rootView: CommandListView(items: items, selected: selected))
        let size = host.fittingSize
        let panel = self.panel ?? Self.makePanel()
        panel.contentView = host
        // マウスのある画面の中央
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        panel.setFrame(
            NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height),
            display: true)
        if self.panel == nil {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.12; panel.animator().alphaValue = 1 }
        }
        self.panel = panel
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        return panel
    }

    /// 見た目の確認用: 一覧を画像にする
    static func snapshot(_ items: [Item], selected: Int?) -> NSImage? {
        let host = NSHostingView(rootView: CommandListView(items: items, selected: selected))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = NSImage(size: host.bounds.size)
        image.addRepresentation(rep)
        return image
    }
}

private struct CommandListView: View {
    let items: [CommandList.Item]
    let selected: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("指示（話しながら数字キー）")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                .padding(.bottom, 2)
            ForEach(Array(items.prefix(99).enumerated()), id: \.offset) { index, item in
                row(key: "\(index + 1)", title: item.title, model: item.model, on: selected == index + 1)
            }
            row(key: "0", title: selected == nil ? "指示なし" : "取り消し", model: nil, on: false, dim: true)
            if items.count > 9 {
                Text("10 から: 2桁を続けて押す（1 → 2 で 12）")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                    .padding(.top, 4)
            }
        }
        .padding(18)
        .frame(width: 340, alignment: .leading)
        .background(VisualEffect().clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)))
    }

    private func row(key: String, title: String, model: String?, on: Bool, dim: Bool = false) -> some View {
        HStack(spacing: 10) {
            Text(key)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(on ? .black : .white)
                .frame(width: 26, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(on ? Color.white : Color.white.opacity(0.16)))
            Text(title)
                .font(.system(size: 14, weight: on ? .semibold : .regular))
                .foregroundStyle(.white.opacity(dim ? 0.6 : 0.95))
                .lineLimit(1)
            Spacer(minLength: 6)
            if let model {
                Text(model).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            }
        }
    }
}

private struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.state = .active
        view.appearance = NSAppearance(named: .vibrantDark)
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
