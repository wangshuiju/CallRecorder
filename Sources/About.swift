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

/// 设置窗口「关于」一行：协议和第三方组件署名。
enum Credits {
    static func show() {
        Dialog.show(AppInfo.display, """
            免费开源软件，GPL-3.0 协议。

            本地转写使用 SenseVoiceSmall 模型（阿里巴巴 FunASR / FunAudioLLM），按 FunASR Model License 1.1 使用。
            识别引擎 sherpa-onnx（k2-fsa，Apache-2.0），ONNX Runtime（Microsoft，MIT），语音检测 silero-vad（Silero Team，MIT）。
            自动更新 Sparkle（MIT）。

            其他第三方组件见完整声明。
            """, buttons: ["好", "查看完整声明"]) {
            if $0 == 1, let u = Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "txt") { NSWorkspace.shared.open(u) }
        }
    }
}
