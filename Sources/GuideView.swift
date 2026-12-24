import AppKit

/// 引导窗口的画面：左边海豚说话，右边四步流程。只管画和转发点击，流程在 GuideWindow。
final class GuideView: NSView {
    enum Action { case primary(GuideStep), check(GuideStep), skip(GuideStep), select(GuideStep), fixMissing, close }

    /// 系统开了「减弱动态效果」就不放动画。演示程序会改它
    static var animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    static let size = NSSize(width: 940, height: 690)
    var onAction: (Action) -> Void = { _ in }

    private let dolphin = DolphinPanel()
    private var rows: [StepRow] = []
    private let steps = NSView()
    private let finish = FinishPage()
    private var last: GuideState?

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        rows = GuideStep.allCases.map { s in StepRow(s) { [weak self] in self?.onAction($0) } }
        finish.onAction = { [weak self] in self?.onAction($0) }

        let head = NSStackView(.vertical, 8, [
            guideLabel("初始化设置", 26, .bold),
            guideLabel("以后打微信电话、开在线会议会自动录音，挂断后转成文字。", 15, .regular, GuideColor.soft),
        ])
        let list = NSStackView(.vertical, 0, rows)
        let lock = NSImageView(image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)!)
        lock.contentTintColor = GuideColor.soft
        let privacy = NSStackView(.horizontal, 6, [lock, guideLabel("录音和逐字稿仅保存在本机，不会上传。", 13, .regular, GuideColor.soft, wraps: false)])

        for v in [dolphin, steps, finish, privacy] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        for v in [head, list] { v.translatesAutoresizingMaskIntoConstraints = false; steps.addSubview(v) }
        var c = rows.map { $0.widthAnchor.constraint(equalTo: list.widthAnchor) }
        for v in [steps, finish] {
            c += [v.leadingAnchor.constraint(equalTo: dolphin.trailingAnchor, constant: 36), v.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -36),
                  v.topAnchor.constraint(equalTo: topAnchor, constant: 40), v.bottomAnchor.constraint(equalTo: privacy.topAnchor, constant: -12)]
        }
        c += [
            widthAnchor.constraint(equalToConstant: Self.size.width), heightAnchor.constraint(equalToConstant: Self.size.height),
            dolphin.leadingAnchor.constraint(equalTo: leadingAnchor), dolphin.topAnchor.constraint(equalTo: topAnchor),
            dolphin.bottomAnchor.constraint(equalTo: bottomAnchor), dolphin.widthAnchor.constraint(equalToConstant: 320),
            head.topAnchor.constraint(equalTo: steps.topAnchor), head.leadingAnchor.constraint(equalTo: steps.leadingAnchor), head.trailingAnchor.constraint(equalTo: steps.trailingAnchor),
            list.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 18), list.leadingAnchor.constraint(equalTo: steps.leadingAnchor), list.trailingAnchor.constraint(equalTo: steps.trailingAnchor),
            privacy.leadingAnchor.constraint(equalTo: steps.leadingAnchor), privacy.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -22),
        ]
        NSLayoutConstraint.activate(c)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ r: NSRect) { GuideColor.page.setFill(); bounds.fill() }

    /// 菜单栏程序没有主菜单，⌘W 要自己接
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, e.charactersIgnoringModifiers == "w" { onAction(.close); return true }
        return super.performKeyEquivalent(with: e)
    }

    func show(_ s: GuideState) {
        defer { last = s }
        // 只是下载数字变了：原地更新，不做过渡动画
        if let last, case .downloading = last[.model], case .downloading = s[.model], last.current == s.current {
            return rows[GuideStep.model.rawValue].show(s)
        }
        if last != nil, Self.animates {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.22
            layer?.add(fade, forKey: "fade")
        }
        steps.isHidden = s.current == nil
        finish.isHidden = s.current != nil
        if s.current == nil { finish.show(s) } else { rows.forEach { $0.show(s) } }
        let d = s.dolphin
        dolphin.show(d.pose, d.says)
    }
}

/// 流程里的一步：左边序号和连线，右边说明和状态。正在做的那步展开成卡片，带按钮
private final class StepRow: NSView {
    private let step: GuideStep
    private let onAction: (GuideView.Action) -> Void
    private let badge = GuideBadge()
    private let why: NSTextField
    private let tip = guideLabel("", 15, .medium)
    private let progress = GuideProgress()
    private var primary: GuideButton!
    private var check: GuideButton!
    private var skip: GuideButton!
    private var background: GuideButton!
    private let buttons: NSStackView
    private var active = false
    private var status = GuideStatus.checking
    private var previousPassed = false

    init(_ step: GuideStep, _ onAction: @escaping (GuideView.Action) -> Void) {
        self.step = step
        self.onAction = onAction
        why = guideLabel(step.why, 15, .regular, GuideColor.soft)
        buttons = NSStackView(.horizontal, 10, [])
        super.init(frame: .zero)
        primary = GuideButton("", .primary) { onAction(.primary(step)) }
        check = GuideButton("检查是否通过", .secondary) { onAction(.check(step)) }
        skip = GuideButton("暂时跳过", .quiet) { onAction(.skip(step)) }
        background = GuideButton("关闭窗口，在后台下载", .secondary) { onAction(.close) }
        for b in [primary!, check!, background!, skip!] { buttons.addArrangedSubview(b) }

        let title = guideLabel(step.title, 18, .semibold, wraps: false)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let head = NSStackView(.horizontal, 12, [title, badge])
        head.distribution = .fill          // 标题占满，状态靠右对齐成一列
        let body = NSStackView(.vertical, 6, [head, why, tip, progress, buttons])
        body.setCustomSpacing(12, after: why)
        body.setCustomSpacing(14, after: tip)
        body.setCustomSpacing(14, after: progress)
        body.translatesAutoresizingMaskIntoConstraints = false
        addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 68), body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            body.topAnchor.constraint(equalTo: topAnchor, constant: 20), body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),
        ] + [head, why, tip, progress].map { $0.widthAnchor.constraint(equalTo: body.widthAnchor) })
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ s: GuideState) {
        status = s[step]
        previousPassed = step.rawValue > 0 && s.status[step.rawValue - 1] == .passed
        active = s.current == step && !(s.isChecking && !s.started)   // 刚打开、还在检测时不展开
        badge.show(step, status)
        let t = active ? step.tip(status, checkedInVain: s.checkedInVain == step) : nil
        tip.isHidden = t == nil
        tip.stringValue = t ?? ""
        let failed: Bool
        if case .failed = status { failed = true } else { failed = false }
        tip.textColor = failed || s.checkedInVain == step ? GuideColor.wrong : GuideColor.text
        let busy = status.isBusy
        progress.isHidden = !(active && (busy || status == .passed && step == .model && s.started))
        if !progress.isHidden { progress.show(status) }
        buttons.isHidden = !active || status == .passed
        primary.title = step != .model ? (status == .denied ? "打开系统设置" : "请求权限") : failed ? "重试" : "下载模型"
        primary.isHidden = busy
        primary.isEnabled = status != .checking
        primary.keyEquivalent = buttons.isHidden || busy ? "" : "\r"     // 回车只给正在做的那步
        check.isHidden = step == .model
        check.isEnabled = status != .checking
        background.isHidden = !busy
        skip.isHidden = busy
        setAccessibilityLabel("第 \(step.rawValue + 1) 步，\(step.title)，\(step.badge(status))")
        needsDisplay = true
    }

    override func draw(_ r: NSRect) {
        if active {
            let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 16, yRadius: 16)
            GuideColor.card.setFill(); p.fill()
            GuideColor.cardEdge.setStroke(); p.lineWidth = 2; p.stroke()
        }
        // 连线和序号
        let c = NSPoint(x: 34, y: bounds.maxY - 37)
        (status == .passed ? GuideColor.passed : GuideColor.line).setFill()
        if step.next != nil { NSRect(x: c.x - 1.5, y: 0, width: 3, height: c.y).fill() }
        if step.rawValue > 0 { (previousPassed ? GuideColor.passed : GuideColor.line).setFill(); NSRect(x: c.x - 1.5, y: c.y, width: 3, height: bounds.maxY - c.y).fill() }
        let dot = NSBezierPath(ovalIn: NSRect(x: c.x - 17, y: c.y - 17, width: 34, height: 34))
        let ink: NSColor
        if active { GuideColor.fill.setFill(); dot.fill(); ink = .white }
        else {
            GuideColor.page.setFill(); dot.fill()
            ink = status == .passed ? GuideColor.passed : GuideColor.soft
            (status == .passed ? GuideColor.passed : GuideColor.line).setStroke(); dot.lineWidth = 2.5; dot.stroke()
        }
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 16, weight: .bold), .foregroundColor: ink]
        let n = "\(step.rawValue + 1)" as NSString
        let z = n.size(withAttributes: a)
        n.draw(at: NSPoint(x: c.x - z.width / 2, y: c.y - z.height / 2), withAttributes: a)
    }

    // 点没做完的那步，直接去做它
    private var selectable: Bool { !active && status != .passed && status != .checking }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { if selectable { onAction(.select(step)) } }
    override func accessibilityPerformPress() -> Bool {
        guard selectable else { return false }
        onAction(.select(step))
        return true
    }
}

/// 最后一页。全部做完和跳过了几步，用同一页
private final class FinishPage: NSView {
    var onAction: (GuideView.Action) -> Void = { _ in }
    private let title = guideLabel("", 30, .bold)
    private let text = guideLabel("", 15, .regular, GuideColor.soft)
    private let badges = GuideStep.allCases.map { _ in GuideBadge() }
    private var fix: GuideButton!

    override init(frame: NSRect) {
        super.init(frame: frame)
        fix = GuideButton("继续设置", .secondary) { [weak self] in self?.onAction(.fixMissing) }
        let start = GuideButton("开始使用", .primary) { [weak self] in self?.onAction(.close) }
        let list = NSStackView(.vertical, 14, zip(GuideStep.allCases, badges).map { s, b in
            let name = guideLabel(s.shortTitle, 15, .medium, wraps: false)
            name.widthAnchor.constraint(equalToConstant: 190).isActive = true
            return NSStackView(.horizontal, 12, [name, b])
        })
        let hint = guideLabel("本软件没有主窗口，图标位于屏幕右上角的菜单栏。如果看不到图标，可能是菜单栏图标过多，请退出部分菜单栏程序后再查看。", 14, .regular, GuideColor.soft)
        let bar = GuideMenuBar()
        let all = NSStackView(.vertical, 12, [title, text, list, bar, hint, NSStackView(.horizontal, 10, [start, fix])])
        all.setCustomSpacing(26, after: text)
        all.setCustomSpacing(30, after: list)
        all.setCustomSpacing(16, after: bar)
        all.setCustomSpacing(28, after: hint)
        all.translatesAutoresizingMaskIntoConstraints = false
        addSubview(all)
        NSLayoutConstraint.activate([
            all.leadingAnchor.constraint(equalTo: leadingAnchor), all.trailingAnchor.constraint(equalTo: trailingAnchor), all.topAnchor.constraint(equalTo: topAnchor, constant: 10),
        ] + [title, text, hint].map { $0.widthAnchor.constraint(equalTo: all.widthAnchor) })
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ s: GuideState) {
        let done = s.missing.isEmpty
        title.stringValue = done ? "设置完成" : s.missing.contains(.microphone) || s.missing.contains(.systemAudio) ? "部分权限未打开" : "可以开始使用"
        text.stringValue = done ? "通话或会议结束后，将自动生成逐字稿。当面交谈时，可点击菜单中的「录音笔」开始录音。"
            : "未完成的设置：\(s.missing.map { $0.shortTitle }.joined(separator: "、"))。你可以现在继续，也可以稍后完成。"
        fix.isHidden = done
        for (step, b) in zip(GuideStep.allCases, badges) { b.show(step, s[step]) }
    }
}

/// 左边：海豚和它说的话。背景用 App 图标里的图形：声波变成文字行
final class DolphinPanel: NSView {
    private let picture = NSImageView()
    private let words = guideLabel("", 17, .semibold)
    private var pose: DolphinPose?

    init() {
        super.init(frame: .zero)
        words.alignment = .center
        picture.wantsLayer = true
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.setAccessibilityLabel("小海豚小望")
        let name = guideLabel(AppInfo.name, 20, .bold, wraps: false)
        let line = guideLabel("打完电话，逐字稿就来了", 14, .regular, GuideColor.soft, wraps: false)
        for v in [picture, words, name, line] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            words.centerXAnchor.constraint(equalTo: centerXAnchor), words.centerYAnchor.constraint(equalTo: topAnchor, constant: 122),
            words.widthAnchor.constraint(lessThanOrEqualToConstant: 250),
            picture.centerXAnchor.constraint(equalTo: centerXAnchor), picture.topAnchor.constraint(equalTo: topAnchor, constant: 196),
            picture.widthAnchor.constraint(equalToConstant: 300), picture.heightAnchor.constraint(equalToConstant: 300),
            name.centerXAnchor.constraint(equalTo: centerXAnchor), name.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 44),
            line.centerXAnchor.constraint(equalTo: centerXAnchor), line.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 6),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ p: DolphinPose, _ says: String) {
        words.stringValue = says
        needsLayout = true
        needsDisplay = true
        guard p != pose else { return }
        // 用 contentsOf 读，不用 NSImage(named:)：后者会一直缓存，窗口关了也不释放
        picture.image = Bundle.main.url(forResource: "dolphin-\(p.rawValue)", withExtension: "webp", subdirectory: "guide").flatMap(NSImage.init(contentsOf:))
        if pose != nil, GuideView.animates {
            let hop = CASpringAnimation(keyPath: "transform.translation.y")
            hop.fromValue = -10
            hop.toValue = 0
            hop.damping = 11
            hop.duration = hop.settlingDuration
            picture.layer?.add(hop, forKey: "hop")
        }
        pose = p
    }

    override func layout() { super.layout(); needsDisplay = true }

    override func draw(_ r: NSRect) {
        NSGradient(starting: GuideColor.sky, ending: GuideColor.sea)!.draw(in: bounds, angle: -90)
        // 声波和文字行
        GuideColor.wave.withAlphaComponent(0.30).setFill()
        let mid = bounds.maxY - 350
        for (i, h) in [70, 150, 260, 190, 110].enumerated() { pill(NSRect(x: 18 + CGFloat(i) * 30, y: mid - CGFloat(h) / 2, width: 14, height: CGFloat(h))) }
        for (i, w) in [96, 128, 78].enumerated() { pill(NSRect(x: 176, y: mid + 44 - CGFloat(i) * 52, width: CGFloat(w), height: 14)) }
        // 气泡
        let box = words.frame.insetBy(dx: -22, dy: -16)
        GuideColor.bubble.setFill()
        NSBezierPath(roundedRect: box, xRadius: 18, yRadius: 18).fill()
        let tail = NSBezierPath()
        tail.move(to: NSPoint(x: box.midX - 14, y: box.minY + 1)); tail.line(to: NSPoint(x: box.midX + 12, y: box.minY + 1)); tail.line(to: NSPoint(x: box.midX - 6, y: box.minY - 14))
        tail.close()
        tail.fill()
    }
    private func pill(_ r: NSRect) { NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill() }
}
