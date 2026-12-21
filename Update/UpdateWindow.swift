import AppKit

/// 更新用的小窗口：同一个窗口随进度换内容。关掉后释放。
final class UpdateWindow {
    enum Progress { case none, unknown, fraction(Double) }
    struct Page {
        var title: String
        var detail = ""
        var notes: String?
        var link: (String, () -> Void)?
        var progress = Progress.none
        var buttons: [(String, () -> Void)] = []   // 第一个是主按钮，排在最右
    }

    private static let textWidth: CGFloat = 340
    private static let margin: CGFloat = 24   // 内容到窗口四边的留白
    private var window: NSWindow?
    private var bar: NSProgressIndicator?
    private var detail: NSTextField?
    private var actions: [() -> Void] = []

    /// activate = false：放到最前面，但不抢走用户正在打字的窗口
    func show(_ p: Page, activate: Bool = true) {
        let w = window ?? makeWindow()
        actions = []
        bar = nil
        let content = build(p)
        let first = window == nil, top = w.frame.maxY
        w.contentView = content
        w.setContentSize(content.fittingSize)
        if first { w.center() } else { w.setFrameOrigin(NSPoint(x: w.frame.minX, y: top - w.frame.height)) }   // 换内容时上边不动
        window = w
        if activate { NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil) } else { w.orderFrontRegardless() }
    }

    func setProgress(_ p: Progress, _ text: String? = nil) {
        if let bar { Self.apply(p, to: bar) }
        if let text { detail?.stringValue = text }
    }

    func focus() {
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.orderOut(nil)
        window = nil; bar = nil; detail = nil; actions = []
    }

    private func makeWindow() -> NSWindow {
        let w = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "\(AppInfo.name)更新"
        w.isReleasedWhenClosed = false
        w.level = .floating   // 程序没有程序坞图标，被别的窗口盖住就找不回来了
        return w
    }

    private func build(_ p: Page) -> NSView {
        let title = NSTextField(wrappingLabelWithString: p.title)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        var rows: [NSView] = [title]
        if !p.detail.isEmpty {
            let d = NSTextField(wrappingLabelWithString: p.detail)
            d.textColor = .secondaryLabelColor
            detail = d
            rows.append(d)
        }
        if let notes = p.notes, !notes.isEmpty { rows.append(notesView(notes)) }
        if let (text, action) = p.link {
            let b = NSButton(title: text, target: self, action: #selector(click))
            b.isBordered = false
            b.attributedTitle = NSAttributedString(string: text, attributes: [.foregroundColor: NSColor.linkColor, .font: NSFont.systemFont(ofSize: 13)])
            b.tag = add(action)
            rows.append(b)
        }
        if case .none = p.progress {} else {
            let b = NSProgressIndicator()
            b.style = .bar
            Self.apply(p.progress, to: b)
            bar = b
            rows.append(b)
        }
        if !p.buttons.isEmpty {
            let buttons = p.buttons.enumerated().map { i, b in
                let n = NSButton(title: b.0, target: self, action: #selector(click))
                n.tag = add(b.1)
                if i == 0, case .none = p.progress { n.keyEquivalent = "\r" }   // 进行中的「取消」不响应回车，免得误按
                return n
            }
            let row = NSStackView(views: [NSView()] + buttons.reversed())
            row.spacing = 10
            rows.append(row)
        }
        let column = NSStackView(views: rows)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 10
        if !p.buttons.isEmpty, rows.count >= 2 { column.setCustomSpacing(18, after: rows[rows.count - 2]) }   // 按钮和上面的内容拉开一点
        for r in rows where !(r is NSButton) { r.widthAnchor.constraint(equalToConstant: Self.textWidth).isActive = true }

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 64).isActive = true
        // 用约束把四周留白写死。不用 NSStackView.edgeInsets：图标和文字顶对齐时，底部留白不算进高度，按钮会贴着窗口底边
        let all = NSView()
        for v in [icon, column] { v.translatesAutoresizingMaskIntoConstraints = false; all.addSubview(v) }
        let m = Self.margin
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: all.leadingAnchor, constant: m),
            icon.topAnchor.constraint(equalTo: all.topAnchor, constant: m),
            column.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 18),
            column.topAnchor.constraint(equalTo: all.topAnchor, constant: m),
            column.trailingAnchor.constraint(equalTo: all.trailingAnchor, constant: -m),
            column.bottomAnchor.constraint(equalTo: all.bottomAnchor, constant: -m),
            icon.bottomAnchor.constraint(lessThanOrEqualTo: all.bottomAnchor, constant: -m),
        ])
        return all
    }

    /// 更新内容：短的全部显示，长的可以滚动
    private func notesView(_ s: String) -> NSView {
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: Self.textWidth, height: 0))
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 6, height: 8)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        text.textStorage?.setAttributedString(NSAttributedString(string: s, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor, .paragraphStyle: style]))
        text.sizeToFit()
        let scroll = NSScrollView()
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 8
        scroll.backgroundColor = .quaternarySystemFill
        scroll.heightAnchor.constraint(equalToConstant: min(180, max(44, text.frame.height))).isActive = true
        return scroll
    }

    private static func apply(_ p: Progress, to b: NSProgressIndicator) {
        if case .fraction(let f) = p {
            b.isIndeterminate = false
            b.maxValue = 1
            b.doubleValue = f
        } else {
            b.isIndeterminate = true
            b.startAnimation(nil)
        }
    }

    private func add(_ a: @escaping () -> Void) -> Int { actions.append(a); return actions.count - 1 }
    @objc private func click(_ b: NSButton) { if actions.indices.contains(b.tag) { actions[b.tag]() } }
}
