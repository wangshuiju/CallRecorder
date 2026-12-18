import AudioToolbox
import Foundation
import Synchronization

/// 分段写盘（防掉电 / 死机 / 崩溃丢录音）。
///
/// - IO 实时线程只调 `push`，把 48kHz 立体声 PCM 放进无锁环形缓冲，不分配、不加锁、不碰磁盘。
/// - 写盘线程每 0.5 秒取一次，先把双方声音合成一路（VoiceMixer），再用**同一个** AAC 编码器连续编码，自己写 ADTS 帧头。
/// - 每满 `segmentSeconds` 在 AAC 包边界换下一个分段文件：切换处不丢帧、不重复、编码器不重启（没有额外的 priming 空白）。
/// - 每 `syncInterval` 秒对当前分段做一次 F_FULLFSYNC（强制写到磁盘介质，掉电也在），分段关闭时也做一次。
///
/// 最坏丢失：进程被杀（kill -9 / 崩溃）≈ 环形缓冲里未取走的 ≤0.5s + 编码器内部 ≤2 个包；
/// 系统掉电 / 死机 ≈ 上次 F_FULLFSYNC 之后的 ≤`syncInterval` 秒 + 0.5s。
final class SegmentWriter {
    static let sampleRate = 48000.0
    static let segmentPrefix = "seg_"
    /// 分段目录里的标记：分段里已经是双方合在一起的声音（0.3 及更早的分段左右分开，没有这个标记）
    static let mixedMark = "mixed"
    let dir: URL
    private let segmentPackets: Int
    private let syncInterval: TimeInterval

    // 环形缓冲（单生产者 = IO 线程，单消费者 = 写盘线程）
    private let ringFrames = 1 << 18                      // 262144 帧 ≈ 5.5 秒
    private let ring: UnsafeMutablePointer<Float32>
    private let head = Atomic<Int>(0)                     // 生产者累计写入帧数
    private let tail = Atomic<Int>(0)                     // 消费者累计取走帧数
    private let dropped = Atomic<Int>(0)                  // 缓冲满时丢弃的帧数（正常应为 0）

    // 编码与写盘（只在 queue 上访问）
    private let queue = DispatchQueue(label: "callrecorder.writer", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var encoder: AudioConverterRef?
    private let stagingFrames = 24000
    private let staging: UnsafeMutablePointer<Float32>
    private let mixer = VoiceMixer()
    private let mixedBuf: UnsafeMutablePointer<Float32>   // 混好、等编码的立体声
    private var feedFrames: UInt32 = 0
    private var endOfStream = false
    private let maxPacketSize: Int
    private let packetsPerCall: UInt32 = 32
    private let outBuf: UnsafeMutableRawPointer
    private let outDescs: UnsafeMutablePointer<AudioStreamPacketDescription>
    private var frameBuf = Data()
    private var fd: Int32 = -1
    private var segIndex = 0
    private var segPackets = 0
    private(set) var totalPackets = 0
    private var lastSync = Date()

    init(dir: URL, segmentSeconds: Double, bitrate: Int, syncInterval: TimeInterval = 5) throws {
        self.dir = dir
        self.syncInterval = syncInterval
        segmentPackets = max(1, Int(segmentSeconds * SegmentWriter.sampleRate / 1024))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var src = Recorder.stereoFloat(SegmentWriter.sampleRate)
        var dst = AudioStreamBasicDescription()
        dst.mFormatID = kAudioFormatMPEG4AAC
        dst.mSampleRate = SegmentWriter.sampleRate
        dst.mChannelsPerFrame = 2
        dst.mFramesPerPacket = 1024
        var enc: AudioConverterRef?
        let st = AudioConverterNew(&src, &dst, &enc)
        guard st == noErr, let e = enc else { throw RecorderError.coreAudio("创建 AAC 编码器", st) }
        encoder = e
        var br = UInt32(bitrate)
        AudioConverterSetProperty(e, kAudioConverterEncodeBitRate, UInt32(MemoryLayout<UInt32>.size), &br)
        var mps: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioConverterGetProperty(e, kAudioConverterPropertyMaximumOutputPacketSize, &size, &mps)
        maxPacketSize = Int(max(mps, 1536))

        ring = .allocate(capacity: ringFrames * 2)
        staging = .allocate(capacity: stagingFrames * 2)
        outBuf = .allocate(byteCount: Int(packetsPerCall) * maxPacketSize, alignment: 16)
        outDescs = .allocate(capacity: Int(packetsPerCall))
        mixedBuf = .allocate(capacity: (stagingFrames + VoiceMixer.block * 2) * 2)
        try Data().write(to: dir.appendingPathComponent(SegmentWriter.mixedMark))
        try openSegment()
    }

    deinit {
        ring.deallocate(); staging.deallocate(); mixedBuf.deallocate(); outBuf.deallocate(); outDescs.deallocate()
        if let e = encoder { AudioConverterDispose(e) }
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.drain() }
        t.resume()
        timer = t
    }

    /// 实时线程调用：交出交错立体声 48k PCM（左本人、右对方）。
    func push(_ src: UnsafePointer<Float32>, frames n: Int) {
        let h = head.load(ordering: .relaxed)
        let t = tail.load(ordering: .acquiring)
        guard h - t + n <= ringFrames else { dropped.add(n, ordering: .relaxed); return }
        var copied = 0
        while copied < n {
            let idx = (h + copied) & (ringFrames - 1)
            let k = min(n - copied, ringFrames - idx)
            (ring + idx * 2).update(from: src + copied * 2, count: k * 2)
            copied += k
        }
        head.store(h + n, ordering: .releasing)
    }

    /// 停止：取完缓冲、冲刷编码器尾巴、关闭并落盘最后一个分段。返回丢弃帧数。
    func finish() -> Int {
        timer?.cancel()
        timer = nil
        queue.sync {
            drain()
            feedFrames = UInt32(mixer.finish(into: mixedBuf))
            encode()
            endOfStream = true
            encode()
            closeSegment()
        }
        return dropped.load(ordering: .relaxed)
    }

    // MARK: - 写盘线程

    private func drain() {
        while true {
            let t = tail.load(ordering: .relaxed)
            let h = head.load(ordering: .acquiring)
            let n = min(h - t, stagingFrames)
            if n == 0 { break }
            var copied = 0
            while copied < n {
                let idx = (t + copied) & (ringFrames - 1)
                let k = min(n - copied, ringFrames - idx)
                (staging + copied * 2).update(from: ring + idx * 2, count: k * 2)
                copied += k
            }
            tail.store(t + n, ordering: .releasing)
            feedFrames = UInt32(mixer.process(staging, frames: n, into: mixedBuf))
            encode()
        }
        if Date().timeIntervalSince(lastSync) >= syncInterval { fullSync() }
    }

    private func encode() {
        guard let e = encoder else { return }
        let me = Unmanaged.passUnretained(self).toOpaque()
        while true {
            var np = packetsPerCall
            var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(Int(packetsPerCall) * maxPacketSize), mData: outBuf))
            let st = AudioConverterFillComplexBuffer(e, SegmentWriter.feed, me, &np, &abl, outDescs)
            if np > 0 { writePackets(Int(np)) }
            if np < packetsPerCall || st != noErr { break }
        }
    }

    /// 编码器取数：一次交出 mixedBuf 里的数据；没数据时返回非零让编码器先停（收尾时返回 0 包表示流结束）。
    private static let feed: AudioConverterComplexInputDataProc = { _, ioPackets, ioData, _, user in
        let me = Unmanaged<SegmentWriter>.fromOpaque(user!).takeUnretainedValue()
        if me.feedFrames > 0 {
            ioData.pointee.mNumberBuffers = 1
            ioData.pointee.mBuffers = AudioBuffer(mNumberChannels: 2, mDataByteSize: me.feedFrames * 8,
                                                  mData: UnsafeMutableRawPointer(me.mixedBuf))
            ioPackets.pointee = me.feedFrames
            me.feedFrames = 0
            return noErr
        }
        ioPackets.pointee = 0
        return me.endOfStream ? noErr : 1
    }

    private func writePackets(_ n: Int) {
        frameBuf.removeAll(keepingCapacity: true)
        for i in 0..<n {
            if segPackets >= segmentPackets {
                flush()
                closeSegment()
                try? openSegment()
            }
            let d = outDescs[i]
            let size = Int(d.mDataByteSize)
            frameBuf.append(contentsOf: SegmentWriter.adtsHeader(payload: size))
            frameBuf.append(outBuf.advanced(by: Int(d.mStartOffset)).assumingMemoryBound(to: UInt8.self), count: size)
            segPackets += 1
            totalPackets += 1
        }
        flush()
    }

    private func flush() {
        guard fd >= 0, !frameBuf.isEmpty else { frameBuf.removeAll(keepingCapacity: true); return }
        frameBuf.withUnsafeBytes { p in
            var off = 0
            while off < p.count {
                let w = Darwin.write(fd, p.baseAddress! + off, p.count - off)
                if w <= 0 { Log.error("写分段失败 errno=\(errno)"); break }
                off += w
            }
        }
        frameBuf.removeAll(keepingCapacity: true)
    }

    private func openSegment() throws {
        segIndex += 1
        segPackets = 0
        let url = dir.appendingPathComponent(String(format: "\(SegmentWriter.segmentPrefix)%05d.aac", segIndex))
        fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { throw RecorderError.coreAudio("创建分段 \(url.lastPathComponent)", OSStatus(errno)) }
        // 目录项也要落盘，否则掉电后新文件可能「不存在」
        let dfd = open(dir.path, O_RDONLY)
        if dfd >= 0 { fsync(dfd); close(dfd) }
        if segIndex > 1 { Log.info("切换到分段 \(url.lastPathComponent)") }
    }

    private func closeSegment() {
        guard fd >= 0 else { return }
        fullSync()
        close(fd)
        fd = -1
    }

    private func fullSync() {
        guard fd >= 0 else { return }
        if fcntl(fd, F_FULLFSYNC) != 0 { fsync(fd) }
        lastSync = Date()
    }

    /// AAC-LC、48kHz、立体声的 7 字节 ADTS 头。
    static func adtsHeader(payload: Int) -> [UInt8] {
        let len = payload + 7
        let profile = 1, sfi = 3, ch = 2    // LC, 48000, stereo
        return [0xFF, 0xF1,
                UInt8((profile << 6) | (sfi << 2) | (ch >> 2)),
                UInt8(((ch & 3) << 6) | (len >> 11)),
                UInt8((len >> 3) & 0xFF),
                UInt8(((len & 7) << 5) | 0x1F),
                0xFC]
    }
}
