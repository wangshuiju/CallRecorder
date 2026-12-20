// 更新测试用：替换 Update/UpdateWindow.swift。不显示窗口，把要显示的内容写到 <配置目录>/update-ui.log，
// 自动测试往 <配置目录>/update-click 写按钮名就等于点它。其余代码和正式版完全相同。
import AppKit

final class UpdateWindow {
    enum Progress { case none, unknown, fraction(Double) }
    struct Page {
        var title: String
        var detail = ""
        var notes: String?
        var link: (String, () -> Void)?
        var progress = Progress.none
        var buttons: [(String, () -> Void)] = []
    }
    private var page: Page?
    private let click = Config.dir.appendingPathComponent("update-click")

    init() { Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.poll() } }

    private func out(_ s: String) {
        let url = Config.dir.appendingPathComponent("update-ui.log")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        h.seekToEndOfFile(); h.write(Data((s + "\n").utf8)); try? h.close()
    }
    private func poll() {
        guard let name = try? String(contentsOf: click, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        try? FileManager.default.removeItem(at: click)
        if name == "菜单" { return Updater.shared.check() }
        if name == "看菜单" { return out("菜单：" + Updater.shared.menuTitle) }
        if name == "下载模型" { return out(Transcriber.installModel() ? "开始下载模型" : "没能开始下载模型") }
        guard let b = page?.buttons.first(where: { $0.0 == name }) else { return out("没有按钮：\(name)") }
        b.1()
    }

    func show(_ p: Page, activate: Bool = true) {
        page = p
        out("窗口：\(p.title)｜\(p.detail)｜\(p.buttons.map { "[\($0.0)]" }.joined())\(activate ? "" : "（不抢焦点）")")
    }
    func setProgress(_ p: Progress, _ text: String? = nil) { if let text { out("进度：\(text)") } }
    func focus() { out("提到最前") }
    func close() { if page != nil { out("关窗") }; page = nil }
}
