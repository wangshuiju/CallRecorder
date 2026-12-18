import Foundation

/// 配置文件：~/Library/Application Support/CallRecorder/config.json（首次运行自动生成）。
struct Config: Codable {
    /// 结果根目录。一次通话的所有文件（录音、json、逐字稿、录音中的分段）都在
    /// <outputRoot>/YYYY-MM-DD/HH-mm-ss_软件/ 这一个文件夹里。支持 ~ 开头。
    var outputRoot = Instance.isOfficial ? "~/Documents/通话录音" : Config.dir.appendingPathComponent("结果").path
    /// 结束冷却窗口：软件放开麦克风后，再等这么多秒仍未恢复才判定通话结束
    var cooldownSeconds: Double = 20
    /// 有效通话时长（开始到最后一次放开麦克风，不含冷却尾巴）短于此值视为误触发，直接删除
    var minDurationSeconds: Double = 20
    /// 分段间隔（分钟）：录音中每隔这么久落一个分段文件，结束时无损合并成一个 m4a。
    /// 掉电 / 死机 / 崩溃后，下次启动自动把已落盘的分段合并恢复。
    var segmentMinutes: Double = 10
    /// AAC 码率（bit/s），立体声
    var bitrate = 64000
    /// 录音完成后执行的命令（/bin/sh -c），可用环境变量 CALLREC_AUDIO、CALLREC_META。留空则不执行
    var onFinishedCommand = ""
    /// 自动转写的开启时间；空 = 关闭（默认）。只转写开始时间不早于它的录音，开启前的录音不上传。
    var autoTranscribeSince: Date?
    /// 自动转写用的引擎："tingwu-web"（阿里通义听悟网页版，借 ego 浏览器的登录状态）
    var transcribeEngine = "tingwu-web"
    /// 阿里通义听悟里存放自动上传记录的专用文件夹（不动其它文件夹）
    var tingwuFolder = "会议逐字稿自动"
    /// 单次最多等转写完成多少分钟；超时保留记录，下次只续等，不重复上传
    var transcribeWaitMinutes: Double = 90
    /// ego-browser 命令行路径（自动转写靠它；装了 ego 浏览器就有）
    var egoBrowserPath = "~/.local/bin/ego-browser"
    /// 没装 ego 浏览器时，菜单和通知里给的官方下载地址
    var egoDownloadURL = "https://lite.ego.app/download"
    /// ego 浏览器服务名（留空用默认）
    var egoServerName = ""
    /// 菜单「手工转写（阿里通义听悟）」打开的地址
    var manualTranscribeURL = "https://tingwu.aliyun.com/home"
    /// 「关于 › 产品介绍」打开的官网产品页
    var productPageURL = "https://www.wangshuiju.com/solutions/call-recorder/"
    /// 「关于 › 检查更新」查询的 GitHub 仓库，格式 owner/repo。
    /// 查询地址：https://api.github.com/repos/<updateRepo>/releases/latest
    var updateRepo = "wangshuiju/CallRecorder"
    var apps: [TargetApp] = [
        TargetApp(name: "微信", bundleID: "com.tencent.xinWeChat", appPath: "/Applications/WeChat.app"),
        TargetApp(name: "钉钉", bundleID: "com.alibaba.DingTalkMac", appPath: "/Applications/DingTalk.app"),
        TargetApp(name: "腾讯会议", bundleID: "com.tencent.meeting", appPath: "/Applications/TencentMeeting.app"),
    ]

    /// 环境变量 CALLRECORDER_HOME 可指定另一套配置和日志目录（用于和正式实例并行跑测试实例）。
    static let dir = Instance.homeOverride
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(Instance.dirName)")
    static let url = dir.appendingPathComponent("config.json")

    /// 自动转写要用 ego 浏览器，但本机没装
    var egoMissing: Bool {
        !FileManager.default.isExecutableFile(atPath: (egoBrowserPath as NSString).expandingTildeInPath) && Ego.appURL == nil
    }

    /// 展开 ~ 后的结果根目录
    var rootURL: URL { URL(fileURLWithPath: (outputRoot as NSString).expandingTildeInPath) }

    /// 以前版本写进过配置文件、现在已换掉的默认值：读到就当没设过。以后改默认地址不用再往这里加，
    /// 因为默认地址已不写进文件（见 encode）。
    /// "none" 是 0.4.1 及更早用来关闭转写的引擎名，现在开关看 autoTranscribeSince。
    private static let retiredValues: Set = ["https://github.com/wangshuiju/CallRecorder", "none"]

    /// 读取配置；缺失字段用默认值补齐，并回写文件，方便用户看到可配项（固定地址除外，见 encode）。
    static func load() -> Config {
        let cfg = read()
        try? cfg.save()
        return cfg
    }

    /// 只读不回写。转写服务用它：只有录音程序写配置，两个进程不会互相覆盖。
    static func read() -> Config {
        guard let data = try? Data(contentsOf: url) else { return Config() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        do { return try dec.decode(Config.self, from: data) }
        catch { Log.error("配置文件解析失败，使用默认值：\(error)"); return Config() }
    }

    func save() throws {
        try FileManager.default.createDirectory(at: Config.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(self).write(to: Config.url, options: .atomic)
    }

    private enum CodingKeys: String, CodingKey {
        case outputRoot, cooldownSeconds, minDurationSeconds, segmentMinutes, bitrate, onFinishedCommand, autoTranscribeSince, transcribeEngine,
             tingwuFolder, transcribeWaitMinutes, egoBrowserPath, egoDownloadURL, egoServerName, manualTranscribeURL,
             productPageURL, updateRepo, apps
    }

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        func builtIn(_ key: CodingKeys, _ fallback: String) throws -> String {
            guard let v = try c.decodeIfPresent(String.self, forKey: key), !Self.retiredValues.contains(v) else { return fallback }
            return v
        }
        outputRoot = try c.decodeIfPresent(String.self, forKey: .outputRoot) ?? d.outputRoot
        cooldownSeconds = try c.decodeIfPresent(Double.self, forKey: .cooldownSeconds) ?? d.cooldownSeconds
        minDurationSeconds = try c.decodeIfPresent(Double.self, forKey: .minDurationSeconds) ?? d.minDurationSeconds
        segmentMinutes = try c.decodeIfPresent(Double.self, forKey: .segmentMinutes) ?? d.segmentMinutes
        bitrate = try c.decodeIfPresent(Int.self, forKey: .bitrate) ?? d.bitrate
        onFinishedCommand = try c.decodeIfPresent(String.self, forKey: .onFinishedCommand) ?? d.onFinishedCommand
        autoTranscribeSince = try c.decodeIfPresent(Date.self, forKey: .autoTranscribeSince)
        transcribeEngine = try builtIn(.transcribeEngine, d.transcribeEngine)
        tingwuFolder = try c.decodeIfPresent(String.self, forKey: .tingwuFolder) ?? d.tingwuFolder
        transcribeWaitMinutes = try c.decodeIfPresent(Double.self, forKey: .transcribeWaitMinutes) ?? d.transcribeWaitMinutes
        egoBrowserPath = try builtIn(.egoBrowserPath, d.egoBrowserPath)
        egoServerName = try c.decodeIfPresent(String.self, forKey: .egoServerName) ?? d.egoServerName
        egoDownloadURL = try builtIn(.egoDownloadURL, d.egoDownloadURL)
        manualTranscribeURL = try builtIn(.manualTranscribeURL, d.manualTranscribeURL)
        productPageURL = try builtIn(.productPageURL, d.productPageURL)
        updateRepo = try builtIn(.updateRepo, d.updateRepo)
        apps = try c.decodeIfPresent([TargetApp].self, forKey: .apps) ?? d.apps
    }

    /// 程序自带的固定地址只有被用户改过才写进文件。要是把默认值也写进去，以后程序换了地址，
    /// 已安装用户的旧文件会盖过新地址（「产品介绍」曾因此一直打开旧的 GitHub 地址）。
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        func builtIn(_ key: CodingKeys, _ value: String, _ fallback: String) throws {
            if value != fallback { try c.encode(value, forKey: key) }
        }
        try c.encode(outputRoot, forKey: .outputRoot)
        try c.encode(cooldownSeconds, forKey: .cooldownSeconds)
        try c.encode(minDurationSeconds, forKey: .minDurationSeconds)
        try c.encode(segmentMinutes, forKey: .segmentMinutes)
        try c.encode(bitrate, forKey: .bitrate)
        try c.encode(onFinishedCommand, forKey: .onFinishedCommand)
        try c.encodeIfPresent(autoTranscribeSince, forKey: .autoTranscribeSince)
        try c.encode(tingwuFolder, forKey: .tingwuFolder)
        try c.encode(transcribeWaitMinutes, forKey: .transcribeWaitMinutes)
        try c.encode(egoServerName, forKey: .egoServerName)
        try c.encode(apps, forKey: .apps)
        try builtIn(.transcribeEngine, transcribeEngine, d.transcribeEngine)
        try builtIn(.egoBrowserPath, egoBrowserPath, d.egoBrowserPath)
        try builtIn(.egoDownloadURL, egoDownloadURL, d.egoDownloadURL)
        try builtIn(.manualTranscribeURL, manualTranscribeURL, d.manualTranscribeURL)
        try builtIn(.productPageURL, productPageURL, d.productPageURL)
        try builtIn(.updateRepo, updateRepo, d.updateRepo)
    }
}
