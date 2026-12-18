import AppKit
import CoreAudio

/// 菜单栏状态与入口。菜单内容在打开时才生成，平时不跑任何定时器。
final class StatusBar: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let controller: Controller
    private var config: Config
    private var state = UIState()
    private var checking = false          // 正在检查自动转写的条件

    init(controller: Controller, config: Config) {
        self.controller = controller
        self.config = config
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        render()
    }

    func update(_ s: UIState) { state = s; render() }

    /// 图标所在位置，写进日志：远程排查「图标没出现」（被刘海或别的图标挤掉）时用
    var placement: String {
        guard let w = item.button?.window else { return "还没有窗口" }
        return "位置 x=\(Int(w.frame.minX)) 宽=\(Int(w.frame.width))，屏幕宽=\(Int(w.screen?.frame.width ?? 0))"
    }

    private func render() {
        guard let b = item.button else { return }
        let (kind, tip): (StatusIcon.Kind, String)
        if let app = state.recordingApp {
            (kind, tip) = (.recording, "正在录音：\(app)")
        } else if let w = state.warning {
            (kind, tip) = (.warning, "\(AppInfo.name)：\(w)")
        } else {
            (kind, tip) = (.listening, "\(AppInfo.name)：监听中")
        }
        let img = StatusIcon.image(kind)
        img.accessibilityDescription = tip
        b.image = img
        b.toolTip = tip
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        @discardableResult
        func add(_ title: String, _ action: Selector? = nil, to m: NSMenu? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.isEnabled = action != nil
            (m ?? menu).addItem(i)
            return i
        }
        if let app = state.recordingApp, let since = state.recordingSince {
            let sec = Int(Date().timeIntervalSince(since))
            add(String(format: "● 正在录音：%@  %d:%02d", app, sec / 60, sec % 60))
            add("停止本次录音", #selector(stopCurrent))
        } else {
            add("监听中：\(config.apps.map { $0.name }.joined(separator: "、"))")
        }
        if let w = state.warning { add("⚠️ " + w) }
        // 上一个录音：点它直接打开那一次的结果文件夹
        if let f = state.lastFile { add("上一个：" + f, state.lastDir == nil ? nil : #selector(openLast)) }
        if config.autoTranscribeSince != nil { transcribeStatus().forEach { add($0.0, $0.1) } }
        menu.addItem(.separator())
        add("查看结果文件夹", #selector(openRoot))
        let text = NSMenu()
        add("手工转写（阿里通义听悟）", #selector(openManualTranscribe), to: text)
        add("本地 AI 转写", #selector(localAI), to: text)
        let auto = checking ? add("自动转写：正在检查…", to: text) : add("自动转写", #selector(toggleAuto), to: text)
        auto.state = config.autoTranscribeSince == nil ? .off : .on
        menu.setSubmenu(text, for: add("转写文字稿", #selector(noop)))
        menu.addItem(.separator())
        let about = NSMenu()
        add("产品介绍", #selector(openProductPage), to: about)
        add("打赏作者", #selector(donate), to: about)
        add("检查更新…", #selector(checkUpdate), to: about)
        about.addItem(.separator())
        add("设置…", #selector(openSettings), to: about)
        about.addItem(.separator())
        add(AppInfo.display, to: about)
        menu.setSubmenu(about, for: add("关于", #selector(noop)))
        menu.addItem(.separator())
        add("退出", #selector(quit))
    }

    /// 自动转写开着时要告诉用户的事。菜单打开时才读一次状态文件
    private func transcribeStatus() -> [(String, Selector?)] {
        let ts = Transcriber.loadStatus()
        if checking { return [("自动转写：正在检查…", nil)] }
        if config.egoMissing { return [("⚠️ 自动转写停了：没有安装 ego 浏览器，点这里处理", #selector(resumeAuto))] }
        if ts.needLogin { return [("⚠️ 自动转写停了：阿里通义听悟没有登录，点这里处理", #selector(resumeAuto))] }
        var rows: [(String, Selector?)] = []
        if ts.failed > 0 { rows.append(("⚠️ \(ts.failed) 个录音没转成功，点这里重试", #selector(resumeAuto))) }
        if ts.pending > 0 { rows.append(("\(ts.pending) 个录音正在等待转写", nil)) }
        return rows
    }

    /// 保存新设置并立即用上。返回 nil 表示成功，否则是给用户看的原因
    private func apply(_ c: Config) -> String? {
        do { try c.save() } catch {
            Log.error("保存设置失败：\(error)")
            return "设置没有保存成功。请检查磁盘空间和文件权限，再试一次。"
        }
        config = c
        controller.apply(c)
        return nil
    }

    @objc private func openSettings() {
        SettingsWindow.show(config, recording: state.recordingApp != nil) { [self] edited in
            var c = edited
            c.autoTranscribeSince = config.autoTranscribeSince   // 设置窗口开着时，菜单里可能改过
            let problem = apply(c)
            if problem == nil { Log.info("设置已保存：\(c.apps.map { $0.name }.joined(separator: "、"))；挂断后等 \(Int(c.cooldownSeconds))s；删除短于 \(Int(c.minDurationSeconds))s；保存到 \(c.outputRoot)") }
            return problem
        }
    }

    @objc private func stopCurrent() { controller.stopCurrent() }
    /// 打开结果根目录（所有通话按日期、时间分文件夹）
    @objc private func openRoot() {
        let url = config.rootURL
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }
    @objc private func openLast() { if let d = state.lastDir { NSWorkspace.shared.open(d) } }
    @objc private func localAI() { LocalAI.start { [self] in openRoot() } }

    // MARK: 自动转写

    /// 关 → 先检查条件，都满足才打开；开 → 直接关，正在转写的也停下
    @objc private func toggleAuto() {
        guard config.autoTranscribeSince == nil else {
            var c = config
            c.autoTranscribeSince = nil
            if let problem = apply(c) { Dialog.show("没有关掉自动转写", problem) } else { Log.info("自动转写：已关闭") }
            return
        }
        check(retry: #selector(toggleAuto), next: "点一次「自动转写」", stays: "自动转写没有开启。") { [self] in
            var c = config
            c.autoTranscribeSince = Date()
            if let problem = apply(c) { return Dialog.show("没有打开自动转写", problem) }
            Transcriber.resetProblems(c)
            Log.info("自动转写：已开启，只转写从现在开始的录音")
            Dialog.show("自动转写已开启", "从下一通开始，录完会自动上传到你自己的阿里通义听悟账号，几分钟后逐字稿出现在录音所在的文件夹。\n\n之前的录音不会上传。")
        }
    }

    /// 自动转写开着但停住了：条件恢复后，把没转成功的重来一轮
    @objc private func resumeAuto() {
        check(retry: #selector(resumeAuto), next: "点菜单里的这条提醒", stays: "录音照常保存，等待转写的录音会保留。") { [self] in
            Transcriber.retryAll(config)
            Dialog.show("自动转写已恢复", "没转成功的录音正在后台重新转写。")
        }
    }

    /// 检查条件；缺哪一项就说哪一项，并给对应的按钮。next 说明处理完点哪里，stays 说明现在是什么状态。
    private func check(retry: Selector, next: String, stays: String, then ready: @escaping () -> Void) {
        checking = true
        let config = self.config
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Transcriber.check(config)
            DispatchQueue.main.async { [self] in
                checking = false
                switch r {
                case .ready: ready()
                case .busy: Dialog.show("转写服务正在忙", "请过一会儿再点。\n\n\(stays)")
                case .problem(let e): explain(e, retry, next, stays)
                }
            }
        }
    }

    private func explain(_ e: EngineError, _ retry: Selector, _ next: String, _ stays: String) {
        func ask(_ title: String, _ text: String, _ button: String, _ action: @escaping () -> Void) {
            Dialog.show(title, "\(text)\n\n\(stays)", buttons: [button, "以后再说"]) { if $0 == 0 { action() } }
        }
        let again = { [self] in _ = perform(retry) }
        switch e.kind {
        case .egoMissing:
            ask("没有安装 ego 浏览器", "自动转写要通过 ego 浏览器使用你的阿里通义听悟账号。\n请先下载安装 ego 浏览器，在里面登录阿里通义听悟，再\(next)。", "下载 ego") { [self] in openEgoDownload() }
        case .browser:
            ask("连不上 ego 浏览器", "ego 浏览器已经安装，但现在连不上。\n请打开 ego 浏览器，等它启动完，再\(next)。", "打开 ego") { Ego.open() }
        case .needLogin:
            ask("阿里通义听悟还没有登录", "ego 浏览器正常，但里面的阿里通义听悟没有登录。\n请在 ego 浏览器里登录，再\(next)。", "去登录") { [self] in Ego.open(config.manualTranscribeURL) }
        case .network, .timeout:
            ask("网络不通，连不上阿里通义听悟", "ego 浏览器正常，但打不开阿里通义听悟。这时看不出有没有登录。\n请检查网络后重试。", "重试", again)
        case .failed, .stopped:
            ask("阿里通义听悟返回了错误", "\(e.message.prefix(200))\n\n可以稍后重试，或用「手工转写（阿里通义听悟）」。", "重试", again)
        }
    }
    @objc private func openEgoDownload() { open(config.egoDownloadURL) }
    @objc private func openManualTranscribe() { open(config.manualTranscribeURL) }
    @objc private func openProductPage() { open(config.productPageURL) }
    @objc private func donate() { DonateWindow.show() }
    @objc private func checkUpdate() { UpdateChecker.check(repo: config.updateRepo) }
    @objc private func noop() {}
    @objc private func quit() { controller.shutdown(); exit(0) }

    private func open(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) } }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: Controller!
    private var bar: StatusBar?
    private var signals: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        // --headless：不显示菜单栏、不弹权限说明、不注册开机自启（用于和正式实例并行跑测试实例）
        let headless = CommandLine.arguments.contains("--headless")
        let installable = !headless && Instance.homeOverride == nil
        if installable, AutoStart.warnIfMisplaced() { exit(0) }
        let config = Config.load()
        controller = Controller(config: config)
        // 先出图标；监听、登记自启、弹窗都排在后面，不挡它
        if !headless {
            bar = StatusBar(controller: controller, config: config)
            controller.onUIChange = { [weak self] s in self?.bar?.update(s) }
        }
        DispatchQueue.main.async { [self] in
            if let bar {
                Log.info(String(format: "菜单栏图标已创建：进程启动后 %.2f 秒", AppInfo.secondsSinceLaunch))
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Log.info("菜单栏图标\(bar.placement)") }
            }
            if installable, !AutoStart.isManaged {
                DispatchQueue.global(qos: .userInitiated).async {
                    AutoStart.handOver()
                    DispatchQueue.main.async { self.begin(headless: headless, installable: installable) }   // 登记失败：就地运行
                }
            } else {
                begin(headless: headless, installable: installable)
            }
        }
        // launchctl 停止服务时发 SIGTERM：先把正在录的文件收好再退出
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in self?.controller.shutdown(); exit(0) }
            src.resume()
            signals.append(src)
        }
    }

    private func begin(headless: Bool, installable: Bool) {
        controller.start()
        if installable {
            AutoStart.announceReady()
            DispatchQueue.global(qos: .utility).async { AutoStart.ensureTranscribeAgent(); AutoStart.retireOldApp() }
        }
        if !headless {
            DispatchQueue.main.async {
                Welcome.showOnce { Permissions.checkOnLaunch() }
            }
        }
    }
}

// 自测模式：小望听听 --test-record <pid> <秒数> <输出.m4a> [中途切换到的输入设备名]
// 录指定进程的输出 + 麦克风；给了设备名则在一半时间时切换麦克风（模拟会中换蓝牙耳机）。
// 环境变量 CALLREC_SEGMENT_SECONDS 指定分段秒数（默认 600）；分段目录为 <输出>.segments，结束后合并并保留分段供核对。
if CommandLine.arguments.count >= 5, CommandLine.arguments[1] == "--test-record" {
    let pid = pid_t(CommandLine.arguments[2])!
    let objs = CA.array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, of: AudioObjectID.self)
        .filter { CA.get($0, kAudioProcessPropertyPID, default: pid_t(-1)) == pid }
    let out = URL(fileURLWithPath: CommandLine.arguments[4])
    let segDir = URL(fileURLWithPath: out.path + ".segments")
    try? FileManager.default.removeItem(at: segDir)
    let segSec = Double(ProcessInfo.processInfo.environment["CALLREC_SEGMENT_SECONDS"] ?? "600")!
    let rec = Recorder(segmentDir: segDir, segmentSeconds: segSec, bitrate: 64000, processObjects: objs)
    do { try rec.start() } catch { print("启动失败：\(error)"); exit(1) }
    let total = Double(CommandLine.arguments[3])!
    if CommandLine.arguments.count == 6 {
        Thread.sleep(forTimeInterval: total / 2)
        let devs = CA.array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices, of: AudioObjectID.self)
        if let d = devs.first(where: { CA.deviceName($0) == CommandLine.arguments[5] }) { rec.switchMic(to: d) }
        else { print("找不到设备 \(CommandLine.arguments[5])") }
        Thread.sleep(forTimeInterval: total / 2)
    } else {
        Thread.sleep(forTimeInterval: total)
    }
    let r = rec.stop()
    let merged = (try? Remux.mergeSegments(in: segDir, to: out)) ?? -1
    print("合并后时长=\(merged)s 丢弃帧=\(r.droppedFrames)")
    print("objs=\(objs) seconds=\(r.seconds) rate=\(r.sampleRate) switches=\(r.deviceChanges) mic=\(Naming.db(r.micPeak))dB remote=\(Naming.db(r.remotePeak))dB micDev=\(r.micDeviceName)")
    Thread.sleep(forTimeInterval: 0.3)
    exit(0)
}

// 给 0.3 及更早的左右分开的录音生成混音，核对用：小望听听 --make-mix <录音.m4a> <输出.m4a>
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--make-mix" {
    do { try Mix.make(from: URL(fileURLWithPath: CommandLine.arguments[2]), to: URL(fileURLWithPath: CommandLine.arguments[3])); exit(0) }
    catch { print("生成混音失败：\(error)"); exit(1) }
}

// 转写服务：小望听听 --transcribe（由 LaunchAgent 启动，处理完队列就退出）
if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--transcribe" {
    let code = Transcriber.runWorker(config: Config.read())
    Thread.sleep(forTimeInterval: 0.3)   // 等日志写完
    exit(code)
}

// 重试：小望听听 --transcribe-retry（失败的任务回到队列、清掉登录失效等待，立即跑一次）
if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--transcribe-retry" {
    Transcriber.retryAll(Config.read())
    Thread.sleep(forTimeInterval: 0.3)
    exit(0)
}

// 补转：小望听听 --transcribe-add <录音.m4a>...  入队后叫醒转写服务（自动转写要先开着）
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--transcribe-add" {
    for path in CommandLine.arguments.dropFirst(2) {
        let audio = URL(fileURLWithPath: path)
        let app = Transcriber.meta(of: audio)?.app ?? ""
        print(Transcriber.enqueue(audio: audio, app: app) ? "已入队：\(audio.lastPathComponent)" : "已在队列中（不重复转写）：\(audio.lastPathComponent)")
    }
    Transcriber.kick()
    Thread.sleep(forTimeInterval: 0.3)
    exit(0)
}

// 注册开机自启：小望听听 --install-agents（scripts/install.sh 用）
if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--install-agents" {
    let ok = AutoStart.install()
    print(ok ? "已注册并启动" : "注册失败")
    Thread.sleep(forTimeInterval: 0.3)
    exit(ok ? 0 : 1)
}

Log.info(String(format: "程序开始运行：进程启动后 %.2f 秒", AppInfo.secondsSinceLaunch))
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
