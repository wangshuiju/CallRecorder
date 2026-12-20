import AppKit

/// 开机自启的 LaunchAgent。
/// 用户从安装包把 App 拖进「应用程序」后双击打开：当前进程先显示菜单栏图标，再在后台登记 LaunchAgent，
/// 由 launchd 拉起正式实例（之后登录自启、崩溃自动拉起）；正式实例的图标出来后，当前进程才退出。
/// 不能先登记再显示图标：那样用户要等程序完整启动两次才看得到图标。
enum AutoStart {
    static let label = Instance.id
    private static var agentsDir: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents") }
    private static var exe: String { Bundle.main.executablePath! }

    /// 已经是 launchd 拉起的正式实例
    static var isManaged: Bool { ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label }

    /// 从安装包或下载目录直接运行时：提示先拖进「应用程序」，返回 true
    static func warnIfMisplaced() -> Bool {
        let path = Bundle.main.bundlePath
        guard path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") else { return false }
        Log.error("从安装包或下载目录直接运行：\(path)")
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "请先把「\(AppInfo.name)」拖进「应用程序」文件夹"
        a.informativeText = "现在是从安装包或下载目录直接运行的，这样没法开机自启。\n请把它拖进「应用程序」文件夹，再从那里打开。"
        a.addButton(withTitle: "好")
        a.runModal()
        return true
    }

    private static let readyNote = Notification.Name(label + ".ready")

    /// 登记并让 launchd 拉起正式实例，等它的图标出来后退出当前进程。登记失败才返回（调用方就地运行）。在后台线程调用。
    static func handOver() {
        let ready = DispatchSemaphore(value: 0)
        let center = DistributedNotificationCenter.default()
        let token = center.addObserver(forName: readyNote, object: nil, queue: nil) { _ in ready.signal() }
        guard registerMain() else { center.removeObserver(token); return }
        if ready.wait(timeout: .now() + 15) == .timedOut { Log.error("等正式实例超过 15 秒") }
        // 系统把新图标画到菜单栏上最多要慢 1 秒多；晚点退出，图标不会中间消失
        Thread.sleep(forTimeInterval: 1.5)
        exit(0)
    }

    /// 正式实例：图标已显示，通知交接的进程退出
    static func announceReady() {
        DistributedNotificationCenter.default().postNotificationName(readyNote, object: nil, userInfo: nil, deliverImmediately: true)
    }

    /// 0.4.2 及更早有一个定时运行的转写服务（签到、补转）。现在由录音程序在需要时启动转写，把它停掉并删除
    static func retireTranscribeAgent() {
        let old = label + ".transcribe", plist = agentsDir.appendingPathComponent("\(old).plist")
        guard FileManager.default.fileExists(atPath: plist.path) else { return }
        launchctl(["bootout", "gui/\(getuid())/\(old)"])
        try? FileManager.default.removeItem(at: plist)
        Log.info("已停用旧版的转写服务：\(old)")
    }

    /// 0.4.1 及更早的 App 叫 CallRecorder.app。改名后拖进「应用程序」不会替换它，会留下两个 App：
    /// 新版登记好自启后，把旧的移进废纸篓。只认同一个 Bundle ID，别的同名程序不动。
    static func retireOldApp() {
        let dirs = [URL(fileURLWithPath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        for old in dirs.map({ $0.appendingPathComponent("CallRecorder.app") })
        where Bundle(url: old)?.bundleIdentifier == Instance.id && old.path != Bundle.main.bundlePath {
            do {
                try FileManager.default.trashItem(at: old, resultingItemURL: nil)
                Log.info("已把改名前的旧版移进废纸篓：\(old.path)")
            } catch {
                Log.error("旧版没能移进废纸篓：\(old.path)：\(error)")
                DispatchQueue.main.async {
                    Dialog.show("请删除旧版", "\(AppInfo.name)已经接管录音。旧版「CallRecorder」还留在「应用程序」文件夹里，请把它拖到废纸篓。录音和设置不受影响。",
                                buttons: ["在访达中显示", "好"]) { if $0 == 0 { NSWorkspace.shared.activateFileViewerSelecting([old]) } }
                }
            }
        }
    }

    /// 写 LaunchAgent 并让 launchd 拉起主服务（旧实例会先被停掉，录音中的文件会正常收尾）。
    /// 也供 scripts/install.sh 调用：小望听听 --install-agents
    @discardableResult
    static func install() -> Bool {
        retireTranscribeAgent()
        return registerMain()
    }

    private static func registerMain() -> Bool {
        writeMainPlist()
        let ok = restart(label)
        Log.info("注册开机自启：\(ok ? "成功，交给 launchd 运行" : "失败，本次直接运行")（进程启动后 \(String(format: "%.2f", AppInfo.secondsSinceLaunch)) 秒）")
        return ok
    }

    private static func writeMainPlist() {
        let url = agentsDir.appendingPathComponent("\(label).plist"), xml = mainPlist()
        if (try? String(contentsOf: url, encoding: .utf8)) == xml { return }
        try? FileManager.default.createDirectory(at: agentsDir, withIntermediateDirectories: true)
        do { try xml.write(to: url, atomically: true, encoding: .utf8) } catch { Log.error("写 \(label) 失败：\(error)") }
    }

    private static func isLoaded(_ l: String) -> Bool { launchctl(["print", "gui/\(getuid())/\(l)"]) }

    /// 停掉旧的服务，再登记新的。bootout 不等旧进程退完就返回，这时登记会失败：
    /// 要等旧服务真正消失（旧进程可能在收尾录音，launchd 最多给它 20 秒）。
    @discardableResult
    private static func restart(_ l: String) -> Bool {
        launchctl(["bootout", "gui/\(getuid())/\(l)"])
        let deadline = Date().addingTimeInterval(25)
        while isLoaded(l), Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        return launchctl(["bootstrap", "gui/\(getuid())", agentsDir.appendingPathComponent("\(l).plist").path])
    }

    @discardableResult
    private static func launchctl(_ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// 登录自启（RunAtLoad）；崩溃自动拉起，菜单「退出」（正常退出）不拉起。
    static func mainPlist() -> String {
        plist(label, args: [exe], extra: """
            \t<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
            \t<key>ProcessType</key><string>Interactive</string>
            """)
    }

    private static func plist(_ l: String, args: [String], extra: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>Label</key><string>\(l)</string>
        \t<key>ProgramArguments</key><array>\(args.map { "<string>\(xmlEscape($0))</string>" }.joined())</array>
        \t<key>RunAtLoad</key><true/>
        \(extra)
        \t<key>LimitLoadToSessionType</key><string>Aqua</string>
        </dict>
        </plist>

        """
    }
}
