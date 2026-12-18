import AppKit

/// 菜单栏图标，全部用代码画（和 App 图标同一个图形：左边声波，右边文字行）。
///
/// 不用 button.contentTintColor 上色：实测（macOS 26）菜单栏按钮会把它渲染成纯黑，深色菜单栏上看不见。
/// - 监听中：单色模板图，系统按菜单栏深浅自动变黑或变白。
/// - 录音中 / 异常：自带实心底色（红 / 橙）和白色或黑色图形，不依赖菜单栏颜色，任何壁纸上都看得清。
/// 三种状态的形状也不同，不只靠颜色区分。
enum StatusIcon {
    enum Kind: CaseIterable { case listening, recording, warning }

    static let size = NSSize(width: 22, height: 18)

    static func image(_ kind: Kind) -> NSImage {
        let img = NSImage(size: size, flipped: false) { _ in draw(kind); return true }
        img.isTemplate = kind == .listening
        return img
    }

    private static func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        let r = min(w, h) / 2
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r).fill()
    }

    private static func badge(_ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 1, width: 22, height: 16), xRadius: 5, yRadius: 5).fill()
    }

    private static func draw(_ kind: Kind) {
        switch kind {
        case .listening:
            NSColor.black.setFill()
            bar(1, 5.5, 2, 7); bar(4.5, 2, 2, 14); bar(8, 5, 2, 8)       // 声波
            bar(12.5, 12, 8.5, 2); bar(12.5, 8, 8.5, 2); bar(12.5, 4, 5.5, 2)   // 文字行
        case .recording:
            badge(NSColor(srgbRed: 0.90, green: 0.13, blue: 0.15, alpha: 1))
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: 3.5, y: 6, width: 6, height: 6)).fill()   // 录音圆点
            bar(12, 6.5, 1.8, 5); bar(15, 4, 1.8, 10); bar(18, 6.5, 1.8, 5)          // 声波
        case .warning:
            badge(NSColor(srgbRed: 1.0, green: 0.70, blue: 0.0, alpha: 1))
            NSColor.black.setFill()
            bar(9.9, 7.6, 2.2, 6.9); bar(9.8, 3.7, 2.4, 2.4)
        }
    }
}
