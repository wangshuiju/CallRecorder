import Foundation

/// 本地语音转文字模型（SenseVoice Small int8，2024-07-17 版）。不随安装包带，用户在菜单里点一次下载。
/// 2025-09-09 版实测没有标点，不要换。
enum Model {
    struct File { let name: String; let size: Int64; let sha256: String }
    static let files = [
        File(name: "tokens.txt", size: 315_894, sha256: "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc"),
        File(name: "model.int8.onnx", size: 239_233_841, sha256: "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51"),
    ]
    static var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }

    static let dir = Config.dir.appendingPathComponent("models/sense-voice-small-int8-2024-07-17")
    static func url(_ f: File) -> URL { dir.appendingPathComponent(f.name) }
    /// 没下完的文件。核对过 sha256 才改成正式名字，所以半截文件不会被当成装好
    static func partURL(_ f: File) -> URL { dir.appendingPathComponent(f.name + ".part") }

    /// 装好了没有。只看正式名字和大小，够快，菜单每次打开都能查；内容在每次转写前核对
    static var isReady: Bool {
        files.allSatisfy { (try? FileManager.default.attributesOfItem(atPath: url($0).path))?[.size] as? Int64 == $0.size }
    }
}
