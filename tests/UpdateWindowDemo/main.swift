// 更新窗口各状态的截图演示：依次显示各页，每页用 screencapture 截窗口图存到 <目录>。窗口在屏幕上，约 1 秒一页。
// 用法由 tests/update-window-demo.sh 调用：UpdateWindowDemo <截图目录>
import AppKit

setvbuf(stdout, nil, _IOLBF, 0)
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp"
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let w = UpdateWindow()
let noop: () -> Void = {}
let pages: [(String, UpdateWindow.Page)] = [
    ("发现新版本", .init(title: "小望听听有新版本 0.5.1", detail: "新版本 0.5.1，当前版本 0.5.0。下载约 19 MB，装好后会自动重新打开，录音和设置都会保留。",
                    notes: "- 可以一键推荐给朋友\n- 打赏窗口文案更简洁", link: ("查看更新内容", noop), buttons: [("安装更新", noop), ("以后再说", noop)])),
    ("下载中", .init(title: "正在下载新版本 0.5.1", detail: "已下载 9.3 MB，共 19 MB", progress: .fraction(0.5), buttons: [("取消", noop)])),
    ("准备安装", .init(title: "新版本已经准备好", detail: "现在正在录音。结束后会自动安装并重新打开，不用管它。", buttons: [("现在安装", noop), ("好", noop)])),
    ("已更新", .init(title: "已更新到 0.5.1", detail: "录音、逐字稿和设置都还在，可以继续用了。", buttons: [("好", noop)])),
    ("出错", .init(title: "没有下载成功", detail: "网络断了，或者官网暂时打不开。可以过一会儿再试，也可以直接去官网下载安装包。", buttons: [("好", noop), ("去官网下载", noop)])),
]
func windowID() -> String {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
    let me = list.first { $0[kCGWindowOwnerPID as String] as? Int32 == getpid() && ($0[kCGWindowLayer as String] as? Int) != 25 && ($0[kCGWindowName as String] as? String)?.contains("更新") == true }
    return me.map { "\($0[kCGWindowNumber as String]!)" } ?? ""
}
var i = 0
func next() {
    guard i < pages.count else { exit(0) }
    let (name, page) = pages[i]; i += 1
    w.show(page)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
        let id = windowID()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-l", id, "\(outDir)/\(name).png"]
        try? p.run(); p.waitUntilExit()
        print("\(name) 窗口 \(id) 已截图")
        next()
    }
}
DispatchQueue.main.async { next() }
app.run()
