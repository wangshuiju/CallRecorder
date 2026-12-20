import Foundation

/// 一句话：在录音里的位置（16 kHz 采样点）和文字
struct Sentence: Codable {
    var start: Int
    var end: Int
    var text: String
}

/// 逐字稿，渲染成 md / txt
struct Transcript {
    static let sampleRate = 16000
    var seconds: Double
    var sentences: [Sentence]

    private static func clock(_ s: Int) -> String {
        s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }
    private static let localF: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
    }()
    private static func local(_ iso: String) -> String { ISO8601DateFormatter().date(from: iso).map { localF.string(from: $0) } ?? iso }

    func markdown(audio: URL, meta: Meta?) -> String {
        var md = "# \(audio.deletingPathExtension().lastPathComponent)\n\n- 录音文件：`\(audio.path)`\n"
        if let m = meta { md += "- 来源：\(m.app)\n- 时间：\(Self.local(m.start)) → \(Self.local(m.end))\n" }
        md += "- 时长：\(Self.clock(Int(seconds.rounded())))\n"
        md += "- 转写：本地模型 SenseVoice Small，录音没有离开这台电脑\n"
        md += "- 生成时间：\(Self.localF.string(from: Date()))\n\n## 逐字稿\n\n"
        if sentences.isEmpty { md += "（没有识别到说话声）\n" }
        for s in sentences { md += "`\(Self.clock(s.start / Self.sampleRate))` \(s.text)\n\n" }
        return md
    }

    var plainText: String {
        sentences.isEmpty ? "（没有识别到说话声）\n"
            : sentences.map { "[\(Self.clock($0.start / Self.sampleRate))] \($0.text)\n" }.joined()
    }
}
