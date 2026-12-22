import CoreAudio
import Foundation

/// 被监听的软件。
struct TargetApp: Codable, Equatable {
    var name: String          // 中文名，用于文件名，如「腾讯会议」
    var bundleID: String      // 主 Bundle ID
    var appPath: String       // 默认的 .app 路径；其中所有子进程都算这个软件。装在别处时按 .app 的名字认
}

/// 某个软件当前的音频状态（多个进程合并）。
struct AppAudioState: Equatable {
    var inputRunning = false
    var outputRunning = false
    var processObjects: [AudioObjectID] = []
    /// 该软件正在使用的输入设备（用于跟随耳机切换）
    var inputDevices: [AudioObjectID] = []
}

/// 事件驱动地监听目标软件的麦克风 / 扬声器使用状态。
/// 只靠 Core Audio 属性监听回调，不轮询。
final class ProcessMonitor {
    private var targets: [TargetApp]
    private let queue: DispatchQueue
    private let onChange: ([String: AppAudioState]) -> Void
    private var watched: [AudioObjectID: (app: String, pid: pid_t)] = [:]
    private var listenerBlock: AudioObjectPropertyListenerBlock!
    private(set) var states: [String: AppAudioState] = [:]
    private let ownPID = getpid()

    init(targets: [TargetApp], queue: DispatchQueue, onChange: @escaping ([String: AppAudioState]) -> Void) {
        self.targets = targets
        self.queue = queue
        self.onChange = onChange
    }

    func start() {
        listenerBlock = { [weak self] _, _ in self?.refresh() }
        var listAddr = CA.address(kAudioHardwarePropertyProcessObjectList)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &listAddr, queue, listenerBlock)
        queue.async { self.refresh() }
    }

    /// 换一批监听的软件。在 queue 上调用。
    func retarget(_ t: [TargetApp]) {
        for obj in watched.keys { removeListeners(obj) }
        watched = [:]
        states = [:]
        targets = t
        refresh()
    }

    private func appFor(pid: pid_t, bundleID: String?) -> TargetApp? {
        var buf = [CChar](repeating: 0, count: 4096)
        let path = proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : nil
        return Self.match(targets, bundleID: bundleID, path: path)
    }

    /// 判定一个音频进程属于哪个软件：Bundle ID 等于或以「主 Bundle ID.」开头，或可执行文件在该软件的 .app 里。
    /// 路径这条不能省：企业微信的子进程 Bundle ID 带团队前缀（88L2Q4487U.com.tencent.wework.helper），只靠 Bundle ID 认不出。
    static func match(_ targets: [TargetApp], bundleID: String?, path: String?) -> TargetApp? {
        if let b = bundleID, let t = targets.first(where: { b == $0.bundleID || b.hasPrefix($0.bundleID + ".") }) { return t }
        guard let path else { return nil }
        if let t = targets.first(where: { path.hasPrefix($0.appPath + "/") }) { return t }
        // 装在别处（如 /Applications/Microsoft Teams-2.localized/）：按 .app 的名字认
        return targets.first { path.contains("/" + ($0.appPath as NSString).lastPathComponent + "/") }
    }

    /// 进程列表变化或某进程状态变化时调用：重新登记监听并汇总状态。
    private func refresh() {
        let list = CA.array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, of: AudioObjectID.self)
        let current = Set(list)
        // 移除已消失的进程对象
        for obj in watched.keys where !current.contains(obj) {
            removeListeners(obj)
            watched[obj] = nil
        }
        // 登记新出现的目标进程
        for obj in list where watched[obj] == nil {
            let pid = CA.get(obj, kAudioProcessPropertyPID, default: pid_t(-1))
            guard pid > 0, pid != ownPID else { continue }
            guard let app = appFor(pid: pid, bundleID: CA.string(obj, kAudioProcessPropertyBundleID)) else { continue }
            watched[obj] = (app.name, pid)
            addListeners(obj)
        }
        var next: [String: AppAudioState] = [:]
        for t in targets { next[t.name] = AppAudioState() }
        for (obj, info) in watched {
            var s = next[info.app] ?? AppAudioState()
            s.processObjects.append(obj)
            if CA.get(obj, kAudioProcessPropertyIsRunningInput, default: UInt32(0)) != 0 { s.inputRunning = true }
            if CA.get(obj, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) != 0 { s.outputRunning = true }
            s.inputDevices += CA.array(obj, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput, of: AudioObjectID.self)
            next[info.app] = s
        }
        for k in next.keys { next[k]!.processObjects.sort(); next[k]!.inputDevices = Array(Set(next[k]!.inputDevices)).sorted() }
        if next != states {
            states = next
            onChange(next)
        }
    }

    // 实测（macOS 26.3）：piri / piro 自身不发通知；麦克风开关时系统发的是 pdv#（Devices），
    // 进程整体启停时发 pir?（IsRunning），且通知的 scope 不是 Global，必须用 Wildcard 注册。
    // 因此监听这几项，回调里再读 IsRunningInput / IsRunningOutput 的当前值。
    private let selectors = [kAudioProcessPropertyIsRunning, kAudioProcessPropertyIsRunningInput,
                             kAudioProcessPropertyIsRunningOutput, kAudioProcessPropertyDevices]
    private func addListeners(_ obj: AudioObjectID) {
        for sel in selectors {
            var a = CA.address(sel, kAudioObjectPropertyScopeWildcard, kAudioObjectPropertyElementWildcard)
            AudioObjectAddPropertyListenerBlock(obj, &a, queue, listenerBlock)
        }
    }
    private func removeListeners(_ obj: AudioObjectID) {
        for sel in selectors {
            var a = CA.address(sel, kAudioObjectPropertyScopeWildcard, kAudioObjectPropertyElementWildcard)
            AudioObjectRemovePropertyListenerBlock(obj, &a, queue, listenerBlock)
        }
    }

    /// 诊断用：列出所有目标进程对象详情。
    func describe() -> String {
        watched.map { obj, info in
            let b = CA.string(obj, kAudioProcessPropertyBundleID) ?? "-"
            let i = CA.get(obj, kAudioProcessPropertyIsRunningInput, default: UInt32(0))
            let o = CA.get(obj, kAudioProcessPropertyIsRunningOutput, default: UInt32(0))
            return "  [\(info.app)] obj=\(obj) pid=\(info.pid) bundle=\(b) in=\(i) out=\(o)"
        }.sorted().joined(separator: "\n")
    }
}
