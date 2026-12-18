import AppKit

/// 产品名和版本号。给人看的产品名只用 name；CallRecorder 只留作技术标识（配置目录、日志、仓库名、安装包名）。
/// 版本号：CFBundleShortVersionString（如 0.2.0）+ CFBundleVersion（构建号，打包时取 git 提交数）。
enum AppInfo {
    static let name = "小望听听"
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }
    /// 从系统创建本进程到现在的秒数（含系统加载程序的时间）
    static var secondsSinceLaunch: Double {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return -1 }
        let t = info.kp_proc.p_un.__p_starttime
        return Date().timeIntervalSince1970 - (Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
    }
    static var display: String { "\(name) \(version)（构建 \(build)）" }
}

/// 检查更新：访问 github.com/<repo>/releases/latest，GitHub 会跳转到最新版的 /releases/tag/v<版本>，
/// 从跳转后的地址取版本号，比当前新就提示去下载页。
/// 不用 api.github.com：匿名调用每个 IP 每小时只有 60 次，公司、校园网共用出口时很容易被限流。
/// 只在用户点「检查更新」时发一次请求（HEAD，不下载页面），平时不联网。不自动下载、不自动替换程序。
enum UpdateChecker {
    static func check(repo: String) {
        guard let url = URL(string: "https://github.com/\(repo)/releases/latest") else {
            return show("检查更新失败", "更新源配置不对：\(repo)", page: nil)
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "HEAD"
        URLSession.shared.dataTask(with: req) { _, resp, err in
            let http = resp as? HTTPURLResponse
            let result: (String, String, URL?)
            if let err {
                result = ("检查更新失败", "连不上 GitHub：\(err.localizedDescription)", nil)
            } else if http?.statusCode == 404 {
                result = ("检查更新失败", "找不到更新源 \(repo)。", nil)
            } else if let final = http?.url, let v = version(fromTagURL: final) {
                result = isNewer(v, than: AppInfo.version)
                    ? ("有新版本 \(v)", "当前是 \(AppInfo.version)。点「去下载」打开发布页，下载后拖进「应用程序」替换旧版即可，录音和设置都会保留。", final)
                    : ("已是最新版本", "当前 \(AppInfo.display)。", nil)
            } else if http?.statusCode == 200 {
                result = ("还没有发布版本", "更新源 \(repo) 上还没有正式发布的版本。", nil)
            } else {
                result = ("检查更新失败", "GitHub 返回 HTTP \(http?.statusCode ?? 0)。", nil)
            }
            Log.info("检查更新：\(result.0)")
            DispatchQueue.main.async { show(result.0, result.1, page: result.2) }
        }.resume()
    }

    /// https://github.com/o/r/releases/tag/v0.3.0 → "0.3.0"；不是 tag 地址返回 nil
    static func version(fromTagURL u: URL) -> String? {
        let c = u.pathComponents
        guard c.count >= 2, c[c.count - 2] == "tag" else { return nil }
        let tag = c[c.count - 1]
        return tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    }

    /// 按数字逐段比较：0.10.0 > 0.9.1
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    private static func show(_ title: String, _ text: String, page: URL?) {
        Dialog.show(title, text, buttons: page == nil ? ["好"] : ["去下载", "以后再说"]) { i in
            if let page, i == 0 { NSWorkspace.shared.open(page) }
        }
    }
}

/// 打赏小窗口：优先显示设计好的打赏卡片图（Resources/donate/donate-card.png），窗口按图片比例自适应；
/// 卡片图缺失时，退回两张收款码 + 一句随机的求 token 文案。
final class DonateWindow: NSObject, NSWindowDelegate {
    static let lines = [
        "请打赏我一点 token 费吧 🙏",
        "请支持作者的开发 token",
        "你的支持，是我 Claude 爆发的动力 💥",
        "作者的 token 快烧光了，你的支持可以让我们走得更远",
    ]
    private static var shared: DonateWindow?
    private let window: NSWindow

    static func show() {
        if shared == nil { shared = DonateWindow() }
        shared!.window.center()
        NSApp.activate(ignoringOtherApps: true)
        shared!.window.makeKeyAndOrderFront(nil)
    }

    private override init() {
        let content = Self.cardView() ?? Self.codesView()
        window = NSWindow(contentRect: NSRect(origin: .zero, size: content.fittingSize),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "打赏作者"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = content
    }

    private static func image(_ name: String, _ ext: String) -> NSImage? {
        Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "donate").flatMap(NSImage.init(contentsOf:))
    }

    /// 卡片图按像素比例缩放：宽度不超过 1000pt，也不超过屏幕可用宽度的 85%
    private static func cardView() -> NSView? {
        guard let img = image("donate-card", "png"), let rep = img.representations.first, rep.pixelsWide > 0 else { return nil }
        let screenW = NSScreen.main?.visibleFrame.width ?? 1200
        let w = min(1000, screenW * 0.85)
        let h = (w * CGFloat(rep.pixelsHigh) / CGFloat(rep.pixelsWide)).rounded()
        let v = NSImageView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        v.image = img
        v.imageScaling = .scaleProportionallyUpOrDown
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: w).isActive = true
        v.heightAnchor.constraint(equalToConstant: h).isActive = true
        return v
    }

    private static func codesView() -> NSView {
        let title = NSTextField(labelWithString: lines.randomElement()!)
        title.font = .boldSystemFont(ofSize: 18)
        title.alignment = .center
        let sub = NSTextField(labelWithString: "打赏完全自愿，不打赏也能一直免费用。录音只存在你自己的电脑上。")
        sub.textColor = .secondaryLabelColor
        sub.alignment = .center
        let codes = NSStackView(views: [code("wechat-pay", "微信"), code("alipay", "支付宝")])
        codes.spacing = 24
        let stack = NSStackView(views: [title, codes, sub])
        stack.orientation = .vertical
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        return stack
    }

    private static func code(_ file: String, _ caption: String) -> NSView {
        let img = NSImageView()
        img.image = image(file, "jpg")
        img.imageScaling = .scaleProportionallyUpOrDown
        img.translatesAutoresizingMaskIntoConstraints = false
        img.widthAnchor.constraint(equalToConstant: 240).isActive = true
        img.heightAnchor.constraint(equalToConstant: 340).isActive = true
        let label = NSTextField(labelWithString: caption)
        let v = NSStackView(views: [img, label])
        v.orientation = .vertical
        return v
    }

    func windowWillClose(_ n: Notification) { DonateWindow.shared = nil }
}
