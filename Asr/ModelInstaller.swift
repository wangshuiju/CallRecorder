import CryptoKit
import Foundation

/// 下载模型：国内源在前，失败换官方源。支持续传；sha256 对了才改成正式名字。
/// 进度和结果打到标准输出，由录音程序读：GOT 已下字节数 / VERIFY 正在核对 / CONFIGURE 正在放到位 / ERROR 原因。
final class ModelInstaller: NSObject, URLSessionDataDelegate {
    /// 测试时用 CALLREC_MODEL_SOURCES（逗号分隔）换成别的地址。换了地址也要过同样的 sha256。
    private static let sources: [String] = ProcessInfo.processInfo.environment["CALLREC_MODEL_SOURCES"]?.split(separator: ",").map(String.init) ?? [
        // ModelScope（国内）。个人上传的副本，和官方逐字节一致，靠 sha256 保证
        "https://modelscope.cn/models/pengzhendong/sherpa-onnx-sense-voice-zh-en-ja-ko-yue/resolve/master",
        // sherpa-onnx 作者在 Hugging Face 的官方仓库
        "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main",
    ]
    private enum Problem: Error {
        case network(String), corrupt, disk(String)
        var text: String {
            switch self {
            case .network: return "网络不通"
            case .corrupt: return "文件不完整"
            case .disk(let s): return s
            }
        }
    }

    static func install() -> Int32 {
        let fm = FileManager.default
        do {
            do { try fm.createDirectory(at: Model.dir, withIntermediateDirectories: true) } catch { throw Problem.disk("模型文件夹不能写入") }
            let missing = Model.files.filter { sha256(Model.url($0)) != $0.sha256 }
            var done = Model.totalSize - missing.reduce(0) { $0 + $1.size }
            try checkSpace(for: missing)
            for f in missing {
                try? fm.removeItem(at: Model.url(f))
                try fetch(f, before: done, isLast: f.name == missing.last?.name)
                done += f.size
            }
            Log.info("模型下载：装好了")
            return 0
        } catch {
            let text = (error as? Problem)?.text ?? error.localizedDescription
            Log.error("模型下载：\(error)")
            say("ERROR \(text)")
            return 1
        }
    }

    private static func say(_ line: String) { print(line); fflush(stdout) }

    /// 转写前核对。不对就删掉，让菜单提示重新安装
    static func verify() -> Bool {
        let bad = Model.files.filter { sha256(Model.url($0)) != $0.sha256 }
        for f in bad {
            Log.error("模型文件损坏，已删除：\(f.name)")
            try? FileManager.default.removeItem(at: Model.url(f))
        }
        return bad.isEmpty
    }

    private static func checkSpace(for files: [Model.File]) throws {
        let have = files.reduce(Int64(0)) { $0 + size(Model.partURL($1)) }
        let need = files.reduce(Int64(0)) { $0 + $1.size } - have + 50_000_000   // 留一点余量
        let v = try? Model.dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // 前一个值算上系统可清理的空间，但在外接盘上会是 0
        let free = max(v?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v?.volumeAvailableCapacity ?? 0))
        if free < need { throw Problem.disk("磁盘空间不够（需要 \(need / 1_000_000) MB）") }
    }

    /// 两个文件挨个下。第一个很小，只在最后一个文件时说「正在核对」「正在放到位」，免得界面来回跳
    private static func fetch(_ f: Model.File, before: Int64, isLast: Bool) throws {
        var problem = Problem.network("没有下载地址")
        for s in sources {
            let host = URL(string: s)?.host ?? s
            var had: Int64
            repeat {   // 下到一半断了：只要这次有进展，就从断点接着下；没进展才换来源
                had = size(Model.partURL(f))
                do {
                    try ModelInstaller(f, before).download(URL(string: "\(s)/\(f.name)")!)
                    if isLast { say("VERIFY") }
                    guard sha256(Model.partURL(f)) == f.sha256 else { throw Problem.corrupt }
                    if isLast { say("CONFIGURE") }
                    try FileManager.default.moveItem(at: Model.partURL(f), to: Model.url(f))
                    Log.info("模型下载：\(f.name) 完成，来自 \(host)")
                    return
                } catch let p as Problem {
                    Log.error("模型下载：\(f.name) 从 \(host) 下载失败：\(p)")
                    if case .disk = p { throw p }
                    if case .corrupt = p { try? FileManager.default.removeItem(at: Model.partURL(f)) }   // 坏的不能接着续
                    problem = p
                }
            } while size(Model.partURL(f)) > had
        }
        throw problem
    }

    private static func size(_ u: URL) -> Int64 { (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int64 ?? 0 }

    private static func sha256(_ u: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: u) else { return nil }
        defer { try? h.close() }
        var sum = SHA256()
        while autoreleasepool(invoking: {
            guard let d = try? h.read(upToCount: 4 << 20), !d.isEmpty else { return false }
            sum.update(data: d)
            return true
        }) {}
        return sum.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: 单个文件、单个来源

    private let file: Model.File
    private let before: Int64                  // 前面几个文件的大小，算总进度用
    private var out: FileHandle!
    private var got: Int64 = 0
    private var shown = -1
    private var problem: Problem?
    private let finished = DispatchSemaphore(value: 0)

    private init(_ f: Model.File, _ before: Int64) { file = f; self.before = before }

    private func download(_ url: URL) throws {
        let part = Model.partURL(file)
        if !FileManager.default.fileExists(atPath: part.path) { FileManager.default.createFile(atPath: part.path, contents: nil) }
        do { out = try FileHandle(forWritingTo: part); got = Int64(try out.seekToEnd()) } catch { throw Problem.disk("模型文件夹不能写入") }
        defer { try? out.close() }
        guard got < file.size else { return }   // 上次下完了但没来得及核对
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        if got > 0 { req.setValue("bytes=\(got)-", forHTTPHeaderField: "Range") }
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        session.dataTask(with: req).resume()
        finished.wait()
        session.invalidateAndCancel()
        if let problem { throw problem }
        if got < file.size { throw Problem.network("提前断开") }
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse, completionHandler go: @escaping (URLSession.ResponseDisposition) -> Void) {
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        do {
            switch code {
            case 206: break
            case 200: got = 0; try out.truncate(atOffset: 0)   // 对方不支持续传：从头来
            default: problem = .network("HTTP \(code)"); return go(.cancel)
            }
            // 对方说的总大小不对：不是这个文件（例如被网页登录拦截）
            if r.expectedContentLength >= 0, got + r.expectedContentLength != file.size { problem = .corrupt; return go(.cancel) }
            go(.allow)
        } catch { problem = .disk("模型文件写入失败"); go(.cancel) }
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive d: Data) {
        guard problem == nil else { return }
        got += Int64(d.count)
        guard got <= file.size else { problem = .corrupt; return dataTask.cancel() }
        do { try out.write(contentsOf: d) } catch {
            let full = (error as NSError).code == NSFileWriteOutOfSpaceError || ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(ENOSPC)
            problem = .disk(full ? "磁盘空间不够" : "模型文件写入失败")
            return dataTask.cancel()
        }
        let p = Int((before + got) * 100 / Model.totalSize)
        if p != shown { shown = p; Self.say("GOT \(before + got)") }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        if problem == nil, let e { problem = .network(e.localizedDescription) }
        finished.signal()
    }
}
