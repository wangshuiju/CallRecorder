import Foundation

/// 转写任务。一个录音一个文件：<工作目录>/jobs/<录音名>.json（别的录音占了这个名字就加 _2）。同一个录音只入队一次。
/// 0.4.2 及更早的任务文件多几个字段，读的时候忽略。0.5.2 及更早的没有 meta，录音信息在录音旁边的同名 .json 里。
struct TranscribeJob: Codable {
    var audio: String
    var app: String
    var recordedAt: Date             // 录音结束（文件落盘）时刻
    var status = "pending"           // pending / done / failed / skipped（旧版留下、用户没让转的）
    var attempts = 0                 // 连续几次没有进展
    var lastError: String?
    var doneAt: Date?
    var outputs: [String] = []       // 写逐字稿之前先记下来：只覆盖自己写过的文件
    var notify: Bool?                // true = 结果还没通知用户。一个录音只通知一次
    var meta: Meta?                  // 录音信息，写逐字稿开头的会议基础信息用。不再放在用户的文件夹里
}

/// 转写队列。录音程序（入队、看状态）和转写程序（逐个处理）共用。
enum Queue {
    static let workDir = Config.dir.appendingPathComponent("transcribe")
    private static let jobsDir = workDir.appendingPathComponent("jobs")

    private static let enc: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601; return e
    }()
    private static let dec: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    static func base(_ audio: URL) -> String { audio.deletingPathExtension().lastPathComponent }
    /// 要写的逐字稿：<录音名>_逐字稿.txt（会议基础信息在开头）
    static func transcript(_ audio: URL) -> URL { named(audio, "_逐字稿")[0] }
    /// 录音旁边有没有逐字稿。0.5.2 及更早还写 _逐字稿.md，更早的版本用录音同名的 .txt / .md，都认
    static func hasTranscript(_ audio: URL) -> Bool {
        (named(audio, "_逐字稿") + named(audio, "")).contains { FileManager.default.fileExists(atPath: $0.path) }
    }
    private static func named(_ audio: URL, _ suffix: String) -> [URL] {
        let stem = audio.deletingPathExtension().path + suffix
        return ["txt", "md"].map { URL(fileURLWithPath: "\(stem).\($0)") }
    }

    /// 返回新写的任务文件；这个录音已经在队列里时返回 nil。
    /// 不同文件夹里的录音可能同名（例：同一分钟里挂断又重拨，两通都是 1min），任务文件加 _2 区分，后一通照样转
    @discardableResult
    static func enqueue(audio: URL, app: String, meta: Meta?, notify: Bool) -> URL? {
        var file = jobsDir.appendingPathComponent(base(audio) + ".json"), i = 2
        while FileManager.default.fileExists(atPath: file.path) {
            if load(file)?.audio == audio.path { return nil }
            file = jobsDir.appendingPathComponent("\(base(audio))_\(i).json"); i += 1
        }
        save(TranscribeJob(audio: audio.path, app: app, recordedAt: Date(), notify: notify, meta: meta), to: file)
        Log.info("转写入队：\(audio.lastPathComponent)")
        return file
    }

    private static func load(_ url: URL) -> TranscribeJob? {
        (try? Data(contentsOf: url)).flatMap { try? dec.decode(TranscribeJob.self, from: $0) }
    }

    static func save(_ job: TranscribeJob, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: jobsDir, withIntermediateDirectories: true)
            try enc.encode(job).write(to: url, options: .atomic)
        } catch { Log.error("转写：任务文件写入失败 \(url.lastPathComponent)：\(error)") }
    }

    /// 全部任务，按录音时间从早到晚
    static func jobs() -> [(url: URL, job: TranscribeJob)] {
        ((try? FileManager.default.contentsOfDirectory(at: jobsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { u in load(u).map { (u, $0) } }
            .sorted { $0.1.recordedAt < $1.1.recordedAt }
    }

    /// 没转成的录音全部重来一轮。
    static func retryFailed() {
        for (url, var job) in jobs() where job.status == "failed" {
            job.status = "pending"; job.attempts = 0; job.lastError = nil
            save(job, to: url)
        }
    }

    /// 接手 0.4.2 及更早的队列。since 是旧版自动转写的打开时间：打开期间排了队、还没转成的，装好模型后接着转；
    /// 更早的、或者旧版已经关掉自动转写的，不转。已经转好的不动。
    static func adoptOld(since: Date?) {
        for (url, var job) in jobs() where job.status != "done" {
            let wanted = since.map { job.recordedAt >= $0 } ?? false
            job.status = wanted ? "pending" : "skipped"
            job.attempts = 0; job.lastError = nil; job.notify = wanted
            job.outputs = []   // 录音旁边现有的逐字稿都不是新版写的，不能覆盖
            save(job, to: url)
            Log.info("升级：旧版没转成的录音 \(url.deletingPathExtension().lastPathComponent)\(wanted ? "，装好模型后接着转" : "，不转")")
        }
    }
}

/// 录音程序这一侧：启动转写程序和模型下载，给菜单提供状态。都在主线程用。
/// 真正的活在另一个可执行文件「小望听听转写」里做（源码在 Asr/），做完就退出。
/// 引擎约 20 MB，放进录音程序会增加它的空闲内存（实测约 2 MB），所以分开。
enum Transcriber {
    enum ModelState: Equatable {
        case missing
        case installing(Install)
        case failed(String)
        case ready
    }

    enum Install: Equatable { case downloading(Int64), verifying, configuring }   // 已下字节数；下载程序说的原样照搬

    /// 模型状态变了就调用。引导窗口开着时用
    static var onModelChange: (() -> Void)?

    /// 转写程序或下载程序结束时调用。在线更新要等它们结束
    static var onIdle: (() -> Void)?

    /// 转写程序启动或结束时调用。菜单栏图标跟着变
    static var onWorkerChange: (() -> Void)?

    private static var worker: Process? { didSet { onWorkerChange?(); if worker == nil { onIdle?() } } }
    private static var installer: Process? { didSet { if installer == nil { onIdle?() } } }
    private static var install = Install.downloading(0)
    private static var installProblem: String?
    private static var kickAgain = false

    static var model: ModelState {
        if installer != nil { return .installing(install) }
        return Model.isReady ? .ready : installProblem.map { .failed($0) } ?? .missing
    }

    static var isRunning: Bool { worker != nil }
    /// 没转成的录音有几个。录音已经被用户删掉的不算
    static var failedCount: Int { Queue.jobs().filter { $0.job.status == "failed" && FileManager.default.fileExists(atPath: $0.job.audio) }.count }

    // MARK: 转写

    /// 程序启动时：上次退出前没来得及通知的补上，没转完的接着转
    static func start() { announce(); kick() }

    /// 有待转写的录音就启动转写程序。平时没有定时器：录完、装好模型、程序启动时各叫一次。
    static func kick() {
        guard worker == nil else { kickAgain = true; return }
        guard Model.isReady, Queue.jobs().contains(where: { $0.job.status == "pending" }) else { return }
        // 转写程序每处理完一个录音打一行，读到就通知用户
        let out = Pipe()
        out.fileHandleForReading.readabilityHandler = { h in
            if h.availableData.isEmpty { h.readabilityHandler = nil }
            DispatchQueue.main.async { announce() }
        }
        worker = launch("--transcribe", output: out) { p in
            worker = nil
            let code = p.terminationReason == .exit ? p.terminationStatus : -p.terminationStatus
            let again = kickAgain
            kickAgain = false
            switch code {
            case WorkerExit.ok: if again { kick() }
            case WorkerExit.busy: DispatchQueue.main.asyncAfter(deadline: .now() + 60) { kick() }
            case WorkerExit.badModel:
                installProblem = "模型文件损坏"
                Notifier.post("语音转文字模型坏了，请点菜单重新安装。录音照常保存，装好后接着转。")
            default:   // 崩溃或被系统结束：从断点接着转。同一处连续 3 次没有进展，转写程序会把它标为失败
                Log.error("转写程序意外退出（\(code)），10 秒后接着转")
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { kick() }
            }
        }
    }

    /// 把处理完、还没说过的结果告诉用户：成功和失败各说一次
    private static func announce() {
        for (url, var job) in Queue.jobs() where job.notify == true && (job.status == "done" || job.status == "failed") {
            job.notify = false
            Queue.save(job, to: url)
            let audio = URL(fileURLWithPath: job.audio)
            let call = "\(Naming.spoken(Naming.start(of: job))) 的\(job.app)\(job.app == Naming.memo ? "录音" : "通话")"
            Notifier.post(job.status == "done" ? "\(call)，逐字稿已经转好，请查看。" : "\(call)，没有转成文字：\(job.lastError ?? "原因不明")。录音已经保存，可以在菜单里重试。",
                          folder: audio.deletingLastPathComponent())
        }
    }

    // MARK: 模型

    /// 返回 false = 没能开始
    static func installModel() -> Bool {
        guard installer == nil else { return false }
        install = .downloading(0); installProblem = nil
        let out = Pipe()
        guard let p = launch("--install-model", output: out) else { installProblem = "下载程序启动不了"; return false }
        installer = p
        // 进度和失败原因从管道里读；读到头就是下载程序结束了
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; p.waitUntilExit() }
            DispatchQueue.main.async {
                for l in String(decoding: d, as: UTF8.self).split(separator: "\n") {
                    if l.hasPrefix("GOT "), let n = Int64(l.dropFirst(4)) { install = .downloading(n) }
                    if l == "VERIFY" { install = .verifying }
                    if l == "CONFIGURE" { install = .configuring }
                    if l.hasPrefix("ERROR ") { installProblem = String(l.dropFirst(6)) }
                }
                guard d.isEmpty else { onModelChange?(); return }
                installer = nil
                defer { onModelChange?() }
                if p.terminationStatus == 0, Model.isReady {
                    installProblem = nil
                    Notifier.post("语音转文字模型装好了。以后录完自动转成文字。")
                    return kick()
                }
                let reason = installProblem ?? "下载程序意外退出"
                installProblem = reason
                Notifier.post("语音转文字模型没有装好：\(reason)。点菜单可以重试。")
            }
        }
        return true
    }

    // MARK: 子进程

    private static func launch(_ arg: String, output: Pipe? = nil, ended: @escaping (Process) -> Void = { _ in }) -> Process? {
        let p = Process()
        p.executableURL = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("小望听听转写")
        p.arguments = [arg]
        if let output { p.standardOutput = output }
        p.terminationHandler = { p in DispatchQueue.main.async { ended(p) } }
        do { try p.run(); return p } catch { Log.error("启动转写程序失败：\(error)"); return nil }
    }
}

/// 转写程序的退出码
enum WorkerExit {
    static let ok: Int32 = 0         // 队列处理完了（没转成的记在任务里）
    static let badModel: Int32 = 3
    static let busy: Int32 = 75      // 另一个转写程序正在跑
}
