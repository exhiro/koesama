import CoreGraphics
import Foundation

/// 録音中だけ数字キーと Esc を横取りする（押したキーが入力欄に入らないようにする）。
///
/// キー入力の通り道に割り込むので、ここが詰まるとキーボード全体が重くなる。そのため:
/// - 専用のスレッドで動かす（アプリ本体の処理が遅れても影響しない）
/// - 中では「横取りするかどうか」の判定だけを行い、処理は本体のスレッドへ渡す
/// - armed が false の間は、何もせずにそのまま通す
final class KeyTap {
    /// 数字キーのキーコード → 数字
    private static let digits: [Int64: Int] = [29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    private let lock = NSLock()
    private var _armed = false
    /// true の間だけ数字キーを横取りする
    var armed: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _armed }
        set { lock.lock(); _armed = newValue; lock.unlock() }
    }
    /// 数字が押された（本体のスレッドで呼ばれる）
    var onDigit: ((Int) -> Void)?
    /// 0 が離された（指示の一覧を閉じる。本体のスレッドで呼ばれる）
    var onZeroUp: (() -> Void)?

    private var _recording = false
    private var swallowEscapeUp = false  // 横取りした Esc の「離した」も、録音が終わった後で1回だけ横取りする
    /// true の間（録音中）だけ Esc を横取りして、録音の取り消しに使う
    var recording: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _recording }
        set { lock.lock(); _recording = newValue; lock.unlock() }
    }
    /// 言語を切り替えるキー（E）のキーコード
    static let languageKey: Int64 = 14
    private var _switchable = false
    /// true の間（音声入力の録音中）だけ E を横取りして、言語の切り替えに使う
    var switchable: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _switchable }
        set { lock.lock(); _switchable = newValue; lock.unlock() }
    }
    /// 録音中に E が押された（本体のスレッドで呼ばれる）
    var onLanguage: (() -> Void)?
    /// 録音中に Esc が押された（本体のスレッドで呼ばれる）
    var onEscape: (() -> Void)?
    fileprivate var port: CFMachPort?

    func start() {
        let thread = Thread { [self] in
            let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            guard
                let port = CGEvent.tapCreate(
                    tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                    eventsOfInterest: CGEventMask(mask), callback: keyTapCallback,
                    userInfo: Unmanaged.passUnretained(self).toOpaque())
            else {
                log("数字キーの横取りを開始できません（アクセシビリティの許可を確認）")
                return
            }
            self.port = port
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            CFRunLoopRun()
        }
        thread.name = "haas2me.keytap"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // 止められたら入れ直す
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.keyboardEventKeycode) == 53 {  // Esc
            if type == .keyDown, recording {
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                    lock.lock(); swallowEscapeUp = true; lock.unlock()
                    DispatchQueue.main.async { [weak self] in self?.onEscape?() }
                }
                return nil
            }
            if type == .keyUp {
                lock.lock()
                let swallow = swallowEscapeUp
                swallowEscapeUp = false
                lock.unlock()
                if swallow { return nil }
            }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.keyboardEventKeycode) == Self.languageKey, switchable {
            if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                DispatchQueue.main.async { [weak self] in self?.onLanguage?() }
            }
            return nil  // 入力欄には渡さない
        }
        guard armed, let digit = Self.digits[event.getIntegerValueField(.keyboardEventKeycode)] else {
            return Unmanaged.passUnretained(event)
        }
        if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            DispatchQueue.main.async { [weak self] in self?.onDigit?(digit) }
        } else if type == .keyUp, digit == 0 {
            DispatchQueue.main.async { [weak self] in self?.onZeroUp?() }
        }
        return nil  // 押した分も離した分も、入力欄には渡さない
    }
}

private func keyTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    return Unmanaged<KeyTap>.fromOpaque(userInfo).takeUnretainedValue().handle(type: type, event: event)
}
