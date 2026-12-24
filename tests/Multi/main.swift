// 多个软件同时通话的状态机自测：睡眠、醒来、录音中改设置、退出。这几种从外面不好触发。
// 由 tests/test-multi.sh 装进测试版 App 里运行，模拟通话也由它开。结果写到环境变量 MULTI_TEST_OUT 指的文件。
import AppKit

let out = ProcessInfo.processInfo.environment["MULTI_TEST_OUT"]!
var lines: [String] = []
func check(_ ok: Bool, _ what: String) { lines.append((ok ? "通过  " : "失败  ") + what) }

// ---- 菜单文字 ----
func line(_ apps: [String], _ memo: Bool) -> String { var s = UIState(); s.recordingApps = apps; s.memoOn = memo; return s.recordingLine }
check(line(["微信"], false) == "正在录音", "菜单：只有一个通话时和以前一样")
check(line([], true) == "正在录音：录音笔" && line(["微信"], true) == "正在录音：微信通话和录音笔", "菜单：有录音笔时和以前一样")
check(line(["微信", "腾讯会议"], false) == "正在录音：微信通话和腾讯会议通话", "菜单：两个通话")
check(line(["微信", "腾讯会议", "企业微信"], true) == "正在录音：微信通话、腾讯会议通话、企业微信通话和录音笔", "菜单：三个通话和录音笔")

let full = Config.read()
var config = full
config.apps = Array(full.apps.prefix(2))     // 第三个软件先不监听
let controller = Controller(config: config)
var ui = UIState()
controller.onUIChange = { ui = $0 }
func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
func until(_ seconds: Double, _ ok: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if ok() { return true }; wait(0.1) }
    return ok()
}
let root = config.rootURL
func all() -> [String] { FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String] ?? [] }
func files(_ app: String = "") -> Int { all().filter { $0.hasSuffix(".m4a") && $0.contains("_\(app)") }.count }
func unfinished() -> Bool { all().contains { $0.hasSuffix(Naming.segmentsDir) } }
func reasons(_ r: String) -> Int { Queue.jobs().filter { $0.job.meta?.stopReason == r }.count }

Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { _ in
    let env = ProcessInfo.processInfo.environment
    let calls = full.apps.map { a -> Process in
        let p = Process()
        p.executableURL = URL(fileURLWithPath: a.appPath + "/Contents/MacOS/FakeCall")
        p.arguments = [env["MULTI_TEST_WAV"]!, "in:300"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try! p.run()
        return p
    }
    controller.start()
    check(until(10) { ui.recordingApps.count == 2 }, "两个软件都在录")
    controller.startMemo()
    _ = until(5) { ui.memoOn }
    config.apps = full.apps
    controller.apply(config)     // 录音中勾上第三个软件：都录完才换
    wait(3)
    check(ui.recordingApps.count == 2 && controller.isRecording, "录音中改设置：不打断正在录的")

    // 睡眠：软件都还没放开麦克风
    let center = NSWorkspace.shared.notificationCenter
    center.post(name: NSWorkspace.willSleepNotification, object: nil)
    check(files() == 3 && reasons("电脑睡眠") == 3 && !unfinished(), "电脑要睡眠：两个通话和录音笔都在睡前存好")
    check(!controller.isRecording, "睡眠前不会又开始录还没挂断的通话")
    wait(1)
    check(!ui.isRecording && !controller.isRecording, "等着睡眠时：界面不显示在录")

    // 醒来：还在通话的接着录，新设置也生效了
    center.post(name: NSWorkspace.didWakeNotification, object: nil)
    check(until(10) { ui.recordingApps.count == 3 }, "醒来后还在通话：三个都接着录，新勾上的软件也在内")
    wait(3)

    // 一个挂断后还在等，这时退出：全都要存好，也不会在退出途中又开始录
    calls[0].terminate(); wait(1)
    controller.shutdown()
    check(files() == 6 && reasons("程序退出") == 3 && !unfinished(), "退出程序：三个通话都存好，没有留下没收尾的")
    check(!controller.isRecording, "退出途中不会又开始录")
    check(full.apps.allSatisfy { files($0.name) >= 1 }, "三个软件各有自己的录音")

    calls.forEach { $0.terminate() }
    lines.append("完")
    try! (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
    exit(0)
}
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
