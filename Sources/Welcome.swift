import AppKit

/// 第一次打开时告诉用户：已经装好，程序在菜单栏里，长这个样子。只出现一次。
enum Welcome {
    private static let flag = Config.dir.appendingPathComponent(".welcomed")

    static func showOnce(then next: @escaping () -> Void) {
        guard !FileManager.default.fileExists(atPath: flag.path) else { next(); return }
        try? Data().write(to: flag)
        Log.info("首次打开：显示「已装好」提示")
        Dialog.show("\(AppInfo.name)已经装好，正在运行",
                    "它没有主窗口，也不在程序坞里。\n请看屏幕右上角的菜单栏，找到下面这个图标，点它就能看到菜单。\n图标太多时可能被挤掉或被刘海挡住，退出几个别的菜单栏程序就会出现。\n\n以后开机自动运行，微信、钉钉、腾讯会议通话时自动录音。",
                    buttons: ["知道了"], accessory: IconLegend(frame: NSRect(x: 0, y: 0, width: 230, height: 62))) { _ in next() }
    }

    /// 图例：深、浅两种菜单栏上的监听图标，以及录音中的图标
    private final class IconLegend: NSView {
        override func draw(_ dirtyRect: NSRect) {
            cell(0, NSColor(white: 0.93, alpha: 1), .black, .listening, "监听中")
            cell(80, NSColor(srgbRed: 0.10, green: 0.16, blue: 0.28, alpha: 1), .white, .listening, "深色菜单栏")
            cell(160, NSColor(white: 0.93, alpha: 1), .black, .recording, "录音中")
        }
        private func cell(_ x: CGFloat, _ bg: NSColor, _ fg: NSColor, _ kind: StatusIcon.Kind, _ caption: String) {
            bg.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: 22, width: 70, height: 36), xRadius: 8, yRadius: 8).fill()
            let icon = StatusIcon.image(kind)
            let shown = icon.isTemplate ? NSImage(size: icon.size, flipped: false) { r in
                icon.draw(in: r); fg.set(); r.fill(using: .sourceIn); return true
            } : icon
            shown.draw(in: NSRect(x: x + 24, y: 31, width: 22, height: 18))
            let p = NSMutableParagraphStyle(); p.alignment = .center
            (caption as NSString).draw(in: NSRect(x: x - 5, y: 0, width: 80, height: 17), withAttributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p])
        }
    }
}
