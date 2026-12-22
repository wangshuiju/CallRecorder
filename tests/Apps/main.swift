// 软件清单自测：识别企业微信和 Teams、旧配置迁移、文件命名。不碰音频设备，不碰正式版配置。
import AppKit

var failed = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "通过：\(what)" : "失败：\(what)")
    if !ok { failed += 1 }
}

// ---- 1. 识别：企业微信的主进程和子进程 ----
let apps = Config.defaultApps
func who(_ bundle: String?, _ path: String?) -> String { ProcessMonitor.match(apps, bundleID: bundle, path: path)?.name ?? "无" }
let W = "/Applications/企业微信.app/Contents"
check(who("com.tencent.WeWorkMac", "\(W)/MacOS/企业微信") == "企业微信", "主进程（Bundle ID + 路径）")
check(who("com.tencent.WeWorkMac", nil) == "企业微信", "主进程只有 Bundle ID")
check(who("com.tencent.WeWorkMac.MiniProgram", nil) == "企业微信", "子 Bundle ID（主 Bundle ID 加点）")
// 本机实测的子进程 Bundle ID 带团队前缀，只能靠路径认
check(who("88L2Q4487U.com.tencent.wework.helper", "\(W)/Frameworks/企业微信 Helper.app/Contents/MacOS/企业微信 Helper") == "企业微信", "Helper：团队前缀 Bundle ID 靠路径认出")
check(who("88L2Q4487U.com.tencent.wework.helper.renderer", "\(W)/Frameworks/企业微信 Helper (Renderer).app/Contents/MacOS/企业微信 Helper (Renderer)") == "企业微信", "Renderer 子进程")
check(who(nil, "\(W)/Frameworks/企业微信 Helper (GPU).app/Contents/MacOS/企业微信 Helper (GPU)") == "企业微信", "只有路径")
check(who("com.tencent.WeWorkMacOther", nil) == "无", "Bundle ID 只是前缀相同的别的软件不算")
check(who("com.tencent.xinWeChat", "/Applications/WeChat.app/Contents/MacOS/WeChat") == "微信", "微信不被企业微信抢走")
check(who("com.tencent.xinWeChat.xplayer", nil) == "微信", "微信子进程")
check(who("com.alibaba.DingTalkMac", nil) == "钉钉", "钉钉")
check(who("com.tencent.meeting", nil) == "腾讯会议", "腾讯会议")
check(who("com.apple.Safari", "/Applications/Safari.app/Contents/MacOS/Safari") == "无", "无关软件")
check(who(nil, "/Applications/企业微信.app2/x") == "无", "路径前缀必须到目录边界")

// Teams：装在默认位置、和旧版共存时系统改名的「Microsoft Teams-2.localized」、用户目录，都要认出主进程和子进程
for root in ["/Applications", "/Applications/Microsoft Teams-2.localized", "/Users/x/Applications"] {
    let T = "\(root)/Microsoft Teams.app/Contents"
    let helpers = "\(T)/Helpers/Microsoft Teams WebView.app/Contents/Frameworks/Microsoft Edge Framework.framework/Versions/138.0.3351.109/Helpers"
    let procs: [(String, String)] = [
        ("com.microsoft.teams2", "\(T)/MacOS/MSTeams"),
        ("com.microsoft.teams2.modulehost", "\(T)/Helpers/Microsoft Teams ModuleHost.app/Contents/MacOS/Microsoft Teams ModuleHost"),
        ("com.microsoft.teams2.helper", "\(T)/Helpers/Microsoft Teams WebView.app/Contents/MacOS/Microsoft Teams WebView"),
        ("com.microsoft.teams2.helper", "\(helpers)/Microsoft Teams WebView Helper.app/Contents/MacOS/Microsoft Teams WebView Helper"),
        ("com.microsoft.vcxpc", "\(T)/XPCServices/vcxpc.xpc/Contents/MacOS/vcxpc"),   // Bundle ID 没有 teams2 前缀，只能靠路径认
    ]
    check(procs.allSatisfy { who($0.0, $0.1) == "Teams" }, "Teams 主进程和子进程（装在 \(root)）")
    check(procs.allSatisfy { who(nil, $0.1) == "Teams" }, "Teams 只有路径（装在 \(root)）")
}
check(who("com.microsoft.teams2", nil) == "Teams" && who("com.microsoft.teams2.modulehost", nil) == "Teams", "Teams 只有 Bundle ID")
check(who("com.microsoft.teams2other", nil) == "无", "Teams：Bundle ID 只是前缀相同的不算")
check(who("com.apple.audio.Core-Audio-Driver-Service", "/Library/Audio/Plug-Ins/HAL/MSTeamsAudioDevice.driver/Contents/MacOS/MSTeamsAudioDevice") == "无", "Teams 的虚拟声卡驱动不算")
check(who("com.microsoft.rdc.macos", "/Applications/Microsoft Remote Desktop.app/Contents/MacOS/Microsoft Remote Desktop") == "无", "微软别的软件不算")
check(who(nil, "/Applications/My Microsoft Teams.app/Contents/MacOS/x") == "无", ".app 名字必须完整相同")
check(who("88L2Q4487U.com.tencent.wework.helper", "/Users/x/Applications/企业微信.app/Contents/Frameworks/企业微信 Helper.app/Contents/MacOS/企业微信 Helper") == "企业微信", "企业微信装在别处，子进程也认得出")
check(apps.map { $0.name } == ["微信", "钉钉", "腾讯会议", "企业微信", "Teams"], "新装默认五个软件")

// ---- 2. 配置迁移 ----
func decode(_ json: String) -> Config { try! JSONDecoder().decode(Config.self, from: Data(json.utf8)) }
let old = """
{"apps":[{"name":"微信","bundleID":"com.tencent.xinWeChat","appPath":"/Applications/WeChat.app"},
         {"name":"钉钉","bundleID":"com.alibaba.DingTalkMac","appPath":"/Users/x/DingTalk.app"},
         {"name":"腾讯会议","bundleID":"com.tencent.meeting","appPath":"/Applications/TencentMeeting.app"}],
 "cooldownSeconds":30,"minDurationSeconds":45,"outputRoot":"/tmp/out"}
"""
let up = decode(old)
check(up.apps.map { $0.name } == ["微信", "钉钉", "腾讯会议", "企业微信", "Teams"], "0.5.1 及更早的配置升级：补上企业微信和 Teams")
check(up.apps.first { $0.name == "钉钉" }?.appPath == "/Users/x/DingTalk.app", "升级不丢用户改过的软件项")
check(up.cooldownSeconds == 30 && up.minDurationSeconds == 45 && up.outputRoot == "/tmp/out", "升级不丢其它设置")
check(decode(#"{"apps":[{"name":"微信","bundleID":"com.tencent.xinWeChat","appPath":"/Applications/WeChat.app"}]}"#).apps.map { $0.name } == ["微信", "企业微信", "Teams"],
      "用户只开了微信：升级后微信 + 企业微信 + Teams")
check(decode("{}").apps == Config.defaultApps, "没有 apps：用默认五个")

// 存盘再读：版本号写进去，用户之后关掉企业微信，不会被加回来
let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
let saved = String(data: try! enc.encode(up), encoding: .utf8)!
check(saved.contains("\"appsVersion\":3"), "存盘时写入 appsVersion")
var off = decode(saved); off.apps.removeAll { $0.name == "企业微信" || $0.name == "Teams" }
let reread = decode(String(data: try! enc.encode(off), encoding: .utf8)!)
check(reread.apps.map { $0.name } == ["微信", "钉钉", "腾讯会议"], "用户关掉企业微信和 Teams 后再读，不会被加回")
// 0.5.2（appsVersion 2）升级：只补 Teams，之前关掉的企业微信、钉钉不重新打开
let v2 = decode("""
{"apps":[{"name":"微信","bundleID":"com.tencent.xinWeChat","appPath":"/Applications/WeChat.app"},
         {"name":"腾讯会议","bundleID":"com.tencent.meeting","appPath":"/Applications/TencentMeeting.app"}],
 "appsVersion":2,"cooldownSeconds":8,"outputRoot":"/tmp/out2"}
""")
check(v2.apps.map { $0.name } == ["微信", "腾讯会议", "Teams"], "0.5.2 配置升级：补上 Teams，关掉的软件不重新打开")
check(v2.cooldownSeconds == 8 && v2.outputRoot == "/tmp/out2", "0.5.2 配置升级：不丢其它设置")

// ---- 3. 命名 ----
let t = Date(timeIntervalSince1970: 1_766_000_000)   // 固定时刻，只检查格式
let root = FileManager.default.temporaryDirectory.appendingPathComponent("apps-test-\(getpid())")
defer { try? FileManager.default.removeItem(at: root) }
for name in ["企业微信", "Teams"] {
    let dir = Naming.sessionDir(root: root, start: t, app: name)
    check(dir.lastPathComponent.hasSuffix("_\(name)"), "文件夹名带「\(name)」：\(dir.lastPathComponent)")
    let parsed = Naming.parseSessionDir(day: dir.deletingLastPathComponent().lastPathComponent, name: dir.lastPathComponent)
    check(parsed?.1 == name && parsed.map { abs($0.0.timeIntervalSince(t)) < 1 } == true, "文件夹名能解析回软件名和时间")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dir2 = Naming.sessionDir(root: root, start: t, app: name)
    check(dir2.lastPathComponent == dir.lastPathComponent + "_2", "同一秒重名加 _2")
    let p2 = Naming.parseSessionDir(day: dir2.deletingLastPathComponent().lastPathComponent, name: dir2.lastPathComponent)
    check(p2?.1 == "\(name)_2" && Config().apps.first { p2!.1.hasPrefix($0.name + "_") }?.name == name, "重名文件夹按前缀仍认得出\(name)")
    check(Naming.fileBase(start: t, app: name, seconds: 45 * 60).hasSuffix("_\(name)_45min"), "文件名：…_\(name)_45min")
}

// ---- 4. 设置窗口：能单独关掉 Teams。用真实窗口，移到屏幕外，不抢焦点 ----
_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)
/// 打开设置，把 Teams 的勾选点一下，点保存。返回点之前的勾选状态和存下来的设置
func toggleTeams(_ c: Config) -> (titles: [String], wasOn: Bool, saved: Config?) {
    var saved: Config?
    SettingsWindow.show(c, recording: false) { saved = $0; return nil }
    let w = NSApp.windows.first { $0.isVisible && $0.title.hasSuffix("设置") }!
    w.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    let buttons = all(w.contentView!).compactMap { $0 as? NSButton }
    let names = Config.defaultApps.map { $0.name }
    let box = buttons.first { $0.title == "Teams" }!
    let on = box.state == .on
    if let i = CommandLine.arguments.firstIndex(of: "--shot"), let r = w.contentView!.bitmapImageRepForCachingDisplay(in: w.contentView!.bounds) {
        w.contentView!.cacheDisplay(in: w.contentView!.bounds, to: r)
        try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    }
    box.performClick(nil)
    buttons.first { $0.title == "保存" }!.performClick(nil)
    return (buttons.map { $0.title }.filter(names.contains), on, saved)
}
let turnedOff = toggleTeams(Config())
check(turnedOff.titles == ["微信", "钉钉", "腾讯会议", "企业微信", "Teams"] && turnedOff.wasOn, "设置窗口：五个软件都有勾选项，Teams 默认勾上")
check(turnedOff.saved?.apps.map { $0.name } == ["微信", "钉钉", "腾讯会议", "企业微信"], "设置窗口：取消 Teams 并保存，只少了 Teams")
let turnedOn = toggleTeams(turnedOff.saved!)
check(!turnedOn.wasOn && turnedOn.saved?.apps == Config.defaultApps, "设置窗口：再打开时 Teams 没勾，勾上保存后恢复")

print(failed == 0 ? "全部通过" : "有 \(failed) 项失败")
exit(failed == 0 ? 0 : 1)
