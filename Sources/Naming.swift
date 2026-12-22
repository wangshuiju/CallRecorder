import Foundation

/// 结果文件夹、文件的命名和解析。单独成文件，方便测试。
enum Naming {
    private static func fmt(_ f: String) -> DateFormatter {
        let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.dateFormat = f; return d
    }
    private static let dayF = fmt("yyyy-MM-dd")
    private static let timeF = fmt("HH-mm-ss")
    private static let dayTimeF = fmt("yyyy-MM-dd HH-mm-ss")
    private static let stampF = fmt("yyyyMMdd_HHmm")
    private static let isoF = ISO8601DateFormatter()

    /// 结果文件夹里放录音中分段的隐藏子目录（seg_00001.aac …），录完合并后删除
    static let segmentsDir = ".录音中"
    /// 录音笔（用户在菜单里主动开的录音）在文件夹、文件、逐字稿、通知里的名字
    static let memo = "录音笔"
    static func day(_ d: Date) -> String { dayF.string(from: d) }

    /// 一次通话的结果文件夹：<根>/2026-12-17/14-00-05_腾讯会议/（24 小时制，同一秒重名时加 _2）
    static func sessionDir(root: URL, start: Date, app: String) -> URL {
        let day = root.appendingPathComponent(dayF.string(from: start))
        let base = "\(timeF.string(from: start))_\(app)"
        var url = day.appendingPathComponent(base)
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) { url = day.appendingPathComponent("\(base)_\(i)"); i += 1 }
        return url
    }

    /// 从「2026-12-17」+「14-00-05_腾讯会议」解析出开始时间和软件名
    static func parseSessionDir(day: String, name: String) -> (Date, String)? {
        let parts = name.split(separator: "_", maxSplits: 1)
        guard parts.count == 2, let d = dayTimeF.date(from: "\(day) \(parts[0])") else { return nil }
        return (d, String(parts[1]))
    }
    /// 给人看的通话开始时间：今天的写「14:05」，以前的写「12月18日 14:05」
    static func spoken(_ start: Date) -> String {
        fmt(Calendar.current.isDateInToday(start) ? "HH:mm" : "M月d日 HH:mm").string(from: start)
    }
    /// 一个转写任务的通话开始时间，从结果文件夹名取
    static func start(of job: TranscribeJob) -> Date {
        let dir = URL(fileURLWithPath: job.audio).deletingLastPathComponent()
        return parseSessionDir(day: dir.deletingLastPathComponent().lastPathComponent, name: dir.lastPathComponent)?.0 ?? job.recordedAt
    }
    static func stamp(_ d: Date) -> String { stampF.string(from: d) }
    static func iso(_ d: Date) -> String { isoF.string(from: d) }

    /// 例：20261217_1400_腾讯会议_45min
    static func fileBase(start: Date, app: String, seconds: Double) -> String {
        "\(stamp(start))_\(app)_\(max(1, Int((seconds / 60).rounded())))min"
    }

    static func uniqueURL(dir: URL, base: String, ext: String) -> URL {
        var url = dir.appendingPathComponent(base).appendingPathExtension(ext)
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base)_\(i)").appendingPathExtension(ext); i += 1
        }
        return url
    }

    static func db(_ peak: Float) -> String {
        peak <= 0 ? "-inf" : String(format: "%.1f", 20 * log10(peak))
    }
}
