import AppKit

// 引导窗口的演示程序：真实的窗口代码，接假的权限和假的下载。不弹系统询问，不联网，不写配置。
//   GuideDemo                      打开窗口，可以点一遍（「请求权限」第一次当作没点允许，第二次通过）
//   GuideDemo --shots <目录>       在屏幕外逐个状态截图，不抢焦点
//       加 --dark 是深色；加 --slow-motion 是强制放动画并放慢 10 倍，用来检查动画
//   GuideDemo --flow               流程自测：窗口不显示，真点按钮走一遍，逐步核对
// 用 tests/guide-demo.sh 编译和运行。

final class FakeBackend: GuideBackend {
    private var asked: [GuideStep: Int] = [:]
    private var on: Set<GuideStep> = []

    func check(_ s: GuideStep, done: @escaping (GuideStatus) -> Void) {
        let r: GuideStatus = on.contains(s) ? .passed : .off
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { done(r) }
    }
    func request(_ s: GuideStep, done: @escaping (GuideStatus) -> Void) {
        asked[s, default: 0] += 1
        if asked[s]! >= 2 || s == .microphone { on.insert(s) }
        let r: GuideStatus = on.contains(s) ? .passed : .off
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { done(r) }
    }
    func openSettings(_ s: GuideStep) { on.insert(s) }

    func installModel(progress: @escaping (GuideStatus) -> Void) {
        let total = Model.totalSize
        var got: Int64 = 0
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { t in
            got += total / 60
            if got < total { return progress(.downloading(got: got, total: total)) }
            t.invalidate()
            progress(.verifying)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { progress(.configuring) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.on.insert(.model); progress(.passed) }
        }
    }
}

// MARK: 截图

/// 允许放到屏幕外面的窗口
final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r }
}

let P = GuideStatus.passed, O = GuideStatus.off
func state(_ status: [GuideStatus], _ current: GuideStep?, started: Bool = true, inVain: GuideStep? = nil) -> GuideState {
    GuideState(status: status, current: current, started: started, checkedInVain: inVain)
}
let mb = { (n: Int64) in GuideStatus.downloading(got: n * 1_000_000, total: Model.totalSize) }
let shots: [(String, GuideState)] = [
    ("01_正在检测", GuideState()),
    ("02_首次打开_全没通过", state([O, O, O, O], .microphone, started: false)),
    ("03_麦克风_检查没通过", state([O, O, O, O], .microphone, inVain: .microphone)),
    ("04_麦克风_被拒绝", state([.denied, O, O, O], .microphone)),
    ("05_麦克风_通过", state([P, O, O, O], .microphone)),
    ("06_系统音频_没通过", state([P, O, O, O], .systemAudio)),
    ("07_系统音频_被拒绝", state([P, .denied, O, O], .systemAudio)),
    ("08_系统音频_通过", state([P, P, O, O], .systemAudio)),
    ("09_通知_没通过", state([P, P, O, O], .notification)),
    ("10_通知_被拒绝", state([P, P, .denied, O], .notification)),
    ("11_通知_通过", state([P, P, P, O], .notification)),
    ("12_模型_还没下载", state([P, P, P, O], .model)),
    ("13_模型_下载中", state([P, P, P, mb(108)], .model)),
    ("14_模型_检查文件", state([P, P, P, .verifying], .model)),
    ("15_模型_配置", state([P, P, P, .configuring], .model)),
    ("16_模型_下载失败", state([P, P, P, .failed("网络不通")], .model)),
    ("17_模型_已装好", state([P, P, P, P], .model)),
    ("18_全部完成", state([P, P, P, P], nil)),
    ("19_跳过了几步", state([P, P, .off, .off], nil)),
    ("19b_跳过了录音开关", state([P, .off, P, P], nil)),
    ("20_老用户升级_只差通知和模型", state([P, P, O, O], .notification, started: false)),
]

func shoot(_ view: NSView, _ dark: Bool, _ file: URL) {
    let w = OffscreenWindow(contentRect: NSRect(origin: .zero, size: GuideView.size), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    w.titlebarAppearsTransparent = true
    w.titleVisibility = .hidden
    w.isReleasedWhenClosed = false
    w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    w.contentView = view
    w.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    w.orderBack(nil)
    w.layoutIfNeeded()
    RunLoop.main.run(until: Date() + 0.1)
    snapshot(view, file)
    w.close()
}

/// 进程内渲染整个窗口（含标题栏），不用系统截屏，所以不需要屏幕录制权限
func snapshot(_ view: NSView, _ file: URL) {
    let frame = view.superview!
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(frame.bounds.width) * 2, pixelsHigh: Int(frame.bounds.height) * 2, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = frame.bounds.size
    frame.cacheDisplay(in: frame.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: file)
}

// MARK: 流程自测

func flowTest() {
    let g = GuideWindow(FakeBackend())
    func buttons(_ v: NSView) -> [GuideButton] { (v as? GuideButton).map { [$0] } ?? v.subviews.flatMap(buttons) }
    func click(_ title: String) {
        g.window.layoutIfNeeded()   // 窗口没显示，系统不会自己布局；刚取消隐藏的按钮要布局后才放回
        let hit = buttons(g.window.contentView!).filter { $0.title == title && !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled }
        guard hit.count == 1 else { print("✗ 「\(title)」能点的按钮有 \(hit.count) 个，应为 1 个"); buttons(g.window.contentView!).forEach { print("  ", $0.title, "hidden=\($0.isHiddenOrHasHiddenAncestor)", "enabled=\($0.isEnabled)") }; exit(1) }
        hit[0].performClick(nil)
    }
    func expect(_ what: String, within sec: Double = 3, _ ok: () -> Bool) {
        let end = Date() + sec
        while !ok(), Date() < end { RunLoop.main.run(until: Date() + 0.02) }
        print((ok() ? "✓ " : "✗ ") + what)
        if !ok() { print(g.state); exit(1) }
    }
    g.detect()
    expect("打开后四步都在检测") { g.state.status == [.checking, .checking, .checking, .checking] }
    expect("检测完停在第一步，四步都没通过") { g.state.status == [.off, .off, .off, .off] && g.state.current == .microphone }
    click("检查是否通过")
    expect("没通过：留在这一步，给出提示") { g.state.checkedInVain == .microphone && g.state.current == .microphone }
    click("请求权限")
    expect("麦克风打勾") { g.state[.microphone] == .passed && g.state.current == .microphone }
    expect("自动走到系统音频录制") { g.state.current == .systemAudio }
    click("先跳过")
    expect("跳过后到通知") { g.state.current == .notification }
    click("请求权限")
    RunLoop.main.run(until: Date() + 0.8)
    expect("没点允许：还在通知") { g.state.current == .notification && g.state[.notification] == .off }
    click("请求权限")
    expect("第二次通过，走到下载模型") { g.state.current == .model }
    click("下载模型")
    expect("下载中") { if case .downloading(let n, _) = g.state[.model] { return n > 0 }; return false }
    g.window.layoutIfNeeded()
    snapshot(g.window.contentView!, URL(fileURLWithPath: "build/流程_下载中.png"))
    expect("检查文件", within: 10) { g.state[.model] == .verifying }
    expect("配置") { g.state[.model] == .configuring }
    expect("装好后到最后一页，还差系统音频录制") { g.state.current == nil && g.state.missing == [.systemAudio] }
    click("补上没做完的")
    expect("回到系统音频录制") { g.state.current == .systemAudio }
    click("请求权限")
    RunLoop.main.run(until: Date() + 0.8)
    click("请求权限")
    expect("四步都齐，显示都准备好了") { g.state.current == nil && g.state.missing.isEmpty }
    g.window.layoutIfNeeded()
    snapshot(g.window.contentView!, URL(fileURLWithPath: "build/流程_完成.png"))
    print("流程自测通过")
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if let i = CommandLine.arguments.firstIndex(of: "--shots") {
    let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    let only = CommandLine.arguments.count > i + 2 ? CommandLine.arguments[i + 2] : ""
    DispatchQueue.main.async {
        for dark in [false, true] {
            let sub = dir.appendingPathComponent(dark ? "深色" : "浅色")
            try! FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            for (name, s) in shots where name.hasPrefix(only) {
                let v = GuideView()
                v.show(s)
                shoot(v, dark, sub.appendingPathComponent(name + ".png"))
            }
        }
        exit(0)
    }
} else if CommandLine.arguments.contains("--flow") {
    // 用定时器，不用主队列：主队列的任务没结束时，里面再等的回调轮不到执行
    Timer.scheduledTimer(withTimeInterval: 0, repeats: false) { _ in flowTest() }
} else {
    let backend = FakeBackend()
    if CommandLine.arguments.contains("--dark") { app.appearance = NSAppearance(named: .darkAqua) }
    let slow = CommandLine.arguments.contains("--slow-motion")
    if slow { GuideView.animates = true }
    DispatchQueue.main.async {
        GuideWindow.show(backend)
        if slow { app.windows.first { $0.contentView is GuideView }?.contentView?.layer?.speed = 0.1 }
    }
    NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in exit(0) }
}
app.run()
