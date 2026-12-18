import Foundation

/// 极简文件日志：~/Library/Logs/CallRecorder.log，超过 2MB 轮转一次。
enum Log {
    static let url = Instance.homeOverride?.appendingPathComponent("CallRecorder.log")
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/\(Instance.dirName).log")
    private static let q = DispatchQueue(label: "log")
    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f
    }()

    static func info(_ s: String) { write("INFO", s) }
    static func error(_ s: String) { write("ERROR", s) }

    private static func write(_ level: String, _ s: String) {
        let line = "\(fmt.string(from: Date())) [\(level)] \(s)\n"
        q.async {
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 2_000_000 {
                let old = url.appendingPathExtension("1")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
            }
            if isatty(STDERR_FILENO) != 0 { FileHandle.standardError.write(line.data(using: .utf8)!) }
        }
    }
}
