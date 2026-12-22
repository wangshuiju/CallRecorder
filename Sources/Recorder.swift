import AudioToolbox
import CoreAudio
import Foundation

enum RecorderError: Error, CustomStringConvertible {
    case coreAudio(String, OSStatus)
    case noAudio   // 分段里一帧音频都没有
    /// 音频设备的问题（不是文件的问题）
    var isAudio: Bool { if case .coreAudio = self { return true } else { return false } }
    var description: String {
        switch self {
        case let .coreAudio(what, st): return "\(what) 失败 (OSStatus \(st))"
        case .noAudio: return "没有任何音频"
        }
    }
}

@inline(__always) private func check(_ st: OSStatus, _ what: String) throws {
    if st != noErr { throw RecorderError.coreAudio(what, st) }
}

/// 一次通话的录音：麦克风（本人）和目标软件的输出（对方）。micOnly = 录音笔：只录麦克风，不建 Tap，对方那一路是静音。
/// 在这里两路一直分开放在左、右声道，方便分别统计峰值；写盘前由 VoiceMixer 合成双方都有的声音。
/// 原理：用 Core Audio Process Tap 抓目标进程的输出，
/// 再与麦克风组成一个私有聚合设备，在同一个 IOProc 里拿到同一时钟下的两路数据。
/// 编码和分段写盘交给 SegmentWriter（防掉电 / 崩溃丢录音）。
/// 文件输入格式固定 48kHz 立体声；设备采样率不同（如蓝牙耳机 HFP 16/24kHz）时，
/// 在 IO 线程用 AudioConverter 重采样，所以会中换设备也能继续写同一个文件。
final class Recorder {
    struct Result {
        var seconds: Double
        var sampleRate: Double
        var micPeak: Float
        var remotePeak: Float
        var micDeviceName: String
        var deviceChanges: Int
        var droppedFrames: Int
    }

    private let segmentDir: URL
    private let segmentSeconds: Double
    private let bitrate: Int
    private var processObjects: [AudioObjectID]
    private let micOnly: Bool

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var tapUUID = UUID()
    private var aggID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var writer: SegmentWriter?
    private let fileSampleRate = SegmentWriter.sampleRate
    private var deviceSampleRate: Double = 0
    private var converter: AudioConverterRef?   // 设备采样率 != 48k 时使用
    private(set) var micDevice = AudioObjectID(kAudioObjectUnknown)
    private var micDeviceName = ""
    private var deviceChanges = 0

    // IO 线程使用的状态（只在 IO 停止时由控制线程改写）
    private var micBufferCount = 1
    private let scratchCapacity = 8192
    private let scratch: UnsafeMutablePointer<Float32>     // 设备采样率下的立体声
    private let resampled: UnsafeMutablePointer<Float32>   // 48k 下的立体声
    private let resampledCapacity: Int
    private var pendingFrames: UInt32 = 0                  // 交给 converter 的待转帧数
    private var frames: Int64 = 0                          // 已写入文件的帧数（48k）
    /// 已写入的帧数，给卡死检测用（IO 线程写、控制线程读，只用来比较有没有前进）
    var framesWritten: Int64 { frames }
    /// 麦克风到现在的最大音量，0 = 设备在跑，但一点声音都没有（同上，只用来判断）
    var micPeakSoFar: Float { micPeak }
    /// 自测用（模拟设备卡死）：环境变量 CALLREC_TEST_STALL=1 时聚合设备不出数据，直到被重建；
    /// =forever 时重建也不恢复（复现「整通没有音频」）；=late 时先正常，换过一次麦克风后一直没有数据
    private static let testStallMode = ProcessInfo.processInfo.environment["CALLREC_TEST_STALL"]
    private var testStall = Recorder.testStallMode == "1" || Recorder.testStallMode == "forever"
    private var micPeak: Float = 0
    private var remotePeak: Float = 0

    init(segmentDir: URL, segmentSeconds: Double, bitrate: Int, processObjects: [AudioObjectID], micOnly: Bool = false) {
        self.segmentDir = segmentDir
        self.segmentSeconds = segmentSeconds
        self.bitrate = bitrate
        self.processObjects = processObjects
        self.micOnly = micOnly
        scratch = .allocate(capacity: scratchCapacity * 2)
        resampledCapacity = scratchCapacity * 6 + 64   // 最低 8kHz -> 48kHz
        resampled = .allocate(capacity: resampledCapacity * 2)
    }

    deinit { scratch.deallocate(); resampled.deallocate() }

    /// 选麦克风（跟随蓝牙耳机等设备切换）：
    /// 1. 目标软件正在用的输入设备里，排除聚合设备和虚拟设备（如 WeMeet Audio Device、BlackHole）；
    /// 2. 其中若有系统默认输入，用它；否则用第一个；
    /// 3. 软件没报告输入设备时，用系统默认输入。
    static func pickMic(for processObjects: [AudioObjectID]) -> AudioObjectID {
        let def = CA.defaultInputDevice
        let candidates = appInputs(processObjects)
        if candidates.contains(def) || candidates.isEmpty { return def }
        return candidates[0]
    }

    /// 目标软件正在用的物理输入设备。软件放开麦克风后为空。
    static func appInputs(_ processObjects: [AudioObjectID]) -> [AudioObjectID] {
        var candidates: [AudioObjectID] = []
        for obj in processObjects {
            for d in CA.array(obj, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput, of: AudioObjectID.self)
            where !candidates.contains(d) && CA.inputChannelCount(d) > 0 && isPhysical(d) {
                candidates.append(d)
            }
        }
        return candidates
    }

    private static func isPhysical(_ dev: AudioObjectID) -> Bool {
        let transport = CA.get(dev, kAudioDevicePropertyTransportType, default: UInt32(0))
        return transport != kAudioDeviceTransportTypeAggregate && transport != kAudioDeviceTransportTypeVirtual
            && CA.get(dev, kAudioObjectPropertyClass, default: AudioClassID(0)) != kAudioAggregateDeviceClassID
    }

    func start() throws {
        if !micOnly { try createTap() }
        try buildAggregate(mic: Recorder.pickMic(for: processObjects))
        let w = try SegmentWriter(dir: segmentDir, segmentSeconds: segmentSeconds, bitrate: bitrate)
        w.start()
        writer = w
        try startIO()
    }

    /// 目标软件的进程集合变化时，更新 Tap 覆盖的进程。
    func updateProcesses(_ objs: [AudioObjectID]) {
        guard objs != processObjects, !objs.isEmpty, tapID != kAudioObjectUnknown else { return }
        processObjects = objs
        let desc = makeTapDescription()
        var addr = CA.address(kAudioTapPropertyDescription)
        var ref: CATapDescription = desc
        let st = withUnsafeMutablePointer(to: &ref) {
            AudioObjectSetPropertyData(tapID, &addr, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0)
        }
        Log.info("更新 Tap 进程列表 \(objs) -> \(st)")
    }

    /// 麦克风设备变化（如连上 / 断开蓝牙耳机）时重建聚合设备，继续写同一个文件。
    /// 新设备失败时退回系统默认输入。
    func switchMic(to dev: AudioObjectID) {
        guard dev != micDevice, dev != kAudioObjectUnknown else { return }
        Log.info("麦克风切换：\(micDeviceName) -> \(CA.deviceName(dev))")
        deviceChanges += 1
        if Recorder.testStallMode == "late" { testStall = true }
        rebuild(preferring: dev)
    }

    /// 聚合设备不出数据（卡死）时：用同一个麦克风重建，继续写同一个文件。
    func restartIO() {
        Log.error("录音设备没有数据，重建聚合设备：\(micDeviceName)")
        if Recorder.testStallMode == "1" { testStall = false }
        rebuild(preferring: micDevice)
    }

    private func rebuild(preferring dev: AudioObjectID) {
        stopIO()
        destroyAggregate()
        for candidate in [dev, CA.defaultInputDevice] {
            do {
                try buildAggregate(mic: candidate)
                try startIO()
                return
            } catch {
                Log.error("用 \(CA.deviceName(candidate)) 重建失败：\(error)")
                stopIO()
                destroyAggregate()
            }
        }
    }

    func stop() -> Result {
        stopIO()
        let dropped = writer?.finish() ?? 0
        writer = nil
        destroyAggregate()
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
        return Result(seconds: Double(frames) / fileSampleRate, sampleRate: fileSampleRate, micPeak: micPeak, remotePeak: remotePeak,
                      micDeviceName: micDeviceName, deviceChanges: deviceChanges, droppedFrames: dropped)
    }

    // MARK: - 搭建

    private func makeTapDescription() -> CATapDescription {
        let d = CATapDescription(stereoMixdownOfProcesses: processObjects)
        d.uuid = tapUUID
        d.name = "CallRecorder Tap"
        d.isPrivate = true
        d.muteBehavior = .unmuted
        return d
    }

    private func createTap() throws {
        try check(AudioHardwareCreateProcessTap(makeTapDescription(), &tapID), "创建 Process Tap")
    }

    private func buildAggregate(mic: AudioObjectID) throws {
        guard let micUID = CA.string(mic, kAudioDevicePropertyDeviceUID) else {
            throw RecorderError.coreAudio("读取麦克风 UID", -1)
        }
        var desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "CallRecorder",
            kAudioAggregateDeviceUIDKey: "CallRecorder-" + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: micUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: micUID]],
        ]
        if !micOnly {
            desc[kAudioAggregateDeviceTapAutoStartKey] = true
            desc[kAudioAggregateDeviceTapListKey] = [[kAudioSubTapUIDKey: tapUUID.uuidString,
                                                      kAudioSubTapDriftCompensationKey: true]]
        }
        try check(AudioHardwareCreateAggregateDevice(desc as CFDictionary, &aggID), "创建聚合设备")
        micDevice = mic
        micDeviceName = CA.deviceName(mic)
        // 聚合设备的输入流顺序：先子设备（麦克风），后 Tap。
        micBufferCount = max(1, CA.array(mic, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput, of: AudioObjectID.self).count)
        deviceSampleRate = CA.get(aggID, kAudioDevicePropertyNominalSampleRate, default: Float64(48000))
        if deviceSampleRate != fileSampleRate {
            var src = Recorder.stereoFloat(deviceSampleRate), dst = Recorder.stereoFloat(fileSampleRate)
            try check(AudioConverterNew(&src, &dst, &converter), "创建重采样器")
        }
        let streams = CA.array(aggID, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput, of: AudioObjectID.self)
        let fmts = streams.map { s -> String in
            let f = CA.get(s, kAudioStreamPropertyVirtualFormat, default: AudioStreamBasicDescription())
            return "\(Int(f.mSampleRate))Hz/\(f.mChannelsPerFrame)ch/flags=\(f.mFormatFlags)"
        }
        Log.info("聚合设备就绪：麦克风=\(micDeviceName) 采样率=\(Int(deviceSampleRate)) 输入流=\(fmts) 麦克风流数=\(micBufferCount)")
    }

    private func destroyAggregate() {
        if aggID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggID) }
        aggID = AudioObjectID(kAudioObjectUnknown)
        if let c = converter { AudioConverterDispose(c) }
        converter = nil
    }

    static func stereoFloat(_ rate: Double) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
            mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
    }

    private func startIO() throws {
        try check(AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggID, nil) { [unowned self] _, inData, _, _, _ in
            self.process(inData)
        }, "创建 IOProc")
        try check(AudioDeviceStart(aggID, ioProcID), "启动录音")
    }

    private func stopIO() {
        guard aggID != kAudioObjectUnknown, let p = ioProcID else { return }
        AudioDeviceStop(aggID, p)
        AudioDeviceDestroyIOProcID(aggID, p)
        ioProcID = nil
    }

    // MARK: - 实时线程

    /// 把各流平均成单声道：麦克风 -> 左，Tap -> 右。不分配内存，不加锁。
    private func process(_ inData: UnsafePointer<AudioBufferList>) {
        guard let w = writer, !testStall else { return }
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
        guard abl.count > 0 else { return }
        let micBufs = abl.prefix(micBufferCount)
        let tapBufs = abl.dropFirst(micBufferCount)
        let ref = abl[0]
        let totalFrames = Int(ref.mDataByteSize) / (MemoryLayout<Float32>.size * Int(max(1, ref.mNumberChannels)))
        var offset = 0
        while offset < totalFrames {
            let n = min(scratchCapacity, totalFrames - offset)
            mixMono(micBufs, from: offset, count: n, channel: 0)
            mixMono(tapBufs, from: offset, count: n, channel: 1)
            write(w, frames: n)
            offset += n
        }
    }

    /// 48k 直接交给写盘线程；否则先重采样到 48k。
    private func write(_ w: SegmentWriter, frames n: Int) {
        var src = scratch, count = UInt32(n)
        if let c = converter {
            pendingFrames = UInt32(n)
            var outCount = UInt32(resampledCapacity)
            var outABL = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: outCount * 8, mData: UnsafeMutableRawPointer(resampled)))
            let me = Unmanaged.passUnretained(self).toOpaque()
            AudioConverterFillComplexBuffer(c, Recorder.feed, me, &outCount, &outABL, nil)
            src = resampled; count = outCount
        }
        guard count > 0 else { return }
        w.push(src, frames: Int(count))
        frames += Int64(count)
    }

    /// converter 取数回调：一次交出 scratch 里的全部数据；没有数据时返回非零，让 converter 先返回已转好的部分。
    private static let feed: AudioConverterComplexInputDataProc = { _, ioPackets, ioData, _, user in
        let me = Unmanaged<Recorder>.fromOpaque(user!).takeUnretainedValue()
        guard me.pendingFrames > 0 else { ioPackets.pointee = 0; return 1 }
        ioData.pointee.mNumberBuffers = 1
        ioData.pointee.mBuffers = AudioBuffer(mNumberChannels: 2, mDataByteSize: me.pendingFrames * 8,
                                              mData: UnsafeMutableRawPointer(me.scratch))
        ioPackets.pointee = me.pendingFrames
        me.pendingFrames = 0
        return noErr
    }

    private func mixMono<S: Sequence>(_ bufs: S, from offset: Int, count n: Int, channel: Int) where S.Element == AudioBuffer {
        var peak: Float = channel == 0 ? micPeak : remotePeak
        for i in 0..<n { scratch[i * 2 + channel] = 0 }
        var totalCh = 0
        for b in bufs { totalCh += Int(b.mNumberChannels) }
        if totalCh > 0, n > 0 {
            let scale = 1 / Float(totalCh)
            for b in bufs {
                guard let data = b.mData?.assumingMemoryBound(to: Float32.self) else { continue }
                let ch = Int(b.mNumberChannels)
                let avail = Int(b.mDataByteSize) / (4 * max(1, ch))
                let m = min(n, max(0, avail - offset))
                for i in 0..<m {
                    var s: Float = 0
                    let base = (offset + i) * ch
                    for c in 0..<ch { s += data[base + c] }
                    scratch[i * 2 + channel] += s * scale
                }
            }
            for i in 0..<n { peak = max(peak, abs(scratch[i * 2 + channel])) }
        }
        if channel == 0 { micPeak = peak } else { remotePeak = peak }
    }
}
