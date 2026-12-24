// 录音笔状态机自测：直接用 Controller，测从外面不好触发的情况（睡眠、更新拦截、录音中改设置）。
// 由 tests/test-memo.sh 装进测试版 App 里运行：麦克风授权跟着 App 走。结果写到环境变量 MEMO_TEST_OUT 指的文件。
import AppKit

let out = ProcessInfo.processInfo.environment["MEMO_TEST_OUT"]!
var lines: [String] = []
func check(_ ok: Bool, _ what: String) { lines.append((ok ? "通过  " : "失败  ") + what) }

var config = Config.read()
let controller = Controller(config: config)
var ui = UIState()
var failures: [String] = []
controller.onUIChange = { ui = $0 }
controller.onMemoFailure = { failures.append($0) }

func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
func files(_ root: URL) -> [String] {
    (FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".m4a") }
}
func lastReason() -> String? { Queue.jobs().last?.job.meta?.stopReason }

// 用定时器起头，不用 DispatchQueue.main.async：那样会占住主队列，界面更新进不来
Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { _ in
    controller.start()
    wait(0.5)
    check(!controller.isRecording && !ui.isRecording, "空闲：不在录音")

    // 睡眠
    controller.startMemo(); controller.startMemo()   // 连点两下也只开一份
    wait(4)
    check(controller.isRecording, "录音笔录音中算「正在录音」：在线更新会等它结束")
    check(ui.memoOn && ui.recordingApps.isEmpty, "界面状态：录音笔开着，没有通话")
    let root = config.rootURL
    let other = root.deletingLastPathComponent().appendingPathComponent("新位置")
    config.outputRoot = other.path
    controller.apply(config)
    wait(0.5)
    check(controller.isRecording, "录音中改设置：不打断录音笔")
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
    check(!controller.isRecording && files(root).count == 1 && lastReason() == "电脑睡眠", "电脑要睡眠：睡前已经存好，只有一份录音")
    wait(0.5)
    check(!ui.isRecording, "睡眠后：界面回到监听")

    // 改过的设置从下一次开始用；不足 20 秒也保留
    controller.startMemo(); wait(2); controller.stopMemo(); wait(1.5)
    check(files(other).count == 1 && lastReason() == "用户结束", "下一次录音存到新位置；只录 2 秒也保留")

    // 没有在录时，结束和睡眠都不出错、不留文件
    controller.stopMemo()
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
    wait(0.3)
    check(files(root).count == 1 && files(other).count == 1 && failures.isEmpty, "没在录时收到结束、睡眠：什么都不做")

    // 录音中退出
    controller.startMemo(); wait(2); controller.shutdown()
    check(files(other).count == 2 && lastReason() == "程序退出", "录音中退出程序：退出前已经存好")

    lines.append("完")
    try! (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
    exit(0)
}
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
