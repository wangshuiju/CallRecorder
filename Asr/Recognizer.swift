import AVFoundation

struct AsrError: Error { let message: String; init(_ m: String) { message = m } }

/// SenseVoice Small（sherpa-onnx C API）：分块读 m4a → silero VAD 切句 → 逐句识别。
/// 不把整段录音读进内存，2 小时录音的峰值内存和 4 分钟的差不多。
final class Recognizer {
    private let rec: OpaquePointer
    private let vadPath: String

    init(vad: URL) throws {
        var c = SherpaOnnxOfflineRecognizerConfig()
        c.feat_config.sample_rate = Int32(Transcript.sampleRate)
        c.feat_config.feature_dim = 80
        c.model_config.num_threads = 2   // 4 线程只快一点，CPU 却多用一倍多
        c.model_config.sense_voice.use_itn = 1
        let r = Self.cStrings([Model.dir.appendingPathComponent("model.int8.onnx").path,
                               Model.dir.appendingPathComponent("tokens.txt").path, "zh", "greedy_search"]) { p in
            c.model_config.sense_voice.model = p[0]
            c.model_config.tokens = p[1]
            c.model_config.sense_voice.language = p[2]   // 自动识别语言会冒出日文假名，固定中文
            c.decoding_method = p[3]
            return SherpaOnnxCreateOfflineRecognizer(&c)
        }
        guard let r else { throw AsrError("模型加载失败") }
        rec = r
        vadPath = vad.path
    }
    deinit { SherpaOnnxDestroyOfflineRecognizer(rec) }

    /// 从 offset（16 kHz 采样点）开始识别到结尾，每识别完一句调一次 onSentence。
    func run(_ file: AVAudioFile, from offset: Int, onSentence: (Sentence) throws -> Void) throws {
        var vc = SherpaOnnxVadModelConfig()
        vc.silero_vad.threshold = 0.5
        vc.silero_vad.min_silence_duration = 0.5
        vc.silero_vad.min_speech_duration = 0.25
        vc.silero_vad.max_speech_duration = 20
        vc.silero_vad.window_size = 512
        vc.sample_rate = Int32(Transcript.sampleRate)
        vc.num_threads = 1
        let v = Self.cStrings([vadPath]) { p in
            vc.silero_vad.model = p[0]
            return SherpaOnnxCreateVoiceActivityDetector(&vc, 30)
        }
        guard let vad = v else { throw AsrError("语音检测模型加载失败") }
        defer { SherpaOnnxDestroyVoiceActivityDetector(vad) }

        func drain() throws {
            while SherpaOnnxVoiceActivityDetectorEmpty(vad) == 0 {
                guard let seg = SherpaOnnxVoiceActivityDetectorFront(vad), let st = SherpaOnnxCreateOfflineStream(rec) else { throw AsrError("识别引擎出错") }
                defer { SherpaOnnxDestroyOfflineStream(st); SherpaOnnxDestroySpeechSegment(seg); SherpaOnnxVoiceActivityDetectorPop(vad) }
                SherpaOnnxAcceptWaveformOffline(st, Int32(Transcript.sampleRate), seg.pointee.samples, seg.pointee.n)
                SherpaOnnxDecodeOfflineStream(rec, st)
                guard let r = SherpaOnnxGetOfflineStreamResult(st) else { throw AsrError("识别引擎出错") }
                defer { SherpaOnnxDestroyOfflineRecognizerResult(r) }
                let start = offset + Int(seg.pointee.start)
                try onSentence(Sentence(start: start, end: start + Int(seg.pointee.n),
                                        text: String(cString: r.pointee.text).trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }

        let inFmt = file.processingFormat
        let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Transcript.sampleRate), channels: 1, interleaved: false)!
        guard let conv = AVAudioConverter(from: inFmt, to: outFmt),
              let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: 32768),
              let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: 16384) else { throw AsrError("录音格式不支持") }
        conv.downmix = true
        file.framePosition = min(file.length, AVAudioFramePosition(Double(offset) * inFmt.sampleRate / Double(Transcript.sampleRate)))

        var pending: [Float] = []
        var readError: Error?
        var ended = false
        while !ended {
            try autoreleasepool {
                var convError: NSError?
                let status = conv.convert(to: outBuf, error: &convError) { _, st in
                    if file.framePosition < file.length {
                        do {
                            try file.read(into: inBuf)
                            if inBuf.frameLength > 0 { st.pointee = .haveData; return inBuf }
                        } catch { readError = error }
                    }
                    st.pointee = .endOfStream
                    return nil
                }
                // 读到一半出错要报出来，不能当成录音结束，否则会少半段文字
                if let e = readError ?? convError { throw AsrError("录音文件读取出错：\(e.localizedDescription)") }
                pending += UnsafeBufferPointer(start: outBuf.floatChannelData![0], count: Int(outBuf.frameLength))
                var i = 0
                try pending.withUnsafeBufferPointer { p in
                    while i + 512 <= p.count {
                        SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, p.baseAddress! + i, 512)
                        i += 512
                        try drain()
                    }
                }
                pending.removeFirst(i)
                ended = status == .endOfStream || status == .error
            }
        }
        guard file.framePosition >= file.length else { throw AsrError("录音文件没有读完") }
        SherpaOnnxVoiceActivityDetectorFlush(vad)
        try drain()
    }

    /// 引擎只在创建时读这些字符串
    private static func cStrings<T>(_ s: [String], _ body: ([UnsafePointer<CChar>]) -> T) -> T {
        let p = s.map { strdup($0)! }
        defer { p.forEach { free($0) } }
        return body(p.map { UnsafePointer($0) })
    }
}
