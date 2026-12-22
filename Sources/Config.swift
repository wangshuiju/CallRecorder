import Foundation

/// 配置文件：~/Library/Application Support/CallRecorder/config.json（首次运行自动生成）。
struct Config: Codable, Equatable {
    /// 结果根目录。一次通话的所有文件（录音、逐字稿、录音中的分段）都在
    /// <outputRoot>/YYYY-MM-DD/HH-mm-ss_软件/ 这一个文件夹里。支持 ~ 开头。
    var outputRoot = Instance.isOfficial ? "~/Documents/通话录音" : Config.dir.appendingPathComponent("结果").path
    /// 结束冷却窗口：软件放开麦克风后，再等这么多秒仍未恢复才判定通话结束
    var cooldownSeconds: Double = 5
    /// 有效通话时长（开始到最后一次放开麦克风，不含冷却尾巴）短于此值视为误触发，直接删除
    var minDurationSeconds: Double = 20
    /// 分段间隔（分钟）：录音中每隔这么久落一个分段文件，结束时无损合并成一个 m4a。
    /// 掉电 / 死机 / 崩溃后，下次启动自动把已落盘的分段合并恢复。
    var segmentMinutes: Double = 10
    /// AAC 码率（bit/s），立体声
    var bitrate = 64000
    /// 录音完成后执行的命令（/bin/sh -c），可用环境变量 CALLREC_AUDIO（录音）、CALLREC_META（转写任务文件，录音信息在 meta 字段）。留空则不执行
    var onFinishedCommand = ""
    /// 菜单「产品介绍」打开的官网产品页
    var productPageURL = "https://www.wangshuiju.com/solutions/call-recorder/"
    var apps = Config.defaultApps
    /// 软件清单的版本。比文件里的新，说明升级后多了新软件，读配置时补上（只补一次：用户之后手动关掉的不会再被加回来）。
    var appsVersion = Config.currentAppsVersion

    static let wecom = TargetApp(name: "企业微信", bundleID: "com.tencent.WeWorkMac", appPath: "/Applications/企业微信.app")
    static let teams = TargetApp(name: "Teams", bundleID: "com.microsoft.teams2", appPath: "/Applications/Microsoft Teams.app")
    static let defaultApps = [
        TargetApp(name: "微信", bundleID: "com.tencent.xinWeChat", appPath: "/Applications/WeChat.app"),
        TargetApp(name: "钉钉", bundleID: "com.alibaba.DingTalkMac", appPath: "/Applications/DingTalk.app"),
        TargetApp(name: "腾讯会议", bundleID: "com.tencent.meeting", appPath: "/Applications/TencentMeeting.app"),
        wecom,
        teams,
    ]
    /// 1 = 0.5.1 及更早（微信、钉钉、腾讯会议）；2 = 加了企业微信；3 = 加了 Teams
    static let currentAppsVersion = 3

    /// 把旧版本写的软件清单补到当前版本。原有项目（含用户改过的）原样保留。
    static func migrate(apps: [TargetApp], from version: Int) -> [TargetApp] {
        var apps = apps
        if version < 2, !apps.contains(where: { $0.name == wecom.name }) { apps.append(wecom) }
        if version < 3, !apps.contains(where: { $0.name == teams.name }) { apps.append(teams) }
        return apps
    }

    /// 环境变量 CALLRECORDER_HOME 可指定另一套配置和日志目录（用于和正式实例并行跑测试实例）。
    static let dir = Instance.homeOverride
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(Instance.dirName)")
    static let url = dir.appendingPathComponent("config.json")

    /// 展开 ~ 后的结果根目录
    var rootURL: URL { URL(fileURLWithPath: (outputRoot as NSString).expandingTildeInPath) }

    /// 以前版本写进过配置文件、现在已换掉的默认值：读到就当没设过。以后改默认地址不用再往这里加，
    /// 因为默认地址已不写进文件（见 encode）。
    private static let retiredValues: Set = ["https://github.com/wangshuiju/CallRecorder"]

    /// 从 0.4.2 或更早升级上来、还没处理过（配置文件里有只有旧版才写的 tingwuFolder，回写一次就没了）。
    /// since 是旧版自动转写的打开时间，空 = 旧版没开。
    struct Upgrade { var since: Date? }
    static func upgradeInfo() -> Upgrade? {
        guard let old = (try? Data(contentsOf: url)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
              old["tingwuFolder"] != nil else { return nil }
        return Upgrade(since: (old["autoTranscribeSince"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) })
    }

    /// 读取配置；缺失字段用默认值补齐。只有录音程序写配置（启动时回写一次，方便用户看到可配项），转写程序只读。
    static func read() -> Config {
        guard let data = try? Data(contentsOf: url) else { return Config() }
        do { return try JSONDecoder().decode(Config.self, from: data) }
        catch { Log.error("配置文件解析失败，使用默认值：\(error)"); return Config() }
    }

    func save() throws {
        try FileManager.default.createDirectory(at: Config.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(self).write(to: Config.url, options: .atomic)
    }

    /// 只有 0.4.2 及更早的版本写过的键，用来认出旧配置
    private enum LegacyKeys: String, CodingKey { case tingwuFolder }

    private enum CodingKeys: String, CodingKey {
        case outputRoot, cooldownSeconds, minDurationSeconds, segmentMinutes, bitrate, onFinishedCommand, productPageURL, apps, appsVersion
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
        // 旧版把默认的 20 秒写进了文件：当作没改过。改成别的数的保留
        if try decoder.container(keyedBy: LegacyKeys.self).contains(.tingwuFolder), cooldownSeconds == 20 {
            cooldownSeconds = d.cooldownSeconds
        }
        minDurationSeconds = try c.decodeIfPresent(Double.self, forKey: .minDurationSeconds) ?? d.minDurationSeconds
        segmentMinutes = try c.decodeIfPresent(Double.self, forKey: .segmentMinutes) ?? d.segmentMinutes
        bitrate = try c.decodeIfPresent(Int.self, forKey: .bitrate) ?? d.bitrate
        onFinishedCommand = try c.decodeIfPresent(String.self, forKey: .onFinishedCommand) ?? d.onFinishedCommand
        productPageURL = try builtIn(.productPageURL, d.productPageURL)
        let from = try c.decodeIfPresent(Int.self, forKey: .appsVersion) ?? 1
        // 文件里没有 apps（从没写过）用当前默认；有就按它的版本补新软件
        apps = try c.decodeIfPresent([TargetApp].self, forKey: .apps).map { Self.migrate(apps: $0, from: from) } ?? d.apps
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
        try c.encode(apps, forKey: .apps)
        try c.encode(appsVersion, forKey: .appsVersion)
        try builtIn(.productPageURL, productPageURL, d.productPageURL)
    }
}
