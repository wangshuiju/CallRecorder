// 「推荐给朋友」自测：剪贴板内容、提示窗口。用私有剪贴板，不动用户的系统剪贴板。
import AppKit

var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "通过：\(what)" : "失败：\(what)"); if !ok { failed += 1 } }

let url = "https://www.wangshuiju.com/solutions/call-recorder/"   // 与 Config.productPageURL 默认值一致，由 test-share.sh 核对
let board = NSPasteboard(name: NSPasteboard.Name("share-test-\(getpid())"))
check(Share.copy(productPage: url, to: board), "写入剪贴板成功")
let text = board.string(forType: .string) ?? ""
check(text.hasSuffix("官网地址：https://www.wangshuiju.com/solutions/call-recorder/"), "结尾是官网产品页地址")
check(text.hasPrefix("我找到了一个办公神器"), "开头是推荐语")
for k in ["会议和微信电话", "逐字稿", "隐私泄露", "开源免费"] { check(text.contains(k), "推荐语含「\(k)」") }
check((board.types ?? []).allSatisfy { [NSPasteboard.PasteboardType.string.rawValue, "NSStringPboardType"].contains($0.rawValue) }, "剪贴板只有纯文字（没有 rtf、html、链接等格式）")
check(!text.contains("\n"), "推荐语是一整段，没有换行")
board.clearContents()
check(Share.copy(productPage: "https://example.com/x", to: board) && board.string(forType: .string)!.hasSuffix("官网地址：https://example.com/x"), "地址跟着配置走，连点覆盖旧内容")

// 提示窗口：显示后约 seconds 秒自己消失
_ = NSApplication.shared
func visible() -> Int { NSApp.windows.filter { $0.isVisible }.count }
Toast.show(Share.toastText, seconds: 0.5)
check(visible() == 1, "提示窗口已显示")
Toast.show(Share.toastText, seconds: 0.5)
check(visible() == 1, "连点两次只留一个提示")
RunLoop.main.run(until: Date().addingTimeInterval(1))
check(visible() == 0, "约半秒后提示自动消失")
exit(failed == 0 ? 0 : 1)
