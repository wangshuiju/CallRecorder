import AppKit
import Sparkle

/// 在线更新。下载、核对签名、替换、重启由 Sparkle 做（设置见 scripts/Info.plist 里 SU 开头的项）；这里管三件事：
/// 1. 什么时候提醒：每天自动查一次，同一个版本只主动提醒一次，之后只在菜单里提示。
/// 2. 什么时候能装：录音、转写、下载模型时不打扰、不替换、不重启，等结束。
/// 3. 给用户看的文字和窗口（UpdateWindow）。
/// 只在主线程用。平时只有 Sparkle 的一个一天一次的定时器。
final class Updater: NSObject {
    static let shared = Updater()

    private var sparkle: SPUUpdater?
    private var busyReason: () -> String? = { nil }   // 正在忙什么，nil = 空闲
    private var productPage: URL?
    private let window = UpdateWindow()
    private let defaults = UserDefaults.standard

    /// 等空下来再做的事：弹出提醒、开始安装、再次请求退出。最多一件
    private var whenIdle: (() -> Void)?
    private var item: SUAppcastItem?     // 正在处理的新版本
    private var ready = false            // 已经核对完，只等替换
    private var installing = false       // 已经让 Sparkle 退出并替换本程序
    private var retryTermination: (() -> Void)?
    private var received: UInt64 = 0, expected: UInt64 = 0

    // MARK: 给菜单和程序入口用

    func start(productPage: URL?, busyReason: @escaping () -> String?) {
        self.productPage = productPage
        self.busyReason = busyReason
        let u = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        u.userAgentString = "CallRecorder"   // 默认会带上程序版本号，没必要告诉服务器
        do { try u.start(); sparkle = u } catch { Log.error("自动更新启动不了：\(error.localizedDescription)") }
    }

    var menuTitle: String {
        if ready, let v = item?.displayVersionString { return "新版本 \(v) 已准备好，空下来就安装（当前 \(AppInfo.version)）" }
        return newVersion.map { "有新版本 \($0)（当前 \(AppInfo.version)）" } ?? "检查更新（当前 \(AppInfo.version)）"
    }

    /// 点了菜单。已经有更新窗口或正在等待时，Sparkle 会转而调用 showUpdateInFocus
    func check() {
        guard let sparkle else { return fail("检查更新失败", "更新组件没有启动。请从官网重新下载安装包。", offerDownload: true) }
        sparkle.checkForUpdates()
    }

    /// 录音、转写或下载模型可能结束了：接着做等着的事
    func busyChanged() {
        guard whenIdle != nil, busyReason() == nil else { return }
        let go = whenIdle
        whenIdle = nil
        go?()
    }

    /// Sparkle 要替换程序时会请求退出：这一刻又开始录音了就先不退，录完再来
    func mayTerminate() -> Bool { !installing || busyReason() == nil }

    private func runWhenIdle(_ what: String, _ action: @escaping () -> Void) {
        guard let reason = busyReason() else { return action() }
        Log.info("更新：\(reason)，结束后再\(what)")
        whenIdle = action
    }

    // MARK: 记住发现的新版本和装到哪一步

    private enum Key { static let found = "UpdateFound", prompted = "UpdatePrompted", installingFrom = "UpdateInstallingFrom" }

    /// 查到过、还没装的新版本。存下来，重启后菜单照样提示
    private var newVersion: String? {
        guard let f = defaults.stringArray(forKey: Key.found), f.count == 2, Self.isNewer(f[0], than: AppInfo.build) else { return nil }
        return f[1]
    }

    private static func isNewer(_ a: String, than b: String) -> Bool {
        SUStandardVersionComparator.default.compareVersion(a, toVersion: b) == .orderedDescending
    }

    /// 程序启动时调用：上次的更新装好了就告诉用户，没装成也说一声。说完（或没什么要说）再做 next
    func reportLastInstall(then next: @escaping () -> Void) {
        guard let from = defaults.stringArray(forKey: Key.installingFrom), from.count == 2 else { return next() }
        if from[0] != AppInfo.build {
            defaults.removeObject(forKey: Key.installingFrom)
            Log.info("更新：已从 \(from[1])（\(from[0])）更新到 \(AppInfo.version)（\(AppInfo.build)）")
            window.show(.init(title: "已更新到 \(AppInfo.version)", detail: "录音、逐字稿和设置都还在，可以继续用了。",
                              buttons: [("好", { [self] in window.close(); next() })]), activate: false)
            return
        }
        // 还是旧版：可能是装到一半被打断，也可能是本程序意外退出后又被系统拉起，安装程序这时正在替换。过一会儿再下结论
        next()
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [self] in
            runWhenIdle("重新打开") { [self] in
                guard sparkle?.sessionInProgress != true else { return }
                defaults.removeObject(forKey: Key.installingFrom)
                let onDisk = NSDictionary(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Info.plist"))?["CFBundleVersion"] as? String
                if let onDisk, onDisk != AppInfo.build, AutoStart.isManaged {
                    Log.info("更新：磁盘上已经是新版（\(onDisk)），重新打开")
                    defaults.set(from, forKey: Key.installingFrom)
                    exit(1)   // 非正常退出，launchd 会马上拉起新版
                }
                Log.error("更新：上次没有装成，还是 \(AppInfo.version)（\(AppInfo.build)）")
                fail("上次的更新没有装成", "现在用的还是 \(AppInfo.version)，录音和逐字稿不受影响。可以再更新一次。")
            }
        }
    }

    // MARK: 窗口

    private func fail(_ title: String, _ text: String, offerDownload: Bool = false, done: @escaping () -> Void = {}) {
        var buttons: [(String, () -> Void)] = [("好", { [self] in window.close(); done() })]
        if offerDownload {
            buttons.append(("去官网下载", { [self] in openProductPage(); window.close(); done() }))
        }
        window.show(.init(title: title, detail: text, buttons: buttons))
    }

    private func openProductPage() { if let productPage { NSWorkspace.shared.open(productPage) } }

    private func showFound(_ item: SUAppcastItem, activate: Bool, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        defaults.set(item.versionString, forKey: Key.prompted)
        let size = item.contentLength > 0 ? "下载约 \(Self.mb(item.contentLength))，" : ""
        window.show(.init(
            title: "\(AppInfo.name)有新版本 \(item.displayVersionString)",
            detail: "新版本 \(item.displayVersionString)，当前版本 \(AppInfo.version)。\(size)装好后会自动重新打开，录音和设置都会保留。",
            notes: item.itemDescription.map(Self.plain),
            link: ("查看更新内容", { [self] in openProductPage() }),
            buttons: [("安装更新", { [self] in install(item, reply) }),
                      ("以后再说", { [self] in window.close(); reply(.dismiss) })]), activate: activate)
    }

    /// 开始下载前先看装不装得上，免得下完才说不行
    private func install(_ item: SUAppcastItem, _ reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if let (title, why) = Self.obstacle(downloadSize: Int64(item.contentLength)) {
            Log.error("更新：\(title)")
            return fail(title, why, offerDownload: true) { reply(.dismiss) }
        }
        Log.info("更新：开始下载 \(item.displayVersionString)（\(item.versionString)）")
        whenAlone { reply(.install) }
    }

    /// 刚从访达打开的几秒里，交接用的进程（AutoStart.handOver）还没退。Sparkle 会把它当成本程序，
    /// 它一退就以为用户主动退出了，装完不重新打开。所以等它退完再开始
    private func whenAlone(tries: Int = 40, _ action: @escaping () -> Void) {
        guard tries > 0, NSRunningApplication.runningApplications(withBundleIdentifier: Instance.id).count > 1 else { return action() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.whenAlone(tries: tries - 1, action) }
    }

    /// 没有写入权限时不去要管理员密码：那要用管理员身份运行安装程序，为了一次更新不值得冒这个险
    private static func obstacle(downloadSize: Int64) -> (String, String)? {
        let app = Bundle.main.bundleURL, folder = app.deletingLastPathComponent()
        guard access(app.path, W_OK) == 0, access(folder.path, W_OK) == 0 else {
            return ("没有权限替换旧版", "\(AppInfo.name)所在的文件夹不允许当前用户修改。请从官网下载安装包，用管理员账号装一次。旧版可以继续用。")
        }
        let need = max(200_000_000, downloadSize * 6)   // 更新包、解压后的新版、替换时新旧并存
        for dir in [app, FileManager.default.homeDirectoryForCurrentUser] {
            if let free = (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage,
               free < need, free > 0 || Self.plainFree(dir) < need {
                return ("磁盘空间不够", "更新要 \(mb(UInt64(need))) 空间，现在只剩 \(mb(UInt64(max(free, Self.plainFree(dir)))))。清理一些文件后再更新。旧版可以继续用。")
            }
        }
        return nil
    }
    /// 有些磁盘（外接盘、磁盘映像）的「重要用途可用空间」恒为 0，这时看普通的剩余空间
    private static func plainFree(_ dir: URL) -> Int64 {
        Int64((try? dir.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity ?? 0)
    }

    private static func mb(_ n: UInt64) -> String { String(format: n < 10_000_000 ? "%.1f MB" : "%.0f MB", Double(n) / 1e6) }

    /// 更新内容是纯文本，「- 」开头的行换成圆点
    private static func plain(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasPrefix("- ") ? "• " + $0.dropFirst(2) : String($0) }.joined(separator: "\n")
    }

    /// Sparkle 的错误换成用户看得懂的话。完整原因写日志
    /// checking = 还在取清单，没到下载更新包那一步（两步失败时 Sparkle 给的错误码一样）
    private static func explain(_ error: NSError, checking: Bool) -> (title: String, text: String) {
        var chain: [NSError] = [error]
        while let e = chain.last?.userInfo[NSUnderlyingErrorKey] as? NSError, chain.count < 8 { chain.append(e) }
        Log.error("更新出错：" + chain.map { "\($0.domain) \($0.code) \($0.localizedDescription)" }.joined(separator: " ← "))
        // 最外层常是笼统的「安装失败」，真正的原因在里层
        let codes = chain.filter { $0.domain == SUSparkleErrorDomain }.compactMap { SUError(rawValue: OSStatus($0.code)) }
        let specific: [SUError] = [.appcastParseError, .downgradeError, .signatureError, .validationError, .unarchivingError]
        let code = specific.first(where: codes.contains) ?? codes.first
        let old = "旧版可以继续用，录音不受影响。"
        if chain.contains(where: { ($0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOSPC)) || ($0.domain == NSCocoaErrorDomain && $0.code == NSFileWriteOutOfSpaceError) }) {
            return ("磁盘空间不够", "清理一些文件后再更新。\(old)")
        }
        let offline = chain.contains { $0.domain == NSURLErrorDomain }
        switch code {
        case .appcastParseError: return ("检查更新失败", "更新信息没有通过安全核对，已经忽略。请过一会儿再试。\(old)")
        case .appcastError, .resumeAppcastError,
             .downloadError where checking:
            return ("检查更新失败", offline ? "连不上更新服务器，请检查网络后再试。" : "更新服务器暂时打不开，请过一会儿再试。")
        case .downloadError, .temporaryDirectoryError:
            return ("更新没有下载完", "\(offline ? "网络中断了，请检查网络后再试一次。" : "更新服务器没有给出更新包，请过一会儿再试。")\(old)")
        case .unarchivingError, .signatureError, .validationError:
            return ("更新包没有通过安全核对", "下载的文件不完整，或者不是我们发布的，已经丢弃，没有安装。\(old)")
        case .downgradeError:
            return ("没有安装", "下载到的版本比现在用的还旧，已经丢弃。\(old)")
        default:
            return offline ? ("更新没有完成", "网络中断了，请检查网络后再试一次。\(old)") : ("更新没有装成", "请再试一次，或者去官网下载安装包。\(old)")
        }
    }
}

// MARK: - Sparkle 的设置

extension Updater: SPUUpdaterDelegate {
    /// 只认程序自带的地址。不写这个方法，用户偏好设置里的 SUFeedURL 会盖过它
    func feedURLString(for updater: SPUUpdater) -> String? { Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String }
    func allowedSystemProfileKeys(for updater: SPUUpdater) -> [String]? { [] }
    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        Log.info("更新：发现新版本 \(item.displayVersionString)（\(item.versionString)），当前 \(AppInfo.version)（\(AppInfo.build)）")
        defaults.set([item.versionString, item.displayVersionString], forKey: Key.found)
    }
    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        Log.info("更新：没有新版本")
        defaults.removeObject(forKey: Key.found)
    }
    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let e = error as NSError
        if e.code != Int(SUError.noUpdateError.rawValue) { Log.info("更新：这次没有完成（\(e.code) \(e.localizedDescription)）") }
    }
    func updater(_ updater: SPUUpdater, willScheduleUpdateCheckAfterDelay delay: TimeInterval) {
        Log.info("更新：\(Int(delay / 60)) 分钟后自动检查")
    }
}

// MARK: - Sparkle 要显示的内容

extension Updater: SPUUserDriver {
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        window.show(.init(title: "正在检查更新…", progress: .unknown, buttons: [("取消", { [self] in window.close(); cancellation() })]))
    }

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        self.item = item
        if state.userInitiated { return showFound(item, activate: true, reply: reply) }
        guard defaults.string(forKey: Key.prompted) != item.versionString else {
            Log.info("更新：这个版本提醒过了，只在菜单里提示")
            return reply(.dismiss)
        }
        // 自动查到的：不抢走用户正在用的窗口的焦点
        runWhenIdle("提醒") { [self] in showFound(item, activate: false, reply: reply) }
    }
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}          // 更新内容直接写在清单里
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        let reason = ((error as NSError).userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber).flatMap { SPUNoUpdateFoundReason(rawValue: OSStatus($0.intValue)) }
        if reason == .systemIsTooOld {
            return fail("有新版本，但这台电脑的系统太旧", "新版本需要更高版本的 macOS。现在的 \(AppInfo.version) 可以继续用。", done: acknowledgement)
        }
        fail("已经是最新版本", "当前版本 \(AppInfo.version)（构建 \(AppInfo.build)）。", done: acknowledgement)
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        ready = false; installing = false; whenIdle = nil
        defaults.removeObject(forKey: Key.installingFrom)
        let (title, text) = Self.explain(error as NSError, checking: item == nil)
        fail(title, text, offerDownload: item != nil, done: acknowledgement)
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        received = 0; expected = item?.contentLength ?? 0
        window.show(.init(title: "正在下载新版本 \(item?.displayVersionString ?? "")", detail: " ", progress: .fraction(0),
                          buttons: [("取消", { [self] in Log.info("更新：用户取消下载"); window.close(); cancellation() })]))
    }
    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) { if expectedContentLength > 0 { expected = expectedContentLength } }
    func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += length
        guard expected > 0 else { return window.setProgress(.unknown, "已下载 \(Self.mb(received))") }
        window.setProgress(.fraction(min(1, Double(received) / Double(expected))), "已下载 \(Self.mb(received))，共 \(Self.mb(expected))")
    }
    func showDownloadDidStartExtractingUpdate() {
        window.show(.init(title: "正在核对更新包", detail: "确认是我们发布的、没有被改过。", progress: .unknown))
    }
    func showExtractionReceivedProgress(_ progress: Double) { window.setProgress(.fraction(progress)) }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        // 从这里起新版随时可能换上：Sparkle 在本程序退出时也会安装
        defaults.set([AppInfo.build, AppInfo.version], forKey: Key.installingFrom)
        ready = true
        let go = { [self] in
            Log.info("更新：开始替换，随后重新打开")
            installing = true
            reply(.install)
        }
        runWhenIdle("安装", go)
        if whenIdle != nil { showWaiting() }
    }

    func showInstallingUpdate(withApplicationTerminated terminated: Bool, retryTerminatingApplication retry: @escaping () -> Void) {
        window.show(.init(title: "正在安装，马上重新打开", progress: .unknown))
        // 请求退出的消息到达时如果又开始录音了，程序会拒绝退出（mayTerminate），录完再请求一次
        if !terminated { retryTermination = retry }
    }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }

    func dismissUpdateInstallation() {
        window.close()
        item = nil; whenIdle = nil; ready = false; installing = false; retryTermination = nil
    }

    func showUpdateInFocus() {
        if let show = whenIdle, !ready {   // 提醒还压着没弹：用户自己点了，直接给他看
            whenIdle = nil
            show()
        } else if whenIdle != nil { showWaiting() }
        window.focus()
    }

    private func showWaiting() {
        window.show(.init(title: "新版本已经准备好", detail: "\(busyReason() ?? "现在正忙")。结束后会自动安装并重新打开，不用管它。",
                          buttons: [("知道了", { [self] in window.close() })]), activate: false)
    }

    /// 拒绝了退出请求之后调用
    func terminationRefused() {
        guard let retry = retryTermination else { return }
        runWhenIdle("安装", retry)
        if whenIdle != nil { showWaiting() }
    }
}
