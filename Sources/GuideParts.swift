import AppKit

/// 引导窗口的颜色和小零件。都用 draw 画，深色和浅色自动切换。
enum GuideColor {
    static let brand = pair(0x2A50E8, 0x86A0FF)
    static let fill = pair(0x2F55EE, 0x3F66F5)         // 主按钮底色，上面放白字
    static let passed = pair(0x14854A, 0x46D483)
    static let wrong = pair(0xD3232C, 0xFF7B7B)
    static let page = pair(0xFFFFFF, 0x171A26)
    static let card = pair(0xF1F5FF, 0x222840)
    static let cardEdge = pair(0xA9BCFF, 0x4A62C4)
    static let text = pair(0x131B33, 0xF1F3FB)
    static let soft = pair(0x525C78, 0xB0B8D0)
    static let line = pair(0xD3DBEE, 0x3A425C)
    static let sky = pair(0xE3EBFF, 0x2B3E8F)
    static let sea = pair(0xB4C8FF, 0x17214F)
    static let wave = pair(0xFFFFFF, 0x6E8BFF)
    static let bubble = pair(0xFFFFFF, 0x10162E)

    private static func pair(_ light: Int, _ dark: Int) -> NSColor {
        func c(_ v: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? c(dark) : c(light) }
    }
}

func guideLabel(_ s: String = "", _ size: CGFloat, _ weight: NSFont.Weight = .regular, _ color: NSColor = GuideColor.text, wraps: Bool = true) -> NSTextField {
    let l = wraps ? NSTextField(wrappingLabelWithString: s) : NSTextField(labelWithString: s)
    l.font = .systemFont(ofSize: size, weight: weight)
    l.textColor = color
    l.isSelectable = false
    return l
}

extension NSStackView {
    convenience init(_ o: NSUserInterfaceLayoutOrientation, _ spacing: CGFloat, _ views: [NSView]) {
        self.init(views: views)
        orientation = o
        self.spacing = spacing
        alignment = o == .vertical ? .leading : .centerY
    }
}

/// 引导窗口的按钮：主按钮（蓝底白字）、次按钮（描边）、文字按钮
final class GuideButton: NSButton {
    enum Look { case primary, secondary, quiet }
    private let look: Look
    private let onClick: () -> Void
    private var hovering = false { didSet { needsDisplay = true } }

    init(_ title: String, _ look: Look, _ onClick: @escaping () -> Void) {
        self.look = look
        self.onClick = onClick
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        font = .systemFont(ofSize: 14, weight: look == .quiet ? .regular : .semibold)
        target = self
        action = #selector(clicked)
        if look == .primary { keyEquivalent = "\r" }
        setContentHuggingPriority(.required, for: .horizontal)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func clicked() { onClick() }
    /// 从系统弹窗、系统设置回来时窗口常常不在最前，第一下点击就要算数
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseEntered(with e: NSEvent) { hovering = true }
    override func mouseExited(with e: NSEvent) { hovering = false }
    override var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    override var intrinsicContentSize: NSSize {
        let w = (title as NSString).size(withAttributes: [.font: font!]).width
        return NSSize(width: ceil(w) + (look == .quiet ? 16 : 36), height: 36)
    }

    private var shape: NSBezierPath { NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { shape.fill() }

    override func draw(_ r: NSRect) {
        let ink: NSColor
        switch look {
        case .primary: GuideColor.fill.setFill(); shape.fill(); ink = .white
        case .secondary: GuideColor.page.setFill(); shape.fill(); GuideColor.cardEdge.setStroke(); shape.lineWidth = 1.5; shape.stroke(); ink = GuideColor.brand
        case .quiet: ink = GuideColor.soft
        }
        if isHighlighted || hovering {
            NSColor.black.withAlphaComponent(isHighlighted ? 0.16 : 0.06).setFill()
            shape.fill()
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: font!, .foregroundColor: ink]
        let s = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2), withAttributes: attrs)
    }
}

/// 一步的状态：图形加文字，不只靠颜色区分。绿勾、红叉、转圈
final class GuideBadge: NSStackView {
    private let mark = Mark()
    private let spinner = NSProgressIndicator()
    private let label = guideLabel("", 15, .semibold, wraps: false)

    init() {
        super.init(frame: .zero)
        spacing = 6
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        for v in [mark, spinner, label] { addArrangedSubview(v) }
        setHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ step: GuideStep, _ s: GuideStatus) {
        let busy = s == .checking || s.isBusy
        mark.isHidden = busy
        spinner.isHidden = !busy
        busy ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
        mark.ok = s == .passed
        label.stringValue = step.badge(s)
        label.textColor = busy ? GuideColor.brand : s == .passed ? GuideColor.passed : GuideColor.wrong
    }

    private final class Mark: NSView {
        var ok = false { didSet { needsDisplay = true } }
        override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 24) }
        override func draw(_ r: NSRect) {
            (ok ? GuideColor.passed : GuideColor.wrong).setFill()
            NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
            let p = NSBezierPath()
            if ok {
                p.move(to: NSPoint(x: 7, y: 12)); p.line(to: NSPoint(x: 10.8, y: 8.2)); p.line(to: NSPoint(x: 17.2, y: 15.4))
            } else {
                p.move(to: NSPoint(x: 8, y: 8)); p.line(to: NSPoint(x: 16, y: 16))
                p.move(to: NSPoint(x: 16, y: 8)); p.line(to: NSPoint(x: 8, y: 16))
            }
            p.lineWidth = 2.6
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            GuideColor.page.setStroke()
            p.stroke()
        }
    }
}

/// 下载模型的进度：进度条、数字、走到哪一小步
final class GuideProgress: NSStackView {
    private let bar = Bar()
    private let amount = guideLabel("", 13, .medium, wraps: false)
    private let phases = (0..<4).map { _ in guideLabel("", 13, wraps: false) }

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        amount.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        var row: [NSView] = []
        for p in phases { row += row.isEmpty ? [p] : [guideLabel("›", 13, .regular, GuideColor.soft, wraps: false), p] }
        for v in [NSStackView(.horizontal, 8, row), bar, amount] { addArrangedSubview(v) }
        bar.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ s: GuideStatus) {
        let phase: Int
        switch s {
        case .downloading(let got, let total):
            phase = 0
            let f = total > 0 ? Double(got) / Double(total) : 0
            bar.fraction = f
            amount.stringValue = "\(Int(f * 100))%　已下 \(got / 1_000_000) MB，共 \(Int((Double(total) / 1e6).rounded())) MB"
        case .verifying: phase = 1; bar.fraction = 1; amount.stringValue = "下载完了，正在核对文件有没有缺损"
        case .configuring: phase = 2; bar.fraction = 1; amount.stringValue = "文件没问题，马上就好"
        default: phase = 3; bar.fraction = 1; amount.stringValue = "以后录完音会自动转成文字"
        }
        for (i, l) in phases.enumerated() {
            let name = ["下载", "检查文件", "配置", "已装好"][i]
            l.stringValue = i < phase || phase == 3 ? "✓ " + name : i == phase ? "正在" + name : name
            l.textColor = i < phase || phase == 3 ? GuideColor.passed : i == phase ? GuideColor.brand : GuideColor.soft
            l.font = .systemFont(ofSize: 13, weight: i == phase ? .semibold : .regular)
        }
    }

    private final class Bar: NSView {
        var fraction = 0.0 { didSet { needsDisplay = true; setAccessibilityValue(NSNumber(value: fraction)) } }
        override init(frame: NSRect) {
            super.init(frame: frame)
            setAccessibilityElement(true)
            setAccessibilityRole(.progressIndicator)
            setAccessibilityLabel("下载进度")
        }
        required init?(coder: NSCoder) { fatalError() }
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 10) }
        override func draw(_ r: NSRect) {
            GuideColor.line.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
            guard fraction > 0 else { return }
            GuideColor.fill.setFill()
            NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: max(10, bounds.width * fraction), height: 10), xRadius: 5, yRadius: 5).fill()
        }
    }
}

/// 最后一页：菜单栏的样子，圈出我们的图标
final class GuideMenuBar: NSView {
    override var intrinsicContentSize: NSSize { NSSize(width: 480, height: 84) }
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("\(AppInfo.name)的图标在屏幕右上角的菜单栏里")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ r: NSRect) {
        let strip = NSRect(x: 0, y: bounds.height - 44, width: bounds.width, height: 44)
        GuideColor.card.setFill()
        NSBezierPath(roundedRect: strip, xRadius: 12, yRadius: 12).fill()

        let time: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: GuideColor.soft]
        ("周一 14:05" as NSString).draw(at: NSPoint(x: strip.maxX - 88, y: strip.minY + 13), withAttributes: time)
        for (i, n) in ["battery.75percent", "wifi"].enumerated() {
            tinted(NSImage(systemSymbolName: n, accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: 15, weight: .medium))!, GuideColor.soft)
                .draw(centeredAt: NSPoint(x: strip.maxX - 112 - CGFloat(i) * 38, y: strip.midY))
        }
        // 我们的图标
        let c = NSPoint(x: strip.maxX - 200, y: strip.midY)
        let box = NSBezierPath(roundedRect: NSRect(x: c.x - 22, y: c.y - 16, width: 44, height: 32), xRadius: 9, yRadius: 9)
        GuideColor.fill.setFill()
        box.fill()
        tinted(StatusIcon.image(.listening), .white).draw(centeredAt: c)
        // 指给用户看
        GuideColor.brand.setStroke()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: c.x, y: strip.minY - 2)); p.line(to: NSPoint(x: c.x, y: strip.minY - 16))
        p.move(to: NSPoint(x: c.x - 5, y: strip.minY - 8)); p.line(to: NSPoint(x: c.x, y: strip.minY - 2)); p.line(to: NSPoint(x: c.x + 5, y: strip.minY - 8))
        p.lineWidth = 2; p.lineCapStyle = .round; p.lineJoinStyle = .round
        p.stroke()
        let words: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: GuideColor.brand]
        let s = "就是这个图标，点它看菜单" as NSString
        s.draw(at: NSPoint(x: c.x - s.size(withAttributes: words).width / 2, y: 0), withAttributes: words)
    }

    private func tinted(_ i: NSImage, _ c: NSColor) -> NSImage {
        NSImage(size: i.size, flipped: false) { r in i.draw(in: r); c.set(); r.fill(using: .sourceIn); return true }
    }
}

private extension NSImage {
    func draw(centeredAt p: NSPoint) { draw(in: NSRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height)) }
}
