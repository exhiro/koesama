import AppKit

/// ホットキーに使える修飾キー。左右を区別する。
enum HotkeyKey: String, CaseIterable {
    case rightOption, rightCommand, rightControl, rightShift, fn

    var title: String {
        switch self {
        case .rightOption: return "右Option"
        case .rightCommand: return "右Command"
        case .rightControl: return "右Control"
        case .rightShift: return "右Shift"
        case .fn: return "Fn（地球儀）"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .rightOption: return 61
        case .rightCommand: return 54
        case .rightControl: return 62
        case .rightShift: return 60
        case .fn: return 63
        }
    }

    /// 押されているかを示すビット（左右を区別できる装置依存のビット。Fn は専用のビット）
    /// 左右を区別しない一般のビット（今そのキーが押されているかを問い合わせるときに使う）
    var generalFlag: CGEventFlags {
        switch self {
        case .rightOption: return .maskAlternate
        case .rightCommand: return .maskCommand
        case .rightControl: return .maskControl
        case .rightShift: return .maskShift
        case .fn: return .maskSecondaryFn
        }
    }

    var mask: UInt {
        switch self {
        case .rightOption: return 0x40
        case .rightCommand: return 0x10
        case .rightControl: return 0x2000
        case .rightShift: return 0x04
        case .fn: return 0x80_0000
        }
    }
}

/// 修飾キー1つをホットキーとして見張る。押した・離したを知らせる。
/// 他のアプリが前面のときも受け取るには、アクセシビリティの許可が必要。
final class Hotkey {
    var key: HotkeyKey?  // nil は「使わない」
    private var monitors: [Any] = []
    private(set) var down = false
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?

    init(key: HotkeyKey?) {
        self.key = key
    }

    func start() {
        let handler: (NSEvent) -> Void = { [weak self] event in self?.handle(event) }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handler) {
            monitors.append(global)
        } else {
            log("ホットキーの見張りを開始できません")
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { event in
            handler(event)
            return event
        }) {
            monitors.append(local)
        }
    }

    private func handle(_ event: NSEvent) {
        guard let key, event.keyCode == key.keyCode else { return }
        let pressed = event.modifierFlags.rawValue & key.mask != 0
        guard pressed != down else { return }
        down = pressed
        log("ホットキー \(key.title): \(pressed ? "押した" : "離した")")
        if pressed { onPress?() } else { onRelease?() }
    }
}

func log(_ text: String) {
    FileHandle.standardError.write(("[haas2me-app] " + text + "\n").data(using: .utf8)!)
}
