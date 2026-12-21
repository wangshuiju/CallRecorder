import Foundation

/// 一句话：在录音里的位置（16 kHz 采样点）和文字
struct Sentence: Codable {
    var start: Int
    var end: Int
    var text: String
}

/// 逐字稿，渲染成一个 txt：开头是会议基础信息，空一行后是带时间戳的正文。纯文字，不用 Markdown 符号
struct Transcript {
    static let sampleRate = 16000
    var seconds: Double
    var sentences: [Sentence]

    private static func clock(_ s: Int) -> String {
        s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }
    /// 例：45 分 12 秒、1 小时 2 分 3 秒、26 秒
    private static func spokenLength(_ s: Int) -> String {
        s >= 3600 ? "\(s / 3600) 小时 \(s / 60 % 60) 分 \(s % 60) 秒" : s >= 60 ? "\(s / 60) 分 \(s % 60) 秒" : "\(s) 秒"
    }
    private static func fmt(_ f: String) -> DateFormatter {
        let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.dateFormat = f; return d
    }
    private static let dayF = fmt("yyyy-MM-dd"), timeF = fmt("HH:mm:ss"), stampF = fmt("yyyy-MM-dd HH:mm:ss")

    /// app：任务里记的软件名；meta 没有时（更早的录音、手动转的录音）从结果文件夹名取开始时间和软件
    func text(audio: URL, app: String, meta: Meta?) -> String {
        let dir = audio.deletingLastPathComponent()
        let folder = Naming.parseSessionDir(day: dir.deletingLastPathComponent().lastPathComponent, name: dir.lastPathComponent)
        let iso = ISO8601DateFormatter()
        let start = meta.flatMap { iso.date(from: $0.start) } ?? folder?.0
        let end = meta.flatMap { iso.date(from: $0.end) }
        let name = [meta?.app, app, folder?.1].compactMap { $0 }.first { !$0.isEmpty }

        var lines = ["会议基础信息"]
        if let name { lines.append("软件：\(name)") }
        if let start { lines += ["日期：\(Self.dayF.string(from: start))", "开始时间：\(Self.timeF.string(from: start))"] }
        if let end { lines.append("结束时间：\(Self.timeF.string(from: end))") }
        lines.append("时长：\(Self.spokenLength(Int(seconds.rounded())))")
        lines.append("录音文件：\(audio.lastPathComponent)")
        lines.append("转写方式：本地模型 SenseVoice Small，录音没有离开这台电脑")
        lines.append("生成时间：\(Self.stampF.string(from: Date()))")
        return lines.joined(separator: "\n") + "\n\n" + body
    }

    private var body: String {
        sentences.isEmpty ? "（没有识别到说话声）\n"
            : sentences.map { "[\(Self.clock($0.start / Self.sampleRate))] \($0.text)\n" }.joined()
    }
}
