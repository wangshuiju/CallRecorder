import AppKit

// MARK: - 可插拔转写引擎

/// 转写结果（与引擎无关的统一格式），由 TranscriptWriter 渲染成 md / txt。
struct Transcript {
    struct Paragraph { var speaker: String; var startMs: Int; var text: String }
    struct Section { var title: String; var items: [String] }
    var engine: String
    var link: String?            // 在引擎里查看原记录的地址
    var durationSeconds: Int?
    var paragraphs: [Paragraph]
    var sections: [Section]      // 摘要、要点、待办等，按显示顺序
    var notes: [String] = []     // 例如「部分摘要还在生成」
}

enum EngineErrorKind: String, Codable {
    case needLogin   // 需要用户重新登录：停止重试，提醒
    case egoMissing  // 没装 ego 浏览器
    case browser     // ego 浏览器没开 / 连不上：稍后重试
    case network     // 网络或接口临时失败：稍后重试
    case timeout     // 等转写超时：保留记录 ID，下次只续等，不重复上传
    case failed      // 其它失败：有限次重试，超过上限标为失败
    case stopped     // 转写中途用户关掉了自动转写
}

struct EngineError: Error { var kind: EngineErrorKind; var message: String }

/// 一次转写请求。resume 是上次已拿到的引擎记录（如听悟 transId），有它就不再上传。
struct EngineRequest {
    var audio: URL
    var showName: String
    var multiSpeaker: Bool       // 多人会议（区分多个说话人）还是 1 对 1 通话
    var resume: EngineProgress?
    var progressURL: URL         // 引擎拿到记录 ID 后立即写这里，崩溃后可续
}

struct EngineProgress: Codable { var transId: String; var stage: String }

protocol TranscriptionEngine {
    var name: String { get }
    /// 检查转写条件（开启自动转写时、每轮转写前都用它）；不满足就抛 EngineError，kind 说明缺哪一项。
    /// signIn：条件满足后顺便做当天签到领额度，返回是否签到成功。
    @discardableResult
    func prepare(signIn: Bool) throws -> Bool
    func transcribe(_ req: EngineRequest) throws -> Transcript
}

/// 以后接商用接口（如阿里云百炼 paraformer）：实现 TranscriptionEngine，在这里按名字返回即可。
enum Engines {
    static func make(_ config: Config) -> TranscriptionEngine? {
        switch config.transcribeEngine {
        case "tingwu-web": return TingwuWebEngine(config: config)
        default: return nil
        }
    }
}

/// ego 浏览器这个 App（命令行工具的位置在 Config.egoBrowserPath）
enum Ego {
    static let bundleID = ProcessInfo.processInfo.environment["CALLREC_EGO_BUNDLE_ID"] ?? "com.citrolabs.ego.lite"
    static var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

    /// 在 ego 浏览器里打开网址；page 为空只打开浏览器
    static func open(_ page: String? = nil) {
        guard let app = appURL else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        if let u = page.flatMap({ URL(string: $0) }) { NSWorkspace.shared.open([u], withApplicationAt: app, configuration: cfg) }
        else { NSWorkspace.shared.openApplication(at: app, configuration: cfg) }
    }
}

// MARK: - 听悟网页版引擎

/// 借用户已登录的 ego 浏览器会话调用听悟网页版接口（脚本见 Resources/tingwu-web.js）。
/// 不读、不存 Cookie 和密码；只在专用文件夹里新建记录。每次运行结束即关闭任务空间，浏览器里不留常驻页面。
struct TingwuWebEngine: TranscriptionEngine {
    let config: Config
    var name: String { "tingwu-web" }

    private var scriptURL: URL {
        if let s = ProcessInfo.processInfo.environment["CALLREC_TINGWU_SCRIPT"] { return URL(fileURLWithPath: s) }
        return Bundle.main.resourceURL!.appendingPathComponent("tingwu-web.js")
    }

    func prepare(signIn: Bool) throws -> Bool {
        do {
            let r = try run(job: ["op": "check", "signIn": signIn], timeout: 180)
            if let e = r["signInError"] as? String { Log.error("转写：签到失败：\(e)") }
            return r["signedIn"] as? Bool ?? false
        } catch let e as EngineError where e.kind == .timeout {
            throw EngineError(kind: .browser, message: "ego 浏览器 3 分钟没有响应")
        }
    }

    func transcribe(_ req: EngineRequest) throws -> Transcript {
        let out = Transcriber.workDir.appendingPathComponent("raw/\(req.showName).tingwu.json")
        try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        var job: [String: Any] = [
            "op": "transcribe", "folderName": config.tingwuFolder, "audio": req.audio.path,
            "showName": req.showName, "roleSplitNum": req.multiSpeaker ? 0 : 2,
            "progressPath": req.progressURL.path, "outPath": out.path,
            "waitSeconds": Int(config.transcribeWaitMinutes * 60),
        ]
        if let r = req.resume { job["transId"] = r.transId; job["stage"] = r.stage }
        _ = try run(job: job, timeout: config.transcribeWaitMinutes * 60 + 600, stopWhenOff: true)
        let data = try Data(contentsOf: out)
        return try Self.parse(data)
    }

    /// 运行 `ego-browser nodejs`，脚本前拼一行 `const JOB = …;`，读最后一行 RESULT。
    /// stopWhenOff：运行中用户关掉自动转写就立即中止。
    private func run(job: [String: Any], timeout: Double, stopWhenOff: Bool = false) throws -> [String: Any] {
        if let fake = ProcessInfo.processInfo.environment["CALLREC_FAKE_ENGINE_ERROR"],
           let kind = EngineErrorKind(rawValue: fake) {
            throw EngineError(kind: kind, message: "（测试注入）\(fake)")
        }
        let ego = (config.egoBrowserPath as NSString).expandingTildeInPath
        guard FileManager.default.isExecutableFile(atPath: ego) else {
            throw Ego.appURL == nil
                ? EngineError(kind: .egoMissing, message: "没有安装 ego 浏览器")
                : EngineError(kind: .browser, message: "ego 浏览器装了但还没启用过（找不到 \(ego)）")
        }
        let jobJSON = String(data: try JSONSerialization.data(withJSONObject: job), encoding: .utf8)!
        let script = "const JOB = \(jobJSON);\n" + (try String(contentsOf: scriptURL, encoding: .utf8))

        let p = Process()
        p.executableURL = URL(fileURLWithPath: ego)
        p.arguments = config.egoServerName.isEmpty ? ["nodejs"] : ["--ego-server-name=\(config.egoServerName)", "nodejs"]
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = outPipe
        var output = Data()
        let lock = NSLock()
        outPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            lock.lock(); output.append(d); lock.unlock()
        }
        do { try p.run() } catch { throw EngineError(kind: .browser, message: "启动 ego-browser 失败：\(error)") }
        inPipe.fileHandleForWriting.write(script.data(using: .utf8)!)
        try? inPipe.fileHandleForWriting.close()

        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        let deadline = Date().addingTimeInterval(timeout)
        while done.wait(timeout: .now() + 2) == .timedOut {
            let off = stopWhenOff && Config.read().autoTranscribeSince == nil
            guard off || Date() > deadline else { continue }
            p.terminate()
            _ = done.wait(timeout: .now() + 10)
            throw off ? EngineError(kind: .stopped, message: "自动转写已关闭")
                      : EngineError(kind: .timeout, message: "转写脚本运行超过 \(Int(timeout))s，已中止")
        }
        outPipe.fileHandleForReading.readabilityHandler = nil
        lock.lock(); output.append(outPipe.fileHandleForReading.readDataToEndOfFile()); lock.unlock()
        let text = String(decoding: output, as: UTF8.self)
        guard let line = text.split(separator: "\n").last(where: { $0.hasPrefix("RESULT ") }),
              let obj = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(7).utf8)) as? [String: Any] else {
            // 没有 RESULT：ego-browser 自己就没连上浏览器（浏览器没开、没装、服务没起）
            throw EngineError(kind: .browser, message: "ego-browser 无结果（退出码 \(p.terminationStatus)）：\(text.suffix(300))")
        }
        if obj["ok"] as? Bool == true { return obj }
        let err = obj["error"] as? [String: Any]
        throw EngineError(kind: EngineErrorKind(rawValue: err?["kind"] as? String ?? "") ?? .failed,
                          message: err?["message"] as? String ?? "未知错误")
    }

    /// 听悟原始 JSON → 统一格式。
    static func parse(_ data: Data) throws -> Transcript {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EngineError(kind: .failed, message: "听悟结果不是 JSON")
        }
        var paragraphs: [Transcript.Paragraph] = []
        for pg in (o["result"] as? [String: Any])?["pg"] as? [[String: Any]] ?? [] {
            let sc = pg["sc"] as? [[String: Any]] ?? []
            let text = sc.compactMap { $0["tc"] as? String }.joined()
            guard !text.isEmpty else { continue }
            let speaker = (pg["ui"] as? String).map { "发言人\($0)" } ?? "发言人"
            paragraphs.append(.init(speaker: speaker, startMs: sc.first?["bt"] as? Int ?? 0, text: text))
        }
        // 摘要卡片：key → (显示名, 取值方式)
        var cards: [String: [String: Any]] = [:]
        for list in (o["lab"] as? [String: Any] ?? [:]).values {
            for c in list as? [[String: Any]] ?? [] { if let k = c["key"] as? String { cards[k] = c } }
        }
        func values(_ key: String) -> [[String: Any]] {
            guard let c = cards[key], c["status"] as? Int == 0 else { return [] }
            return (c["contents"] as? [[String: Any]] ?? []).flatMap { $0["contentValues"] as? [[String: Any]] ?? [] }
        }
        func nonEmpty(_ x: Any?) -> String? {
            guard let s = (x as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return s
        }
        func ts(_ ms: Any?) -> String { (ms as? Int).map { "[\(Transcript.clock($0))] " } ?? "" }
        var sections: [Transcript.Section] = []
        func add(_ title: String, _ items: [String]) { if !items.isEmpty { sections.append(.init(title: title, items: items)) } }
        add("全文摘要", values("fullSummary").compactMap { nonEmpty($0["value"]) })
        add("关键词", [values("keyWordsExtractor").compactMap { nonEmpty($0["value"]) }.joined(separator: "、")].filter { !$0.isEmpty })
        let chapters = values("titleGenerator").compactMap { v -> String? in
            guard let t = nonEmpty(v["value"]) else { return nil }
            return ts(v["time"]) + "**\(t)**" + ((v["summary"] as? String).map { "：\($0)" } ?? "")
        }
        add("章节（议程）", !chapters.isEmpty ? chapters : values("agendaSummary").compactMap { v in
            guard let a = nonEmpty(v["value"]) else { return nil }
            return (v["title"] as? String).map { "**\($0)**：\(a)" } ?? a
        })
        add("要点（重点内容）", values("infoExtractor").compactMap { v in nonEmpty(v["value"]).map { ts(v["time"]) + $0 } })
        add("待办事项", values("actionExtractor").compactMap { v in nonEmpty(v["value"]).map { ts(v["time"]) + $0 } })
        add("发言人摘要", values("roleSummary").compactMap { v in
            nonEmpty(v["value"]).map { "**发言人\(v["speaker"] as? String ?? "?")**：\($0)" }
        })
        add("问答回顾", values("questionAnswerLlm").compactMap { v in
            guard let a = nonEmpty(v["value"]) else { return nil }
            return (v["title"] as? String).map { "**问：\($0)** 答：\(a)" } ?? a
        })
        var t = Transcript(engine: "阿里通义听悟网页版", link: o["url"] as? String, durationSeconds: o["duration"] as? Int,
                           paragraphs: paragraphs, sections: sections)
        if let pending = o["labPending"] as? [String], !pending.isEmpty {
            t.notes.append("阿里通义听悟的部分智能摘要当时还在生成（\(pending.joined(separator: ", "))），可到原记录查看。")
        }
        return t
    }
}

extension Transcript {
    static func clock(_ ms: Int) -> String {
        let s = ms / 1000
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }

    static let localF: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
    }()
    static func local(_ iso: String) -> String { ISO8601DateFormatter().date(from: iso).map { localF.string(from: $0) } ?? iso }

    func markdown(title: String, audio: URL, meta: [String: Any]?) -> String {
        var md = "# \(title)\n\n"
        md += "- 录音文件：`\(audio.path)`\n"
        if let app = meta?["app"] as? String { md += "- 来源：\(app)\n" }
        if let s = meta?["start"] as? String, let e = meta?["end"] as? String { md += "- 时间：\(Transcript.local(s)) → \(Transcript.local(e))\n" }
        if let d = durationSeconds { md += "- 时长：\(Transcript.clock(d * 1000))\n" }
        md += "- 转写：\(engine)" + (link.map { "（[原记录](\($0))）" } ?? "") + "\n"
        md += "- 生成时间：\(Transcript.localF.string(from: Date()))\n\n"
        for n in notes { md += "> \(n)\n\n" }
        for s in sections {
            md += "## \(s.title)\n\n"
            md += s.items.count == 1 && !s.title.contains("待办") ? s.items[0] + "\n\n" : s.items.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        }
        md += "## 逐字稿\n\n"
        for p in paragraphs { md += "**\(p.speaker)** `\(Transcript.clock(p.startMs))`\n\n\(p.text)\n\n" }
        return md
    }

    var plainText: String {
        paragraphs.map { "[\(Transcript.clock($0.startMs))] \($0.speaker)：\($0.text)" }.joined(separator: "\n") + "\n"
    }
}

// MARK: - 任务队列与执行

/// 转写任务。一个录音一个文件：<工作目录>/jobs/<录音名>.json。文件存在即视为已入队，不会重复转写。
struct TranscribeJob: Codable {
    var audio: String
    var app: String
    var recordedAt: Date             // 录音结束（文件落盘）时刻
    var status: String = "pending"   // pending / done / failed
    var progress: EngineProgress?
    var attempts = 0
    var lastError: String?
    var lastErrorKind: EngineErrorKind?
    var nextTryAt: Date?
    var doneAt: Date?
    var outputs: [String] = []
}

/// 给菜单栏读的状态摘要：<工作目录>/status.json。
struct TranscribeStatus: Codable {
    var pending = 0
    var failed = 0
    var needLogin = false
    var egoMissing = false           // 没装 ego 浏览器：自动转写暂停
    var lastError: String?
    var lastSignInDay: String?
    var reminded: EngineErrorKind?   // 已就这个原因弹过通知，条件恢复前不重复弹
    var lastSignInTry: String?       // 没有待转录音时，签到每天最多试一次
    var lastLoginCheck: Date?
    var updatedAt = Date()
}

enum Transcriber {
    static let workDir = Config.dir.appendingPathComponent("transcribe")
    static let jobsDir = workDir.appendingPathComponent("jobs")
    static let statusURL = workDir.appendingPathComponent("status.json")
    static let agentLabel = AutoStart.transcribeLabel
    static let maxAttempts = 5
    private static let mixDir = workDir.appendingPathComponent("tmp")

    private static let enc: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601; return e
    }()
    private static let dec: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    static func base(_ audio: URL) -> String { audio.deletingPathExtension().lastPathComponent }
    static func jobURL(_ audio: URL) -> URL { jobsDir.appendingPathComponent(base(audio) + ".json") }

    // MARK: 入队（守护进程调用，只写一个小文件，再叫醒转写服务）

    @discardableResult
    static func enqueue(audio: URL, app: String, recordedAt: Date = Date()) -> Bool {
        let url = jobURL(audio)
        guard !FileManager.default.fileExists(atPath: url.path) else { return false }
        try? FileManager.default.createDirectory(at: jobsDir, withIntermediateDirectories: true)
        save(TranscribeJob(audio: audio.path, app: app, recordedAt: recordedAt), to: url)
        Log.info("转写入队：\(audio.lastPathComponent)")
        return true
    }

    /// 叫醒转写服务（launchd 保证同一时间只跑一个）。服务未安装、或这是测试实例（设了 CALLRECORDER_HOME）时，
    /// 直接在子进程里跑一次（文件锁保证不并发）。
    static func kick() {
        if Instance.homeOverride == nil, launchctlKick() { return }
        let w = Process()
        w.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        w.arguments = ["--transcribe"]
        try? w.run()
    }

    private static func launchctlKick() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["kickstart", "gui/\(getuid())/\(agentLabel)"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// 自动转写要处理的任务：开启之后的录音。更早的任务不算，也不显示。
    private static func eligibleJobs(_ c: Config) -> [(URL, TranscribeJob)] {
        guard let since = c.autoTranscribeSince else { return [] }
        return loadJobs().filter { $0.1.recordedAt >= since }
    }

    /// 没转成功的录音全部重来一轮：清掉失败次数、退避时间和登录失效标记。
    static func retryAll(_ c: Config) {
        for (url, var job) in eligibleJobs(c) where job.status != "done" {
            guard FileManager.default.fileExists(atPath: job.audio) else { continue }
            job.status = "pending"; job.attempts = 0; job.nextTryAt = nil
            save(job, to: url)
        }
        resetProblems(c)
        kick()
    }

    /// 条件已满足：清掉以前记下的问题
    static func resetProblems(_ c: Config) {
        var st = loadStatus()
        st.needLogin = false; st.egoMissing = false; st.lastLoginCheck = nil; st.lastError = nil; st.reminded = nil
        refreshCounts(&st, c)
        saveStatus(st)
    }

    enum CheckResult {
        case ready
        case busy                  // 转写服务正在干活
        case problem(EngineError)  // 条件不满足
    }

    /// 检查自动转写的条件：ego 浏览器装了没有、能不能连上、阿里通义听悟登录了没有。不上传任何录音。
    /// 一般几秒，最多三分钟，在后台线程调用。
    static func check(_ config: Config) -> CheckResult {
        guard let engine = Engines.make(config) else { return .problem(EngineError(kind: .failed, message: "不认识的转写引擎 \(config.transcribeEngine)")) }
        try? FileManager.default.createDirectory(at: jobsDir, withIntermediateDirectories: true)
        // 转写服务在跑时不检查：两边共用浏览器里的同一个任务空间，会互相打断
        guard let lock = Lock() else { return .busy }
        defer { lock.release() }
        do { try engine.prepare(signIn: false); return .ready } catch {
            let e = error as? EngineError ?? EngineError(kind: .failed, message: "\(error)")
            Log.error("自动转写：条件不满足（\(e.kind.rawValue)）：\(e.message)")
            return .problem(e)
        }
    }

    /// 录音旁边的同名 json
    static func meta(of audio: URL) -> Meta? {
        (try? Data(contentsOf: audio.deletingPathExtension().appendingPathExtension("json")))
            .flatMap { try? JSONDecoder().decode(Meta.self, from: $0) }
    }

    /// 同一时间只有一个进程在转写或检查条件
    private struct Lock {
        private let fd: Int32
        init?() {
            fd = open(workDir.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
            guard fd >= 0 else { return nil }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        }
        func release() { flock(fd, LOCK_UN); close(fd) }
    }

    static func loadStatus() -> TranscribeStatus {
        (try? Data(contentsOf: statusURL)).flatMap { try? dec.decode(TranscribeStatus.self, from: $0) } ?? TranscribeStatus()
    }

    // MARK: 执行（--transcribe，由 LaunchAgent 启动，做完就退出）

    static func runWorker(config: Config) -> Int32 {
        try? FileManager.default.createDirectory(at: jobsDir, withIntermediateDirectories: true)
        guard let lock = Lock() else { Log.info("转写：已有实例在运行，退出"); return 0 }
        defer { lock.release() }
        try? FileManager.default.removeItem(at: mixDir)   // 上次中途被杀留下的临时混音
        // 自动转写没开：不启动浏览器，不签到，不上传
        guard config.autoTranscribeSince != nil, let engine = Engines.make(config) else { return 0 }

        var st = loadStatus()
        defer { refreshCounts(&st, config); saveStatus(st) }
        let today = Naming.day(Date())
        let hasWork = nextJob(config, skip: []) != nil
        let signIn = st.lastSignInDay != today
        // 没有待转写的录音就不检查条件；只有当天还没试过签到时例外，一天一次
        guard hasWork || (signIn && st.lastSignInTry != today) else { return 0 }
        // 登录失效后不反复试：2 小时内只等用户重新登录（点菜单里的提醒、--transcribe-retry 不受这个限制）
        if st.needLogin, Date().timeIntervalSince(st.lastLoginCheck ?? .distantPast) < 2 * 3600 {
            if hasWork { remind(.needLogin, &st) }
            return 0
        }

        // 1. 检查条件，顺便每日签到
        st.lastSignInTry = today
        do {
            if try engine.prepare(signIn: signIn) { st.lastSignInDay = today; Log.info("转写：\(engine.name) 今日签到完成") }
            st.needLogin = false; st.egoMissing = false; st.lastError = nil; st.reminded = nil; st.lastLoginCheck = Date()
            refreshCounts(&st, config); saveStatus(st)
        } catch {
            let e = error as? EngineError ?? EngineError(kind: .failed, message: "\(error)")
            Log.error("转写：条件不满足（\(e.kind.rawValue)），任务保留：\(e.message)")
            record(e, &st)
            if hasWork { remind(e.kind, &st) }
            return 0
        }

        // 2. 逐个处理任务。处理期间新入队的任务也会在本轮做完。
        var handled = Set<String>()
        while let (url, job) = nextJob(Config.read(), skip: handled) {   // 每次重读：用户可能刚关掉
            handled.insert(url.lastPathComponent)
            let e = process(url: url, job: job, engine: engine, status: &st)
            if let e, [.needLogin, .egoMissing, .browser].contains(e.kind) {
                record(e, &st)
                remind(e.kind, &st)
                break   // 后面的任务也会卡在同一个条件上
            }
        }
        refreshCounts(&st, config)
        Log.info("转写：本轮结束，待转写 \(st.pending)，失败 \(st.failed)")
        return 0
    }

    /// 转写一个录音。成功返回 nil，失败返回原因（任务文件里已记好下次怎么办）。
    private static func process(url: URL, job: TranscribeJob, engine: TranscriptionEngine, status st: inout TranscribeStatus) -> EngineError? {
        var job = job
        let audio = URL(fileURLWithPath: job.audio)
        guard FileManager.default.fileExists(atPath: audio.path) else {
            job.status = "failed"; job.lastError = "录音文件不存在"; save(job, to: url)
            Log.error("转写：录音文件不存在，跳过：\(audio.path)")
            return nil
        }
        let progressURL = url.deletingPathExtension().appendingPathExtension("progress.json")
        if job.progress == nil, let d = try? Data(contentsOf: progressURL) { job.progress = try? dec.decode(EngineProgress.self, from: d) }
        job.attempts += 1
        save(job, to: url)
        let started = Date()
        Log.info("转写：开始 \(base(audio))（第 \(job.attempts) 次\(job.progress.map { "，续用记录 \($0.transId)" } ?? "")）")
        let mix = mixDir.appendingPathComponent(audio.lastPathComponent)
        defer { try? FileManager.default.removeItem(at: mix) }
        do {
            // 新录音直接传。0.3 及更早的录音左右分开，要先混音（上次已传完、只差等结果的不用）
            let split = meta(of: audio)?.mixed != true
            if split, job.progress?.stage != "submitted" {
                try FileManager.default.createDirectory(at: mixDir, withIntermediateDirectories: true)
                try Mix.make(from: audio, to: mix)
            }
            let req = EngineRequest(audio: split ? mix : audio, showName: base(audio),
                                    multiSpeaker: job.app == "腾讯会议", resume: job.progress, progressURL: progressURL)
            let t = try engine.transcribe(req)
            let outs = try write(t, audio: audio)
            job.status = "done"; job.doneAt = Date(); job.outputs = outs.map { $0.path }
            job.lastError = nil; job.lastErrorKind = nil; job.nextTryAt = nil
            if let d = try? Data(contentsOf: progressURL) { job.progress = try? dec.decode(EngineProgress.self, from: d) }
            try? FileManager.default.removeItem(at: progressURL)
            save(job, to: url)
            st.lastError = nil
            Log.info(String(format: "转写：完成 %@，本次 %.0fs；录音结束到逐字稿落盘 %.0fs", base(audio),
                            Date().timeIntervalSince(started), Date().timeIntervalSince(job.recordedAt)))
            return nil
        } catch {
            let e = error as? EngineError ?? EngineError(kind: .failed, message: "\(error)")
            if let d = try? Data(contentsOf: progressURL) { job.progress = try? dec.decode(EngineProgress.self, from: d) }
            job.lastError = e.message; job.lastErrorKind = e.kind
            st.lastError = "\(base(audio))：\(e.message)"
            switch e.kind {
            case .needLogin, .egoMissing, .stopped:
                job.attempts -= 1          // 不是这段录音的问题，不算次数
            case .browser, .network, .timeout:
                // 临时问题：退避后重试，不计入失败上限（超时会续用已上传的记录，不再耗额度）
                job.nextTryAt = Date().addingTimeInterval(min(7200, 300 * pow(2, Double(min(job.attempts, 5)))))
            case .failed:
                if job.attempts >= maxAttempts { job.status = "failed" }
                else { job.nextTryAt = Date().addingTimeInterval(600) }
            }
            save(job, to: url)
            Log.error("转写：\(base(audio)) 失败（\(e.kind.rawValue)）：\(e.message)")
            return e
        }
    }

    /// 把条件不满足的原因记进状态（菜单显示用）。
    private static func record(_ e: EngineError, _ st: inout TranscribeStatus) {
        st.lastError = e.message
        st.egoMissing = e.kind == .egoMissing
        if e.kind == .needLogin { st.needLogin = true; st.lastLoginCheck = Date() }
    }

    /// 有录音转不了、需要用户动手时弹一次通知
    private static func remind(_ kind: EngineErrorKind, _ st: inout TranscribeStatus) {
        guard st.reminded != kind else { return }
        st.reminded = kind
        switch kind {
        case .egoMissing:
            notify("自动转写需要 ego 浏览器", "录音照常保存。装好 ego 浏览器并登录阿里通义听悟后，点菜单里的 ⚠️ 提醒继续转写。")
        case .needLogin:
            notify("阿里通义听悟没有登录", "录音照常保存，待转写的录音会保留。点菜单里的 ⚠️ 提醒，按提示去登录。")
        default: break
        }
    }

    private static func notify(_ title: String, _ text: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "display notification \(appleString(text)) with title \"\(AppInfo.name)\" subtitle \(appleString(title))"]
        try? p.run()
    }
    private static func appleString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// 写到录音所在的结果文件夹：<录音名>.md / .txt
    private static func write(_ t: Transcript, audio: URL) throws -> [URL] {
        let dir = audio.deletingLastPathComponent()
        let metaURL = audio.deletingPathExtension().appendingPathExtension("json")
        let meta = (try? Data(contentsOf: metaURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let md = dir.appendingPathComponent(base(audio) + ".md")
        let txt = dir.appendingPathComponent(base(audio) + ".txt")
        try t.markdown(title: base(audio), audio: audio, meta: meta).write(to: md, atomically: true, encoding: .utf8)
        try t.plainText.write(to: txt, atomically: true, encoding: .utf8)
        return [md, txt]
    }

    // MARK: 文件读写

    static func loadJobs() -> [(URL, TranscribeJob)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: jobsDir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".progress.json") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { u in (try? Data(contentsOf: u)).flatMap { try? dec.decode(TranscribeJob.self, from: $0) }.map { (u, $0) } }
    }

    private static func nextJob(_ c: Config, skip: Set<String>) -> (URL, TranscribeJob)? {
        eligibleJobs(c).first { u, j in
            !skip.contains(u.lastPathComponent) && j.status == "pending" && (j.nextTryAt ?? .distantPast) <= Date()
        }
    }

    private static func refreshCounts(_ st: inout TranscribeStatus, _ c: Config) {
        let jobs = eligibleJobs(c).map { $0.1 }
        st.pending = jobs.filter { $0.status == "pending" }.count
        st.failed = jobs.filter { $0.status == "failed" }.count
    }

    private static func save(_ job: TranscribeJob, to url: URL) { try? enc.encode(job).write(to: url, options: .atomic) }
    private static func saveStatus(_ st: TranscribeStatus) {
        var s = st; s.updatedAt = Date()
        try? enc.encode(s).write(to: statusURL, options: .atomic)
    }
}
