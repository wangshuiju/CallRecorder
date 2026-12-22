// 实测用：通过辅助功能接口看和点某个 App 的窗口、菜单，不动鼠标。要给终端「辅助功能」权限。
// 用法（<bundle id> 也可以写进程号，同一个 App 开了几份时用）：
//       ui text <bundle id>            窗口里的全部文字
//       ui press <bundle id> <按钮名>   点按钮
//       ui menu <bundle id> [菜单项]     打开菜单栏图标的菜单，列出各项；给了名字就点它
//       ui shot <bundle id> <文件.png>  打开菜单，只截菜单这一块，再关上
//       ui window <bundle id>          窗口编号（给 screencapture -l 用）
//       ui idle                        键盘鼠标多少秒没动
import AppKit
import ApplicationServices
let a = CommandLine.arguments
func attr(_ e: AXUIElement, _ k: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil }
func kids(_ e: AXUIElement) -> [AXUIElement] { attr(e, "AXChildren") as? [AXUIElement] ?? [] }
func all(_ e: AXUIElement) -> [AXUIElement] { [e] + kids(e).flatMap(all) }
func role(_ e: AXUIElement) -> String { attr(e, "AXRole") as? String ?? "" }
func text(_ e: AXUIElement) -> String { [attr(e, "AXTitle"), attr(e, "AXValue")].compactMap { $0 as? String }.first { !$0.isEmpty } ?? "" }
func fail(_ s: String) -> Never { print(s); exit(1) }
if a[1] == "idle" { print(Int(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!))); exit(0) }
guard let app = Int32(a[2]).flatMap({ NSRunningApplication(processIdentifier: $0) }) ?? NSRunningApplication.runningApplications(withBundleIdentifier: a[2]).first else { fail("没有运行：\(a[2])") }
let root = AXUIElementCreateApplication(app.processIdentifier)
let windows = attr(root, "AXWindows") as? [AXUIElement] ?? []
switch a[1] {
case "text": for e in windows.flatMap(all) where ["AXStaticText", "AXButton", "AXTextArea"].contains(role(e)) { print(role(e) == "AXButton" ? "[\(text(e))]" : text(e)) }
case "press":
    guard let b = windows.flatMap(all).first(where: { role($0) == "AXButton" && text($0) == a[3] }) else { fail("找不到按钮 \(a[3])") }
    AXUIElementPerformAction(b, "AXPress" as CFString)
case "menu":
    guard let bar = attr(root, "AXExtrasMenuBar"), let icon = kids(bar as! AXUIElement).first else { fail("没有菜单栏图标") }
    DispatchQueue.global().async { AXUIElementPerformAction(icon, "AXPress" as CFString) }   // 菜单开着时这个调用不返回
    usleep(600_000)
    let items = all(icon).filter { role($0) == "AXMenuItem" && !text($0).isEmpty }
    if a.count > 3 {
        guard let i = items.first(where: { text($0).contains(a[3]) }) else { AXUIElementPerformAction(kids(icon)[0], "AXCancel" as CFString); fail("找不到菜单项 \(a[3])") }
        AXUIElementPerformAction(i, "AXPress" as CFString)
    } else {
        items.forEach { print(text($0)) }
        AXUIElementPerformAction(kids(icon)[0], "AXCancel" as CFString)
    }
case "shot":
    guard let bar = attr(root, "AXExtrasMenuBar"), let icon = kids(bar as! AXUIElement).first else { fail("没有菜单栏图标") }
    DispatchQueue.global().async { AXUIElementPerformAction(icon, "AXPress" as CFString) }
    usleep(800_000)
    let menus = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]])
        .filter { $0[kCGWindowOwnerPID as String] as? Int32 == app.processIdentifier && $0[kCGWindowLayer as String] as? Int == 101 }
    if let n = menus.first?[kCGWindowNumber as String] {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-x", "-o", "-l", "\(n)", a[3]]
        try! p.run(); p.waitUntilExit()
    }
    if let m = kids(icon).first { AXUIElementPerformAction(m, "AXCancel" as CFString) }
    if menus.isEmpty { fail("菜单没有打开") }
case "window":
    for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
    where w[kCGWindowOwnerPID as String] as? Int32 == app.processIdentifier && w[kCGWindowLayer as String] as? Int != 25 { print(w[kCGWindowNumber as String]!) }
default: fail("没有这个命令")
}
