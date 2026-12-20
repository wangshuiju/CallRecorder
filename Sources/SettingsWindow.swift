import AppKit

/// 菜单「设置…」：改常用设置，不用碰配置文件。
final class SettingsWindow: NSObject, NSWindowDelegate {
    private static var shared: SettingsWindow?

    /// save 返回 nil 表示已保存，否则是给用户看的失败原因
    static func show(_ config: Config, recording: Bool, save: @escaping (Config) -> String?) {
        if shared == nil { shared = SettingsWindow(config, recording, save) }
        NSApp.activate(ignoringOtherApps: true)
        shared!.window.makeKeyAndOrderFront(nil)
    }

    private let window: NSWindow
    private var config: Config
    private let save: (Config) -> String?
    private let apps: [TargetApp]
    private let appBoxes: [NSButton]
    private var folder: URL
    private let folderLabel = NSTextField(labelWithString: "")
    private let cooldown = NSTextField(string: "")
    private let minDuration = NSTextField(string: "")
    private let message = NSTextField(wrappingLabelWithString: "")

    private init(_ config: Config, _ recording: Bool, _ save: @escaping (Config) -> String?) {
        self.config = config
        self.save = save
        // 自带的三个软件，加上用户自己在配置文件里加过的
        let builtIn = Config().apps
        apps = builtIn.map { b in config.apps.first { $0.name == b.name } ?? b } + config.apps.filter { a in !builtIn.contains { $0.name == a.name } }
        appBoxes = apps.map { a in
            let b = NSButton(checkboxWithTitle: a.name, target: nil, action: nil)
            b.state = config.apps.contains { $0.name == a.name } ? .on : .off
            return b
        }
        folder = config.rootURL
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()

        showFolder()
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cooldown.stringValue = Self.text(config.cooldownSeconds)
        minDuration.stringValue = Self.text(config.minDurationSeconds)
        cooldown.setAccessibilityLabel("挂断后等待秒数")
        minDuration.setAccessibilityLabel("自动删除秒数")
        message.textColor = .secondaryLabelColor
        message.stringValue = recording ? "正在录音：改动从下一通开始生效。" : ""

        let appRow = NSStackView(views: appBoxes)
        appRow.orientation = .vertical
        appRow.alignment = .leading
        appRow.spacing = 6
        let grid = NSGridView(views: [
            [label("自动录音的软件"), appRow],
            [label("录音保存到"), row([folderLabel, button("选择…", #selector(chooseFolder))])],
            [NSGridCell.emptyContentView, hint("只影响以后的录音，已有的录音不会移动。")],
            [label("挂断后等待"), row([field(cooldown), NSTextField(labelWithString: "秒，再结束录音")])],
            [NSGridCell.emptyContentView, hint("通话中途断开又接上，没超过这个时间，就还是同一个录音。")],
            [label("自动删除短于"), row([field(minDuration), NSTextField(labelWithString: "秒的录音")])],
            [NSGridCell.emptyContentView, hint("发语音消息、测试麦克风也会触发录音，太短的不保留。填 0 表示全部保留。")],
            [label("遇到问题时"), button("打开日志", #selector(openLog))],
            [label("关于"), row([NSTextField(labelWithString: AppInfo.display), button("版权和开源声明", #selector(showCredits))])],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.columnSpacing = 12
        for i in [1, 3, 5, 7, 8] { grid.row(at: i).topPadding = 10 }

        let ok = button("保存", #selector(saveClicked)); ok.keyEquivalent = "\r"
        let cancel = button("取消", #selector(cancelClicked)); cancel.keyEquivalent = "\u{1b}"
        let gap = NSView(); gap.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bottom = row([message, gap, cancel, ok])
        let all = NSStackView(views: [grid, bottom])
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 20
        all.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 20, right: 24)
        all.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            all.widthAnchor.constraint(equalToConstant: 520),
            bottom.widthAnchor.constraint(equalToConstant: 472),
            folderLabel.widthAnchor.constraint(equalToConstant: 250),
            message.widthAnchor.constraint(lessThanOrEqualToConstant: 310),
        ])
        window.title = "\(AppInfo.name)设置"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = all
        window.setContentSize(all.fittingSize)
        window.center()
    }

    // MARK: 操作

    @objc private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "存到这里"
        p.directoryURL = folder
        p.beginSheetModal(for: window) { [self] r in
            if r == .OK, let u = p.url { folder = u; showFolder() }
        }
    }

    @objc private func showCredits() { Credits.show() }
    @objc private func openLog() { NSWorkspace.shared.open(Log.url) }
    @objc private func cancelClicked() { window.close() }

    @objc private func saveClicked() {
        var c = config
        c.apps = zip(apps, appBoxes).filter { $0.1.state == .on }.map { $0.0 }
        guard !c.apps.isEmpty else { return complain("至少勾选一个软件，否则不会自动录音。") }
        guard let wait = Self.number(cooldown, 5...600) else { return complain("「挂断后等待」请填 5 到 600 的整数。", cooldown) }
        guard let min = Self.number(minDuration, 0...600) else { return complain("「自动删除短于」请填 0 到 600 的整数。", minDuration) }
        c.cooldownSeconds = wait
        c.minDurationSeconds = min
        if folder != config.rootURL {
            guard FileManager.default.isWritableFile(atPath: folder.path) else { return complain("这个文件夹不能写入，请换一个。") }
            c.outputRoot = (folder.path as NSString).abbreviatingWithTildeInPath
        }
        if let problem = save(c) { return complain(problem) }
        window.close()
    }

    private func complain(_ text: String, _ field: NSTextField? = nil) {
        message.textColor = .systemRed
        message.stringValue = text
        if let field { window.makeFirstResponder(field) }
        NSSound.beep()
    }

    func windowWillClose(_ n: Notification) { SettingsWindow.shared = nil }

    // MARK: 小零件

    private func showFolder() {
        folderLabel.stringValue = (folder.path as NSString).abbreviatingWithTildeInPath
        folderLabel.toolTip = folder.path
    }
    private static func text(_ v: Double) -> String { String(Int(v.rounded())) }
    private static func number(_ f: NSTextField, _ range: ClosedRange<Int>) -> Double? {
        guard let n = Int(f.stringValue.trimmingCharacters(in: .whitespaces)), range.contains(n) else { return nil }
        return Double(n)
    }
    private func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s + "：") }
    private func hint(_ s: String) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: s)
        t.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        t.textColor = .secondaryLabelColor
        t.preferredMaxLayoutWidth = 340
        return t
    }
    private func field(_ f: NSTextField) -> NSTextField {
        f.alignment = .right
        f.widthAnchor.constraint(equalToConstant: 56).isActive = true
        return f
    }
    private func button(_ t: String, _ a: Selector) -> NSButton { NSButton(title: t, target: self, action: a) }
    private func row(_ v: [NSView]) -> NSStackView {
        let s = NSStackView(views: v)
        s.spacing = 8
        s.alignment = .firstBaseline
        return s
    }
}
