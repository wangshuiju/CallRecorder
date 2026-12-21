import AppKit

/// 「推荐给朋友」：把推荐语加官网地址复制到剪贴板，再弹一个小提示。
enum Share {
    /// 剪贴板里的纯文字。地址放在结尾，聊天软件里能直接点开
    static func message(productPage: String) -> String {
        "我找到了一个办公神器，可以自动录制会议和微信电话，并转换成逐字稿。全程都在自己电脑上进行转换，不存在隐私泄露的问题，而且开源免费。官网地址：\(productPage)"
    }

    static let toastText = "已复制推荐语，去微信里粘贴发给朋友吧"

    /// 写进剪贴板，成功返回 true
    @discardableResult
    static func copy(productPage: String, to board: NSPasteboard = .general) -> Bool {
        board.clearContents()
        return board.setString(message(productPage: productPage), forType: .string)
    }

    /// 复制后的入口：复制并显示提示
    static func recommend(productPage: String) {
        let ok = copy(productPage: productPage)
        Log.info(ok ? "推荐语已复制到剪贴板" : "推荐语复制失败")
        Toast.show(ok ? toastText : "复制失败，请再点一次")
    }
}

/// 屏幕上方居中的小提示，不需要通知权限，约 2 秒后自己消失。不抢键盘焦点，不点也不挡操作。
final class Toast {
    private static var current: Toast?
    private let panel: NSPanel

    static func show(_ text: String, seconds: TimeInterval = 2) {
        current?.close()
        current = Toast(text, seconds)
    }

    private init(_ text: String, _ seconds: TimeInterval) {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .white
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 40, height: label.frame.height + 24)
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        let bg = NSView(frame: NSRect(origin: .zero, size: size))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.92).cgColor
        bg.layer?.cornerRadius = 10
        label.frame.origin = NSPoint(x: 20, y: 12)
        bg.addSubview(label)
        panel.contentView = bg
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.maxY - size.height - 24))
        }
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, Toast.current === self else { return }
            self.close()
        }
    }

    private func close() {
        panel.orderOut(nil)
        if Toast.current === self { Toast.current = nil }
    }
}
