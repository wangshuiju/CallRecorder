import AppKit

/// 首次使用引导的四步。顺序就是界面上的顺序。
enum GuideStep: Int, CaseIterable {
    case microphone, systemAudio, notification, model
    var next: GuideStep? { GuideStep(rawValue: rawValue + 1) }
    static let switches: [GuideStep] = [.microphone, .systemAudio, .notification]
}

enum GuideStatus: Equatable {
    case checking                              // 正在检测
    case off                                   // 没通过，系统还能弹窗询问（模型：还没下载）
    case denied                                // 被拒绝过，系统不会再问，只能去系统设置打开
    case passed
    // 下面几种只用于模型
    case downloading(got: Int64, total: Int64)
    case verifying                             // 正在检查文件
    case configuring                           // 正在配置
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .downloading, .verifying, .configuring: return true
        default: return false
        }
    }
}

/// 界面要画的全部内容
struct GuideState: Equatable {
    var status = [GuideStatus](repeating: .checking, count: GuideStep.allCases.count)
    var current: GuideStep? = .microphone      // nil = 最后一页
    var started = false                        // 用户点过任何一个按钮。没点过时海豚先打招呼
    var checkedInVain: GuideStep?              // 刚点了「检查是否通过」但没通过的那一步

    subscript(_ s: GuideStep) -> GuideStatus {
        get { status[s.rawValue] }
        set { status[s.rawValue] = newValue }
    }
    var missing: [GuideStep] { GuideStep.allCases.filter { self[$0] != .passed } }
    var isChecking: Bool { status.contains(.checking) }
}

/// 引导窗口要做的事由它去办：正式版是 LiveGuide，tests/GuideDemo 接假的。
/// 所有方法都在主线程调用，回调也要回到主线程。
protocol GuideBackend: AnyObject {
    func check(_ step: GuideStep, done: @escaping (GuideStatus) -> Void)
    /// 弹出系统询问。用户一直不理时 done 可以不来
    func request(_ step: GuideStep, done: @escaping (GuideStatus) -> Void)
    func openSettings(_ step: GuideStep)
    /// 开始或重试下载；已经在下的，只接上进度。关掉窗口后也要接着下；progress 随时可能来，直到 .passed 或 .failed
    func installModel(progress: @escaping (GuideStatus) -> Void)
}

/// 首次使用引导窗口：管流程，画面在 GuideView。窗口关掉就整个释放。
final class GuideWindow: NSObject, NSWindowDelegate {
    private static var shared: GuideWindow?

    /// at：从菜单的提醒进来时，停在提醒说的那一步；那一步已经好了，就停在第一个没做完的
    static func show(_ backend: GuideBackend, at step: GuideStep? = nil) {
        if shared == nil { shared = GuideWindow(backend) }
        NSApp.activate(ignoringOtherApps: true)
        shared!.window.makeKeyAndOrderFront(nil)
        shared!.detect(at: step)
    }

    private let backend: GuideBackend
    let window: NSWindow
    private let view = GuideView()
    private(set) var state = GuideState() { didSet { if state != oldValue { view.show(state) } } }

    /// 只建窗口，不显示。平时用 show；自测直接用它
    init(_ backend: GuideBackend) {
        self.backend = backend
        window = GuideWindow.makeWindow(view)
        super.init()
        window.delegate = self
        view.onAction = { [weak self] in self?.handle($0) }
        view.show(state)
        // 从系统设置回来：自动再查一次。任何软件切到前面都查，不用等用户点回这个窗口
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(cameBack), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    static func makeWindow(_ content: NSView) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: GuideView.size), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "开始使用\(AppInfo.name)"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.contentView = content
        w.center()
        return w
    }

    // MARK: 流程

    /// 打开窗口时从头检测四步，停在第一个没通过的
    func detect(at step: GuideStep? = nil) {
        state = GuideState()
        for s in GuideStep.allCases {
            backend.check(s) { [weak self] r in
                guard let self else { return }
                var n = state
                n[s] = r
                if !n.isChecking { n.current = n.missing.first { $0 == step } ?? n.missing.first }
                state = n
                if s == .model, r.isBusy { followInstall() }   // 上次关掉窗口时还在下载
            }
        }
    }

    @objc private func cameBack() {
        guard !state.isChecking else { return }
        for s in GuideStep.switches where state[s] != .passed {
            backend.check(s) { [weak self] in self?.receive($0, for: s) }
        }
    }

    private func handle(_ a: GuideView.Action) {
        state.started = true
        state.checkedInVain = nil
        switch a {
        case .primary(let s):
            if s == .model {
                state[.model] = .downloading(got: 0, total: Model.totalSize)
                followInstall()
            } else if state[s] == .denied {
                backend.openSettings(s)
            } else {
                backend.request(s) { [weak self] in self?.receive($0, for: s) }
            }
        case .check(let s):
            state[s] = .checking
            backend.check(s) { [weak self] r in
                if r != .passed { self?.state.checkedInVain = s }
                self?.receive(r, for: s)
            }
        case .skip(let s): state.current = following(s)
        case .select(let s): state.current = s
        case .fixMissing: state.current = state.missing.first
        case .close: window.close()
        }
    }

    private func followInstall() { backend.installModel { [weak self] in self?.receive($0, for: .model) } }

    private func receive(_ r: GuideStatus, for s: GuideStep) {
        state[s] = r
        guard r == .passed, state.current == s else { return }
        // 先让用户看清打勾，再走到下一步
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, state.current == s, state[s] == .passed else { return }
            state.current = following(s)
        }
    }

    /// s 后面第一个没通过的；后面都通过了就是最后一页
    private func following(_ s: GuideStep) -> GuideStep? { state.missing.first { $0.rawValue > s.rawValue } }

    func windowWillClose(_ n: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        GuideWindow.shared = nil
        // 图片解码、画窗口用过的内存，系统的分配器会先留着。这个程序常驻，等窗口释放完就还给系统
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { malloc_zone_pressure_relief(nil, 0) }
    }
}
