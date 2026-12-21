// 软件清单自测：识别企业微信、旧配置迁移、文件命名。不碰音频设备，不碰正式版配置。
import Foundation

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
check(apps.map { $0.name } == ["微信", "钉钉", "腾讯会议", "企业微信"], "新装默认四个软件")

// ---- 2. 配置迁移 ----
func decode(_ json: String) -> Config { try! JSONDecoder().decode(Config.self, from: Data(json.utf8)) }
let old = """
{"apps":[{"name":"微信","bundleID":"com.tencent.xinWeChat","appPath":"/Applications/WeChat.app"},
         {"name":"钉钉","bundleID":"com.alibaba.DingTalkMac","appPath":"/Users/x/DingTalk.app"},
         {"name":"腾讯会议","bundleID":"com.tencent.meeting","appPath":"/Applications/TencentMeeting.app"}],
 "cooldownSeconds":30,"minDurationSeconds":45,"outputRoot":"/tmp/out"}
"""
let up = decode(old)
check(up.apps.map { $0.name } == ["微信", "钉钉", "腾讯会议", "企业微信"], "0.5.x 配置升级：补上企业微信")
check(up.apps.first { $0.name == "钉钉" }?.appPath == "/Users/x/DingTalk.app", "升级不丢用户改过的软件项")
check(up.cooldownSeconds == 30 && up.minDurationSeconds == 45 && up.outputRoot == "/tmp/out", "升级不丢其它设置")
check(decode(#"{"apps":[{"name":"微信","bundleID":"com.tencent.xinWeChat","appPath":"/Applications/WeChat.app"}]}"#).apps.map { $0.name } == ["微信", "企业微信"],
      "用户只开了微信：升级后微信 + 企业微信")
check(decode("{}").apps == Config.defaultApps, "没有 apps：用默认四个")

// 存盘再读：版本号写进去，用户之后关掉企业微信，不会被加回来
let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
let saved = String(data: try! enc.encode(up), encoding: .utf8)!
check(saved.contains("\"appsVersion\":2"), "存盘时写入 appsVersion")
var off = decode(saved); off.apps.removeAll { $0.name == "企业微信" }
let reread = decode(String(data: try! enc.encode(off), encoding: .utf8)!)
check(!reread.apps.contains { $0.name == "企业微信" } && reread.apps.count == 3, "用户关掉企业微信后再读，不会被加回")

// ---- 3. 命名 ----
let t = Date(timeIntervalSince1970: 1_766_000_000)   // 固定时刻，只检查格式
let root = FileManager.default.temporaryDirectory.appendingPathComponent("apps-test-\(getpid())")
defer { try? FileManager.default.removeItem(at: root) }
let dir = Naming.sessionDir(root: root, start: t, app: "企业微信")
check(dir.lastPathComponent.hasSuffix("_企业微信"), "文件夹名带「企业微信」：\(dir.lastPathComponent)")
let parsed = Naming.parseSessionDir(day: dir.deletingLastPathComponent().lastPathComponent, name: dir.lastPathComponent)
check(parsed?.1 == "企业微信" && parsed.map { abs($0.0.timeIntervalSince(t)) < 1 } == true, "文件夹名能解析回软件名和时间")
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let dir2 = Naming.sessionDir(root: root, start: t, app: "企业微信")
check(dir2.lastPathComponent == dir.lastPathComponent + "_2", "同一秒重名加 _2")
let p2 = Naming.parseSessionDir(day: dir2.deletingLastPathComponent().lastPathComponent, name: dir2.lastPathComponent)
check(p2?.1 == "企业微信_2" && Config().apps.first { p2!.1.hasPrefix($0.name + "_") }?.name == "企业微信", "重名文件夹按前缀仍认得出企业微信")
check(Naming.fileBase(start: t, app: "企业微信", seconds: 45 * 60).hasSuffix("_企业微信_45min"), "文件名：…_企业微信_45min")

print(failed == 0 ? "全部通过" : "有 \(failed) 项失败")
exit(failed == 0 ? 0 : 1)
