import AVFoundation

/// 处理转写队列，做完就退出。
enum Worker {
    private static let partsDir = Queue.workDir.appendingPathComponent("parts")
    private static let mixDir = Queue.workDir.appendingPathComponent("tmp")
    private static let maxAttempts = 3

    static func run() -> Int32 {
        setpriority(PRIO_PROCESS, 0, 10)   // 让着录音和用户正在用的程序
        let fm = FileManager.default
        try? fm.createDirectory(at: partsDir, withIntermediateDirectories: true)
        // 同一时间只有一个进程在转写。进程退出时锁自动放开
        let fd = open(Queue.workDir.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { Log.info("转写：已有实例在运行，退出"); return WorkerExit.busy }
        try? fm.removeItem(at: mixDir)     // 上次中途被杀留下的临时混音

        var recognizer: Recognizer?
        while let (url, job) = Queue.jobs().first(where: { $0.job.status == "pending" }) {   // 每次重读：会有新录音入队
            do {
                if recognizer == nil, needsModel(job) {
                    guard ModelInstaller.verify() else { return WorkerExit.badModel }
                    recognizer = try Recognizer(vad: Bundle.main.url(forResource: "silero_vad", withExtension: "onnx")!)
                }
                try process(url, job, recognizer)
            } catch {
                fail(url, (error as? AsrError)?.message ?? error.localizedDescription)
            }
            print("HANDLED \(url.lastPathComponent)"); fflush(stdout)   // 录音程序读到就去通知用户
        }
        Log.info("转写：队列处理完")
        return WorkerExit.ok
    }

    /// 已经有逐字稿，而且不是这个任务自己写的：不重转、不覆盖
    private static func hasForeignTranscript(_ job: TranscribeJob) -> Bool {
        job.outputs.isEmpty && Queue.hasTranscript(URL(fileURLWithPath: job.audio))
    }
    private static func needsModel(_ job: TranscribeJob) -> Bool {
        !hasForeignTranscript(job) && FileManager.default.fileExists(atPath: job.audio)
    }

    private static func fail(_ url: URL, _ reason: String) {
        guard var job = Queue.jobs().first(where: { $0.url == url })?.job else { return }
        job.status = "failed"; job.lastError = reason
        Queue.save(job, to: url)
        Log.error("转写：\(url.deletingPathExtension().lastPathComponent) 没转成：\(reason)")
    }

    private static func process(_ url: URL, _ old: TranscribeJob, _ recognizer: Recognizer?) throws {
        var job = old
        let audio = URL(fileURLWithPath: job.audio), name = Queue.base(audio)
        let fm = FileManager.default
        let part = partsDir.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".jsonl")   // 和任务文件同名：录音同名也不会串
        func finish(_ note: String) {
            job.status = "done"; job.doneAt = Date(); job.attempts = 0; job.lastError = nil
            Queue.save(job, to: url)
            try? fm.removeItem(at: part)
            Log.info("转写：\(name) \(note)")
        }
        if hasForeignTranscript(job) {
            job.notify = false
            return finish("已经有逐字稿，不重转")
        }
        guard fm.fileExists(atPath: audio.path) else {
            // 结果文件夹还在，只是这个录音没了：用户自己删的，不算失败，也不通知
            guard fm.fileExists(atPath: Config.read().rootURL.path) else { throw AsrError("存放录音的文件夹打不开") }
            job.notify = false
            finish("录音已被删除，不转")
            job.status = "skipped"
            return Queue.save(job, to: url)
        }

        // 断点：每识别完一句就追加一行，重来时从最后一句的结尾接着转
        var sentences = checkpoint(part)
        job.attempts += 1
        guard job.attempts <= maxAttempts else { throw AsrError("转写程序多次意外退出") }
        Queue.save(job, to: url)
        let started = Date(), offset = sentences.last?.end ?? 0
        Log.info("转写：开始 \(name)" + (offset > 0 ? "，从 \(offset / Transcript.sampleRate) 秒处接着转" : ""))

        // 0.3 及更早的录音左右分开，先合成双方都有的声音（对方太小声时会放大），用完即删
        let meta = job.meta ?? Meta.load(audio)   // 0.5.2 及更早的录音：信息在录音旁边的同名 .json
        let split = meta != nil && meta?.mixed != true
        let mix = mixDir.appendingPathComponent(audio.lastPathComponent)
        defer { try? fm.removeItem(at: mix) }
        if split {
            try fm.createDirectory(at: mixDir, withIntermediateDirectories: true)
            do { try Mix.make(from: audio, to: mix) } catch { throw AsrError("录音文件打不开：\(error)") }
        }
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: split ? mix : audio) } catch { throw AsrError("录音文件打不开或已损坏") }

        if !fm.fileExists(atPath: part.path) { fm.createFile(atPath: part.path, contents: nil) }
        let log = try FileHandle(forWritingTo: part)
        defer { try? log.close() }
        try log.seekToEnd()
        let enc = JSONEncoder()
        try recognizer!.run(file, from: offset) { s in
            try log.write(contentsOf: enc.encode(s) + Data("\n".utf8))
            sentences.append(s)
            if job.attempts > 1 { job.attempts = 1; Queue.save(job, to: url) }   // 有进展就重新计数
        }

        let t = Transcript(seconds: Double(file.length) / file.processingFormat.sampleRate, sentences: sentences.filter { !$0.text.isEmpty })
        let out = Queue.transcript(audio)
        if hasForeignTranscript(job) { return finish("转写期间已有逐字稿，不覆盖") }
        job.outputs = [out.path]
        Queue.save(job, to: url)
        try write(t.text(audio: audio, app: job.app, meta: meta), to: out)
        finish(String(format: "完成，录音 %.0fs，用时 %.0fs，%d 句", t.seconds, Date().timeIntervalSince(started), t.sentences.count))
    }

    /// 写完强制落盘，再把任务标成完成：突然断电也不会出现「标了完成、文件却是空的」
    private static func write(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        let h = try FileHandle(forReadingFrom: url)
        _ = fcntl(h.fileDescriptor, F_FULLFSYNC)
        try h.close()
    }

    /// 读断点。断电可能留下半行：只认开头连续完整的行，后面的截掉
    private static func checkpoint(_ url: URL) -> [Sentence] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder()
        var good: [Sentence] = [], bytes = 0
        for line in data.split(separator: 10, omittingEmptySubsequences: false).dropLast() {   // 最后一个换行之后的是半行
            guard let s = try? dec.decode(Sentence.self, from: line) else { break }
            good.append(s)
            bytes += line.count + 1
        }
        if bytes != data.count { try? data.prefix(bytes).write(to: url, options: .atomic) }
        return good
    }
}
