import AppKit
import CoreAudio
import IOKit.pwr_mgt

/// 给菜单栏显示用的状态快照。
struct UIState {
    var recordingApps: [String] = []   // 正在录的通话，按开始先后
    var warning: String?
    var memoOn = false          // 录音笔开着
    var memoProblem: String?    // 录音笔开着，但现在录不到声音

    var isRecording: Bool { !recordingApps.isEmpty || memoOn }

    /// 「正在录音：微信通话、腾讯会议通话和录音笔」。只有一个通话时不写名字
    var recordingLine: String {
        if recordingApps.count == 1, !memoOn { return "正在录音" }
        let names = recordingApps.map { "\($0)通话" } + (memoOn ? [Naming.memo] : [])
        return "正在录音：" + (names.count > 1 ? names.dropLast().joined(separator: "、") + "和" : "") + names.last!
    }
}

/// 通话判定状态机，每个软件各走各的（各有自己的录音器、结束计时、卡死检测），互不等待：
/// - 开始：目标软件的任一进程开始使用麦克风（IsRunningInput = 1）。
/// - 结束：该软件放开麦克风后，冷却窗口内没有再次使用，判定结束。
/// 全部由 Core Audio 属性回调驱动，只在冷却期挂一个一次性定时器。
///
/// 录音笔（用户点菜单开始和结束，只录麦克风）同样单独一份。
/// 几份录音可以同时进行，各自完整，谁先结束都不影响别的。
///
/// 线程：状态都只在 queue 上改。合并文件可能要几秒，放在 saveQueue 上，这段时间照样能开始录别的软件。
final class Controller {
    private let queue = DispatchQueue(label: "callrecorder.controller")
    private let saveQueue = DispatchQueue(label: "callrecorder.save", qos: .userInitiated)
    private var saving = 0                   // 还没合并保存完的录音有几份
    private let folderLock = NSLock()        // 建、删结果文件夹不同时做：删空的日期文件夹时，别的录音可能正要往里建
    private var config: Config               // 正在用的设置；录音期间不变
    private var latest: Config               // 最新保存的设置，通话都录完才换上
    private var monitor: ProcessMonitor!
    private var states: [String: AppAudioState] = [:]
    private var calls: [Call] = []           // 正在录的通话，按开始先后。一个软件最多一份
    private var paused = false               // 电脑要睡眠或程序要退出：不再开始录通话
    private var warnings: [String: Warning] = [:]  // 软件名 -> 它最近一次录音的问题
    private var permissionCheck: DispatchSourceTimer?   // 只在缺权限的感叹号挂着时运行
    private var ui = UIState()
    private let sleepGuard = SleepGuard()
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private static let stallInterval: Double = 10
    var onUIChange: ((UIState) -> Void)?
    /// 录音笔没能开始，或者一点声音都没录到：参数是给用户看的原因。在主线程调用
    var onMemoFailure: ((String) -> Void)?

    private static let memoApp = TargetApp(name: Naming.memo, bundleID: "", appPath: "")
    private var memo: Session?
    private var memoCheck: DispatchSourceTimer?    // 只在录音笔录音中运行
    private let memoSleepGuard = SleepGuard()
    private var sleepObservers: [NSObjectProtocol] = []

    private struct Session {
        let app: TargetApp
        let start: Date
        let dir: URL               // 本次通话的结果文件夹 <根>/YYYY-MM-DD/HH-mm-ss_软件/
        let recorder: Recorder
    }

    private enum Warning: Equatable {
        case startFailed(String)
        case noAudioPermission      // 权限打开后自动消失
        var text: String {
            switch self {
            case .startFailed(let why): "录音启动失败：\(why)"
            case .noAudioPermission: "请打开「系统音频录制」权限，才能录到对方的声音"
            }
        }
    }

    /// 一个软件正在录的通话
    private final class Call {
        let session: Session
        var cooldown: DispatchWorkItem?
        var idleSince: Date?                   // 进入冷却的时刻，用来算「有效通话时长」
        var stallCheck: DispatchSourceTimer?   // 检测录音设备卡死
        init(_ s: Session) { session = s }
    }

    init(config: Config) { self.config = config; latest = config }

    func start() {
        queue.async { self.recoverOrphans() }
        monitor = ProcessMonitor(targets: config.apps, queue: queue) { [weak self] s in self?.handle(s) }
        monitor.start()
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            calls.forEach(followMic)
            memoFollowMic()
        }
        defaultInputListener = block
        var addr = CA.address(kAudioHardwarePropertyDefaultInputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, block)
        // 睡前把所有录音收尾。系统会等这里做完再睡。不等软件自己放开麦克风：结束计时可能没走完就睡着了
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                queue.sync { self.finishAll(reason: "电脑睡眠") }
                saveQueue.sync {}
                // 万一没有收到醒来的通知，也要恢复。这个计时在睡眠时不走
                queue.asyncAfter(deadline: .now() + 30) { self.resume() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                queue.async { self.resume() }
            },
        ]
        Log.info("开始监听：\(config.apps.map { $0.name }.joined(separator: "、"))；冷却 \(Int(config.cooldownSeconds))s")
    }

    // MARK: - 菜单操作

    /// 用户改了设置。正在录通话时先记着，都录完再换上。
    func apply(_ c: Config) {
        queue.async {
            self.latest = c
            if self.calls.isEmpty { self.adoptLatest() } else { Log.info("设置已保存，正在录的通话结束后生效") }
        }
    }

    private func adoptLatest() {
        let appsChanged = latest.apps != config.apps
        config = latest
        if appsChanged {
            warnings = warnings.filter { w in config.apps.contains { $0.name == w.key } }
            Log.info("开始监听：\(config.apps.map { $0.name }.joined(separator: "、"))")
            monitor.retarget(config.apps)
        }
    }

    /// 此刻有没有在录音（含挂断后的等待和收尾）。界面状态会晚一点到，更新要替换程序前用这个确认
    var isRecording: Bool { queue.sync { !calls.isEmpty || memo != nil || saving > 0 } }

    /// 退出前同步收尾，保证所有录音的文件完整。
    func shutdown() {
        queue.sync { self.finishAll(reason: "程序退出") }
        saveQueue.sync {}
    }

    /// 睡眠、退出前：结束所有录音，并且不再开始新的（这时软件多半还在用麦克风）
    private func finishAll(reason: String) {
        paused = true
        for c in calls { finish(c, reason: reason) }
        finishMemo(reason: reason)
    }

    private func resume() {
        guard paused else { return }
        paused = false
        evaluate()
    }

    // MARK: - 录音笔

    func startMemo() { queue.async { self.beginMemo() } }
    func stopMemo() { queue.async { self.finishMemo(reason: "用户结束") } }

    private func beginMemo() {
        guard memo == nil else { return }
        let now = Date()
        let s: Session
        do {
            guard CA.defaultInputDevice != kAudioObjectUnknown else { throw MemoError.noMic }
            s = try open(Self.memoApp, start: now, processObjects: [], micOnly: true)
        } catch {
            Log.error("录音笔启动失败：\(error)")
            failMemo((error as? MemoError)?.message ?? ((error as? RecorderError)?.isAudio == true
                ? "麦克风打不开。请检查麦克风有没有接好，再点一次「录音笔」。" : "录音文件写不进去。请检查磁盘空间，以及「设置…」里保存录音的文件夹。"))
            return
        }
        memo = s
        memoSleepGuard.hold(reason: "CallRecorder is recording a voice memo")
        startMemoCheck(s.recorder)
        ui.memoOn = true
        publish()
    }

    /// 建结果文件夹并开始录。没录起来就不留任何东西
    private func open(_ app: TargetApp, start: Date, processObjects: [AudioObjectID], micOnly: Bool = false) throws -> Session {
        let dir: URL = try folderLock.withLock {
            let d = Naming.sessionDir(root: config.rootURL, start: start, app: app.name)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            return d
        }
        let temp = dir.appendingPathComponent(Naming.segmentsDir)
        let rec = Recorder(segmentDir: temp, segmentSeconds: config.segmentMinutes * 60, bitrate: config.bitrate,
                           processObjects: processObjects, micOnly: micOnly)
        do { try rec.start() } catch {
            _ = rec.stop()
            removeFolder(dir)
            throw error
        }
        Log.info("开始录音：\(app.name) -> \(temp.path)")
        return Session(app: app, start: start, dir: dir, recorder: rec)
    }

    private enum MemoError: Error {
        case noMic
        var message: String { "没有找到麦克风。请接上麦克风，再点一次「录音笔」。" }
    }

    /// 每 5 秒看一次录音笔是不是真的在录：
    /// - 没有数据：重建录音设备。从头到尾一点都没录到，重建一次还不行，就停下来告诉用户，不假装在录；
    ///   录到过的不停，已经录下的都在，接着重试，菜单上写明现在录不到。
    /// - 有数据，但 15 秒里全是静音（例如选中了没有声音的虚拟设备）：接着录，菜单上提醒。
    private func startMemoCheck(_ rec: Recorder) {
        var last: Int64 = 0, stalls = 0, checks = 0
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 5, repeating: 5, leeway: .milliseconds(500))
        t.setEventHandler { [weak self] in
            guard let self, memo?.recorder === rec else { return }
            memoFollowMic()   // 换麦克风时系统的回调偶尔会漏，这里补一次
            let now = rec.framesWritten
            stalls = now == last ? stalls + 1 : 0
            last = now
            checks += 1
            if stalls >= 2, now == 0 { return finishMemo(reason: "麦克风没有数据") }
            if stalls > 0 { rec.restartIO() }
            setMemoProblem(stalls >= 2 ? "录音笔现在录不到声音，请检查麦克风。已经录下的不会丢"
                : checks >= 3 && rec.micPeakSoFar == 0 ? "录音笔没有听到任何声音，请检查麦克风" : nil)
        }
        t.resume()
        memoCheck = t
    }

    private func setMemoProblem(_ p: String?) {
        guard p != ui.memoProblem else { return }
        ui.memoProblem = p
        if let p { Log.error(p); Notifier.post(p + "。") } else { Log.info("录音笔恢复正常") }
        publish()
    }

    /// 录音笔跟着系统默认麦克风走（插拔、连上蓝牙耳机、在系统设置里换）
    private func memoFollowMic() {
        guard let m = memo else { return }
        m.recorder.switchMic(to: CA.defaultInputDevice)
    }

    private func finishMemo(reason: String) {
        guard let m = memo else { return }
        memo = nil
        memoCheck?.cancel(); memoCheck = nil
        memoSleepGuard.release()
        ui.memoOn = false
        ui.memoProblem = nil
        let r = m.recorder.stop(), end = Date()
        Log.info("停止录音（\(reason)）：\(Naming.memo) 文件时长 \(Int(r.seconds))s 峰值 麦克风=\(Naming.db(r.micPeak)) 丢弃帧=\(r.droppedFrames)")
        // 用户主动录的，再短也保存。一点数据都没有才算没录上
        if r.seconds == 0 {
            removeFolder(m.dir)
            failMemo("麦克风没有送来声音，这次没有录上。请检查麦克风，再点一次「录音笔」。")
            publish()
        } else {
            save(dir: m.dir, app: m.app, start: m.start, end: end, active: r.seconds, result: r, reason: reason)
        }
    }

    private func failMemo(_ why: String) {
        DispatchQueue.main.async { self.onMemoFailure?(why) }
    }

    // MARK: - 状态机

    private func handle(_ s: [String: AppAudioState]) {
        let desc = s.keys.sorted().map { k in "\(k)[in=\(s[k]!.inputRunning ? 1 : 0) out=\(s[k]!.outputRunning ? 1 : 0)]" }
        Log.info("状态：" + desc.joined(separator: " "))
        states = s
        evaluate()
    }

    private func evaluate() {
        for app in config.apps {
            let st = states[app.name] ?? AppAudioState()
            if let c = calls.first(where: { $0.session.app.name == app.name }) {
                update(c, st)
            } else if st.inputRunning, !paused {
                begin(app, st)
            }
        }
    }

    private func update(_ c: Call, _ st: AppAudioState) {
        let name = c.session.app.name
        if !st.processObjects.isEmpty { c.session.recorder.updateProcesses(st.processObjects) }
        followMic(c)
        if st.inputRunning {
            if c.cooldown != nil { Log.info("\(name) 恢复使用麦克风，取消结束计时") }
            c.cooldown?.cancel(); c.cooldown = nil; c.idleSince = nil
        } else if c.cooldown == nil {
            c.idleSince = Date()
            Log.info("\(name) 放开麦克风，\(Int(config.cooldownSeconds))s 后无恢复则结束")
            let item = DispatchWorkItem { [weak self, weak c] in
                guard let self, let c else { return }
                finish(c, reason: "冷却到期")
                evaluate()   // 换上新设置后，或者之前没录起来的软件，可能正在通话
            }
            c.cooldown = item
            queue.asyncAfter(deadline: .now() + config.cooldownSeconds, execute: item)
        }
    }

    /// 只在软件确实在用某个输入设备时跟随它。
    /// 软件放开麦克风（冷却期）时它的输入设备列表为空，这时保持原麦克风不动：
    /// 否则会退回系统默认输入，把用户正在听歌的蓝牙耳机拉进 HFP 通话模式。
    private func followMic(_ c: Call) {
        let objs = states[c.session.app.name]?.processObjects ?? []
        guard !Recorder.appInputs(objs).isEmpty else { return }
        let mic = Recorder.pickMic(for: objs)
        if mic != c.session.recorder.micDevice { c.session.recorder.switchMic(to: mic) }
    }

    private func begin(_ app: TargetApp, _ st: AppAudioState) {
        do {
            let c = Call(try open(app, start: Date(), processObjects: st.processObjects))
            calls.append(c)
            sleepGuard.hold(reason: "CallRecorder is recording a call (\(app.bundleID))")
            startStallCheck(c)
        } catch {
            warnings[app.name] = .startFailed("\(error)")
            Log.error("开始录音失败：\(app.name) \(error)")
        }
        publish()
    }

    /// 录音设备卡死检测（实测：录音器和别的程序同时启动同一个麦克风时，聚合设备可能长时间不出数据，
    /// 对方程序也跟着卡住；销毁聚合设备后两边都恢复）。每 10 秒看一次帧数有没有前进，没前进就重建聚合设备。
    private func startStallCheck(_ c: Call) {
        let rec = c.session.recorder
        var last: Int64 = 0   // 开录 10 秒还一帧没有也算卡死
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + Controller.stallInterval, repeating: Controller.stallInterval)
        t.setEventHandler {
            let now = rec.framesWritten
            if now == last { rec.restartIO() }
            last = now
        }
        t.resume()
        c.stallCheck = t
    }

    private func finish(_ c: Call, reason: String) {
        guard let i = calls.firstIndex(where: { $0 === c }) else { return }
        calls.remove(at: i)
        c.stallCheck?.cancel()
        c.cooldown?.cancel()
        let s = c.session, activeEnd = c.idleSince ?? Date()
        defer { if calls.isEmpty { adoptLatest() } }
        if calls.isEmpty { sleepGuard.release() }
        let r = s.recorder.stop()
        let end = Date()
        let seconds = r.seconds
        let active = activeEnd.timeIntervalSince(s.start)   // 不含冷却尾巴
        // 误触发按「实际写进文件的音频」判断，不按事件时间：录音设备没出数据时（实测设备抢占卡住），
        // 事件时间可能很长，文件里却几乎没有音频。实际音频 = 文件时长 - 冷却尾巴（冷却期也在写）。
        let tail = max(0, end.timeIntervalSince(activeEnd))
        let audioActive = max(0, seconds - tail)
        Log.info("停止录音（\(reason)）：\(s.app.name) 文件时长 \(Int(seconds))s 有效通话 \(Int(active))s 峰值 麦克风=\(Naming.db(r.micPeak)) 对方=\(Naming.db(r.remotePeak)) 丢弃帧=\(r.droppedFrames)")
        if audioActive < config.minDurationSeconds {
            discard(s.dir, config, reason: String(format: "实际音频 %.1fs（文件 %.1fs，冷却尾巴 %.1fs，事件时长 %.0fs）", audioActive, seconds, tail, active))
            publish()
            return
        }
        warnings[s.app.name] = nil
        if r.remotePeak == 0 && seconds > 30 { remoteSilent(s.app.name) }
        save(dir: s.dir, app: s.app, start: s.start, end: end, active: active, result: r, reason: reason)
    }

    /// 对方全程没有声音。权限没打开才挂感叹号；否则多半是对方没说话或没到场，只通知一次
    private func remoteSilent(_ app: String) {
        let permission = Permissions.audioCapture
        let text: String
        switch permission {
        case .denied?, .unknown?:
            warnings[app] = .noAudioPermission
            return
        case .granted?: text = "本次\(app)通话没有录到对方的声音。录音和逐字稿照常生成。"
        case nil: text = "本次\(app)通话没有录到对方的声音。录音和逐字稿照常生成。如果对方当时说过话，请检查「系统音频录制」权限。"
        }
        Log.info("通知：\(text)")
        Notifier.post(text)
    }

    /// 缺权限的感叹号挂着时，每 5 秒查一次权限，打开了就撤掉。系统没有公开的权限变化通知
    private func watchPermission() {
        guard warnings.values.contains(.noAudioPermission) else {
            permissionCheck?.cancel(); permissionCheck = nil
            return
        }
        guard permissionCheck == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 5, repeating: 5, leeway: .seconds(1))
        t.setEventHandler { [weak self] in
            guard let self, Permissions.audioCapture == .granted else { return }
            Log.info("系统音频录制权限已打开，撤掉提示")
            warnings = warnings.filter { $0.value != .noAudioPermission }
            publish()
        }
        t.resume()
        permissionCheck = t
    }

    /// 在 saveQueue 上一份接一份地合并保存，存好后刷新界面。用录音时的设置
    private func save(dir: URL, app: TargetApp, start: Date, end: Date, active: Double?, result r: Recorder.Result?, reason: String) {
        saving += 1
        saveQueue.async { [config] in
            self.merge(config, dir: dir, app: app, start: start, end: end, active: active, result: r, reason: reason)
            self.queue.async { self.saving -= 1; self.publish() }
        }
    }

    /// 结果文件夹里的分段目录 → 合并成正式 m4a（不重新编码）→ 删除分段 → 入转写队列（录音信息记在任务里）→ 触发回调。
    /// 结果文件夹里只有录音和之后的逐字稿 txt，没有用户看得到的 .json。
    private func merge(_ config: Config, dir: URL, app: TargetApp, start: Date, end: Date, active: Double?, result r: Recorder.Result?, reason: String) {
        let temp = dir.appendingPathComponent(Naming.segmentsDir)
        let staging = dir.appendingPathComponent(".合并中.m4a")
        let fm = FileManager.default
        let mixed = fm.fileExists(atPath: temp.appendingPathComponent(SegmentWriter.mixedMark).path)
        let seconds: Double
        do {
            seconds = try Remux.mergeSegments(in: temp, to: staging)
        } catch RecorderError.noAudio {
            discard(dir, config, reason: "实际音频 0s（分段里没有任何音频）")
            return
        } catch {
            Log.error("合并分段失败，保留原始分段目录 \(temp.path)：\(error)")
            return
        }
        // 异常退出后恢复的录音没有冷却信息，按合并后的实际时长判断
        if active == nil, app != Self.memoApp, seconds < config.minDurationSeconds {
            discard(dir, config, reason: String(format: "恢复出的实际音频 %.1fs", seconds))
            return
        }
        let finalURL = Naming.uniqueURL(dir: dir, base: Naming.fileBase(start: start, app: app.name, seconds: seconds), ext: "m4a")
        do {
            try fm.moveItem(at: staging, to: finalURL)
            try fm.removeItem(at: temp)
        } catch { Log.error("重命名失败：\(error)") }
        let meta = Meta(audioFile: finalURL.path, app: app.name, bundleID: app.bundleID,
                        start: Naming.iso(start), end: Naming.iso(end), durationSeconds: Int(seconds.rounded()),
                        activeSeconds: Int((active ?? seconds).rounded()),
                        sampleRate: 48000, channels: 2,
                        mixed: mixed,
                        micDevice: r?.micDeviceName ?? "未知", micDeviceChanges: r?.deviceChanges ?? 0,
                        micPeakDb: r.map { Naming.db($0.micPeak) } ?? "未知",
                        remotePeakDb: app == Self.memoApp ? "不录" : r.map { Naming.db($0.remotePeak) } ?? "未知",
                        stopReason: reason,
                        transcriptDir: dir.path)
        Log.info("录音已保存：\(finalURL.path)（\(Int(seconds))s）")
        // 还没装模型也入队，装好后接着转。转写在单独的程序里做，录音程序不常驻这些工作
        let job = Queue.enqueue(audio: finalURL, app: app.name, meta: meta, notify: true)
        runHook(config.onFinishedCommand, audio: finalURL, job: job)
        DispatchQueue.main.async { Transcriber.kick() }
    }

    /// 误触发 / 没有音频：删掉整个结果文件夹（不送转写）
    private func discard(_ dir: URL, _ config: Config, reason: String) {
        removeFolder(dir)
        Log.info("\(reason) 不足 \(Int(config.minDurationSeconds))s，视为误触发，已删除 \(dir.lastPathComponent)")
    }

    /// 删掉一次录音的结果文件夹；日期文件夹空了也删
    private func removeFolder(_ dir: URL) {
        folderLock.lock(); defer { folderLock.unlock() }
        let fm = FileManager.default
        try? fm.removeItem(at: dir)
        let day = dir.deletingLastPathComponent()
        if (try? fm.contentsOfDirectory(atPath: day.path))?.isEmpty == true { try? fm.removeItem(at: day) }
    }

    /// 启动时恢复上次异常退出（崩溃、断电）留下的录音：扫描 <根>/YYYY-MM-DD/HH-mm-ss_软件/.录音中/。
    private func recoverOrphans() {
        let fm = FileManager.default
        guard let days = try? fm.contentsOfDirectory(at: config.rootURL, includingPropertiesForKeys: nil) else { return }
        for day in days {
            guard let dirs = try? fm.contentsOfDirectory(at: day, includingPropertiesForKeys: nil) else { continue }
            for dir in dirs {
                let seg = dir.appendingPathComponent(Naming.segmentsDir)
                guard fm.fileExists(atPath: seg.path),
                      let (start, name) = Naming.parseSessionDir(day: day.lastPathComponent, name: dir.lastPathComponent) else { continue }
                // 同一秒重名的文件夹带 _2 后缀：按前缀认回原软件
                let app = (config.apps + [Self.memoApp]).first { name == $0.name || name.hasPrefix($0.name + "_") }
                    ?? TargetApp(name: name, bundleID: "", appPath: "")
                let end = (try? fm.contentsOfDirectory(at: seg, includingPropertiesForKeys: [.contentModificationDateKey]))?
                    .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max() ?? Date()
                Log.info("发现上次未正常结束的录音，恢复：\(day.lastPathComponent)/\(dir.lastPathComponent)")
                save(dir: dir, app: app, start: start, end: end, active: nil, result: nil, reason: "异常退出后恢复")
            }
        }
    }

    /// 下一阶段接转写的出口：录音完成后执行用户配置的命令。
    private func runHook(_ command: String, audio: URL, job: URL?) {
        let cmd = command.trimmingCharacters(in: .whitespaces)
        guard !cmd.isEmpty else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", cmd]
        var env = ProcessInfo.processInfo.environment
        env["CALLREC_AUDIO"] = audio.path
        env["CALLREC_META"] = job?.path   // 转写任务文件，录音信息在 meta 字段
        p.environment = env
        do { try p.run(); Log.info("已触发完成回调：\(cmd)") } catch { Log.error("完成回调执行失败：\(error)") }
    }

    private func publish() {
        ui.recordingApps = calls.map { $0.session.app.name }
        ui.warning = config.apps.lazy.compactMap { self.warnings[$0.name]?.text }.first
        watchPermission()
        let snapshot = ui
        DispatchQueue.main.async { self.onUIChange?(snapshot) }
    }
}

/// 录音信息。现在记在转写任务里（TranscribeJob.meta）；0.5.2 及更早写在录音旁边的同名 .json，旧文件只读不改。
struct Meta: Codable {
    var audioFile: String
    var app: String
    var bundleID: String
    var start: String
    var end: String
    var durationSeconds: Int
    var activeSeconds: Int      // 有效通话时长（不含结尾冷却）
    var sampleRate: Int
    var channels: Int
    var mixed: Bool?            // true = 两个声道都是双方的声音；没有或 false = 0.3 及更早的录音，左本人、右对方
    var micDevice: String
    var micDeviceChanges: Int
    var micPeakDb: String
    var remotePeakDb: String
    var stopReason: String
    var transcriptDir: String   // 逐字稿所在文件夹（就是录音所在的结果文件夹）

    /// 0.5.2 及更早：录音旁边的同名 json
    static func load(_ audio: URL) -> Meta? {
        (try? Data(contentsOf: audio.deletingPathExtension().appendingPathExtension("json")))
            .flatMap { try? JSONDecoder().decode(Meta.self, from: $0) }
    }
}

/// 录音期间阻止系统「闲置睡眠」（不影响屏幕熄灭；合盖睡眠无法阻止）。
final class SleepGuard {
    private var id: IOPMAssertionID = 0
    func hold(reason: String) {
        guard id == 0 else { return }
        let st = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                             IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        if st != kIOReturnSuccess { Log.error("阻止闲置睡眠失败：\(st)"); id = 0 }
    }
    func release() {
        guard id != 0 else { return }
        IOPMAssertionRelease(id)
        id = 0
    }
}
