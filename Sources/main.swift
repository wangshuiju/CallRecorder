import AppKit
import CoreAudio

/// 菜单栏状态与入口。菜单内容在打开时才生成；只有显示「正在转写」时才跑动画定时器，平时不跑。
final class StatusBar: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let controller: Controller
    private var config: Config
    private var state = UIState()
    private let statusItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")    // 这两行菜单开着时也会变
    private let problemItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let memoItem = NSMenuItem(title: Naming.memo, action: #selector(toggleMemo), keyEquivalent: "")
    /// 监听开始后才能用录音笔：此前这个进程可能要交接给正式实例后退出
    var memoReady = false
    private var refresh: Timer?
    private var transcribingSince: Date?     // 非 nil = 图标和菜单正在显示「正在转写」
    private var spinner: Timer?
    private var spinStep = 0
    private static let minTranscribing: TimeInterval = 2   // 短录音 1～2 秒就转完，也要让人看得见

    init(controller: Controller, config: Config) {
        self.controller = controller
        self.config = config
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        memoItem.target = self
        controller.onMemoFailure = { [weak self] why in self?.memoFailed(why) }
        Transcriber.onWorkerChange = { [weak self] in self?.render() }
        render()
    }

    func update(_ s: UIState) { state = s; render() }

    /// 图标所在位置，写进日志：远程排查「图标没出现」（被刘海或别的图标挤掉）时用
    var placement: String {
        guard let w = item.button?.window else { return "还没有窗口" }
        return "位置 x=\(Int(w.frame.minX)) 宽=\(Int(w.frame.width))，屏幕宽=\(Int(w.screen?.frame.width ?? 0))"
    }

    /// 录音时一律让给红色图标；蓝色从看得见时起算，转写结束后补足最短显示时间
    private func updateTranscribing() {
        if state.isRecording {
            transcribingSince = nil
        } else if Transcriber.isRunning {
            if transcribingSince == nil { transcribingSince = Date() }
        } else if let since = transcribingSince {
            let left = Self.minTranscribing - Date().timeIntervalSince(since)
            if left > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + left) { [weak self] in self?.render() } }
            else { transcribingSince = nil }
        }
        let animate = transcribingSince != nil   // 开了「减弱动态效果」也转：这是状态指示，和系统的小转圈一样
        if animate, spinner == nil {
            let frames = StatusIcon.spinFrames()
            let t = Timer(timeInterval: 1 / Double(StatusIcon.spinSteps), repeats: true) { [weak self] _ in
                guard let self else { return }
                spinStep = (spinStep + 1) % StatusIcon.spinSteps
                item.button?.image = frames[spinStep]
            }
            t.tolerance = 0.02
            RunLoop.main.add(t, forMode: .common)   // 菜单开着时也接着转
            spinner = t
        } else if !animate {
            spinner?.invalidate(); spinner = nil; spinStep = 0
        }
    }

    private func render() {
        updateTranscribing()
        updateLive()
        guard let b = item.button else { return }
        let (kind, tip): (StatusIcon.Kind, String)
        if state.recordingApp == nil, let p = state.memoProblem {   // 录音笔录不到声音时不显示红色，免得以为在录
            (kind, tip) = (.warning, "\(AppInfo.name)：\(p)")
        } else if state.isRecording {
            (kind, tip) = (.recording, "\(AppInfo.name)：\(statusLine)")
        } else if transcribingSince != nil {
            (kind, tip) = (.transcribing(spinStep), "\(AppInfo.name)：正在转写")
        } else if let w = state.warning {
            (kind, tip) = (.warning, "\(AppInfo.name)：\(w)")
        } else {
            (kind, tip) = (.listening, "\(AppInfo.name)：监听中")
        }
        let img = StatusIcon.image(kind)
        img.accessibilityDescription = tip
        if tip != b.toolTip { Log.info("菜单栏图标切换为「\(tip)」") }
        b.image = img
        b.toolTip = tip
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        @discardableResult
        func add(_ title: String, _ action: Selector?) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.isEnabled = action != nil
            menu.addItem(i)
            return i
        }
        menu.addItem(statusItem)
        menu.addItem(problemItem)
        updateLive()
        menu.addItem(.separator())
        menu.addItem(memoItem)
        add("查看转换结果文件夹", #selector(openRoot))
        menu.addItem(.separator())
        add("产品介绍", #selector(openProductPage))
        add("推荐给朋友", #selector(recommend))
        add("打赏作者", #selector(donate))
        add(Updater.shared.menuTitle, #selector(checkUpdate))
        add("设置…", #selector(showConfig))
        menu.addItem(.separator())
        add("退出", #selector(quit))
    }

    private var statusLine: String {
        if state.memoOn { return "正在录音：" + (state.recordingApp.map { "\($0)通话和" } ?? "") + Naming.memo }
        return state.recordingApp != nil ? "正在录音" : transcribingSince != nil ? "正在转写" : "监听中"
    }

    /// 最要紧的一个问题，和点它做什么（nil = 不可点）。没有问题就不显示这一行
    private var problem: (String, Selector?)? {
        let missing = Permissions.missing
        if !missing.isEmpty { return ("⚠️ 缺少\(missing.map { "「\($0)」" }.joined(separator: "和"))权限，请点击设置", #selector(fixPermissions)) }
        if let w = state.memoProblem ?? state.warning { return ("⚠️ " + w, nil) }
        switch Transcriber.model {
        case .missing: return ("⚠️ 语音转成逐字稿需要使用阿里的开源本地模型，请点击下载", #selector(openGuideAtModel))
        case .installing(.downloading(let n)): return ("正在下载语音转文字模型 \(n * 100 / Model.totalSize)%", nil)
        case .installing: return ("正在检查语音转文字模型", nil)
        case .failed(let why): return ("⚠️ 模型下载失败：\(why)，请点击重试", #selector(openGuideAtModel))
        case .ready: break
        }
        let failed = Transcriber.failedCount
        return failed > 0 ? ("⚠️ 有 \(failed) 个录音没转成逐字稿，请点击重试", #selector(retryFailed)) : nil
    }

    private func updateLive() {
        statusItem.title = statusLine
        statusItem.isEnabled = false
        memoItem.title = state.memoOn ? "结束\(Naming.memo)" : Naming.memo
        memoItem.isEnabled = memoReady
        let p = problem
        problemItem.isHidden = p == nil
        problemItem.title = p?.0 ?? ""
        problemItem.action = p?.1
        problemItem.target = self
        problemItem.isEnabled = p?.1 != nil
    }

    // 菜单开着时每秒刷新状态和下载进度，关上就停
    func menuWillOpen(_ menu: NSMenu) {
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.updateLive() }
        RunLoop.main.add(t, forMode: .common)
        refresh = t
    }
    func menuDidClose(_ menu: NSMenu) { refresh?.invalidate(); refresh = nil }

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

    @objc private func showConfig() {
        SettingsWindow.show(config, recording: state.recordingApp != nil) { [self] edited in
            let problem = apply(edited)
            if problem == nil {
                let c = edited
                Log.info("设置已保存：\(c.apps.map { $0.name }.joined(separator: "、"))；挂断后等 \(Int(c.cooldownSeconds))s；删除短于 \(Int(c.minDurationSeconds))s；保存到 \(c.outputRoot)")
            }
            return problem
        }
    }

    /// 打开结果根目录（所有通话按日期、时间分文件夹）
    @objc private func openRoot() {
        let url = config.rootURL
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }
    @objc private func fixPermissions() { GuideWindow.show(LiveGuide(), at: Permissions.microphone == .granted ? .systemAudio : .microphone) }
    @objc private func openGuideAtModel() { GuideWindow.show(LiveGuide(), at: .model) }

    @objc private func retryFailed() {
        Queue.retryFailed()
        Transcriber.kick()
    }

    /// 点「录音笔」开始，点「结束录音笔」结束
    @objc private func toggleMemo() {
        if state.memoOn { return controller.stopMemo() }
        switch Permissions.microphone {
        case .granted: controller.startMemo()
        case .denied: memoNeedsPermission()
        case .unknown: Permissions.requestMicrophone { [self] in
            if Permissions.microphone == .granted { controller.startMemo() } else { memoNeedsPermission() }
        }
        }
    }
    private func memoNeedsPermission() {
        Log.info("录音笔没有开始：没有麦克风权限")
        Dialog.show("录音笔没有开始", "\(AppInfo.name)没有麦克风权限，录不到声音。请在「系统设置 › 隐私与安全性 › 麦克风」里打开「\(AppInfo.name)」，再点一次「录音笔」。",
                    buttons: ["打开系统设置", "好"]) { if $0 == 0 { Permissions.openSettings(Permissions.micPane) } }
    }
    private func memoFailed(_ why: String) { Dialog.show("录音笔没有录音", why) }

    @objc private func openProductPage() { open(config.productPageURL) }
    @objc private func recommend() { Share.recommend(productPage: config.productPageURL) }
    @objc private func donate() { DonateWindow.show() }
    @objc private func checkUpdate() { Updater.shared.check() }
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
        let config = Config.read()
        controller = Controller(config: config)
        // 先出图标；监听、登记自启、弹窗都排在后面，不挡它
        if !headless {
            bar = StatusBar(controller: controller, config: config)
            controller.onUIChange = { [weak self] s in self?.bar?.update(s); Updater.shared.busyChanged() }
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

    // 更新程序（或注销、关机）请求退出：先把正在录的文件收好
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Updater.shared.mayTerminate() { return .terminateNow }
        DispatchQueue.main.async { Updater.shared.terminationRefused() }
        return .terminateCancel
    }
    func applicationWillTerminate(_ n: Notification) { controller.shutdown() }

    /// 正在忙什么（不能替换程序、不该弹更新提醒），nil = 空闲
    private var busyReason: String? {
        if controller.isRecording { return "正在录音" }
        if Transcriber.isRunning { return "正在转写" }
        if case .installing = Transcriber.model { return "正在下载语音转文字模型" }
        return nil
    }

    private func begin(headless: Bool, installable: Bool) {
        let upgrade = Config.upgradeInfo()
        if let upgrade { Queue.adoptOld(since: upgrade.since) }
        try? Config.read().save()   // 补齐字段、去掉旧字段。接手旧队列之后才写，中途退出也能重来
        if !headless { Notifier.listen() }
        controller.start()
        bar?.memoReady = true
        Transcriber.start()
        if installable {
            AutoStart.announceReady()
            DispatchQueue.global(qos: .utility).async { AutoStart.retireTranscribeAgent(); AutoStart.retireOldApp() }
        }
        if installable {
            Transcriber.onIdle = { DispatchQueue.main.async { Updater.shared.busyChanged() } }
            Updater.shared.start(productPage: URL(string: Config.read().productPageURL)) { [unowned self] in busyReason }
        }
        if !headless {
            DispatchQueue.main.async {
                Updater.shared.reportLastInstall { LiveGuide.showOnLaunch() }   // 一个接一个，不叠在一起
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

// 0.4.2 及更早的转写服务会用这个参数定时启动程序。换上新版、还没打开过的那段时间里，什么都不做
if CommandLine.arguments.contains("--transcribe") { exit(0) }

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
