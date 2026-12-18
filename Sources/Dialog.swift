import AppKit

/// 程序运行中的提示窗口，非模态。
/// 不用 NSAlert.runModal：实测 macOS 26 在模态弹窗期间不重画菜单栏图标，弹窗没关时开始录音，图标不会变红。
final class Dialog: NSObject {
    private static var open: [Dialog] = []   // 窗口开着时保活
    private let alert = NSAlert()
    private let done: (Int) -> Void

    /// done 的参数是点了第几个按钮（从 0 开始）。在主线程调用。
    static func show(_ title: String, _ text: String, buttons: [String] = ["好"], accessory: NSView? = nil, done: @escaping (Int) -> Void = { _ in }) {
        let d = Dialog(title, text, buttons, accessory, done)
        open.append(d)
        NSApp.activate(ignoringOtherApps: true)
        d.alert.window.level = .modalPanel
        d.alert.window.center()
        d.alert.window.makeKeyAndOrderFront(nil)
    }

    private init(_ title: String, _ text: String, _ buttons: [String], _ accessory: NSView?, _ done: @escaping (Int) -> Void) {
        self.done = done
        super.init()
        alert.messageText = title
        alert.informativeText = text
        alert.accessoryView = accessory
        for (i, t) in buttons.enumerated() {
            let b = alert.addButton(withTitle: t)
            b.tag = i
            b.target = self
            b.action = #selector(click)
        }
        alert.layout()
    }

    @objc private func click(_ b: NSButton) {
        alert.window.orderOut(nil)
        Dialog.open.removeAll { $0 === self }
        done(b.tag)
    }
}
