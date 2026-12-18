import AudioToolbox
import Foundation

/// 把一次录音目录下的 ADTS 分段（seg_00001.aac …）按顺序无损合并成一个 .m4a（不重新编码）。
/// 异常退出后最后一个分段可能有半帧，先截到最后一个完整 ADTS 帧。
enum Remux {
    /// 返回合并后的音频时长（秒）。没有任何有效音频时抛错。
    static func mergeSegments(in dir: URL, to dst: URL) throws -> Double {
        let segs = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(SegmentWriter.segmentPrefix) && $0.pathExtension == "aac" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .filter { trimToCompleteFrames($0) > 0 }
        guard !segs.isEmpty else { throw RecorderError.noAudio }

        var outF: AudioFileID?
        var asbd = AudioStreamBasicDescription()
        var pos: Int64 = 0
        let maxPackets: UInt32 = 512
        let bufSize = Int(maxPackets) * 2048
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 8)
        let descs = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: Int(maxPackets))
        defer {
            buf.deallocate(); descs.deallocate()
            if let o = outF { AudioFileClose(o) }
        }
        for seg in segs {
            var inF: AudioFileID?
            try check(AudioFileOpenURL(seg as CFURL, .readPermission, kAudioFileAAC_ADTSType, &inF), "打开 \(seg.lastPathComponent)")
            defer { AudioFileClose(inF!) }
            if outF == nil {
                var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                try check(AudioFileGetProperty(inF!, kAudioFilePropertyDataFormat, &size, &asbd), "读取格式")
                try check(AudioFileCreateWithURL(dst as CFURL, kAudioFileM4AType, &asbd, .eraseFile, &outF), "创建 m4a")
                copyCookie(from: inF!, to: outF!)
            }
            var inPos: Int64 = 0
            while true {
                var bytes = UInt32(bufSize), n = maxPackets
                let st = AudioFileReadPacketData(inF!, false, &bytes, descs, inPos, &n, buf)
                if n == 0 || (st != noErr && st != kAudioFileEndOfFileError) { break }
                try check(AudioFileWritePackets(outF!, false, bytes, descs, pos, &n, buf), "写入 m4a")
                inPos += Int64(n)
                pos += Int64(n)
            }
        }
        return Double(pos) * Double(asbd.mFramesPerPacket) / asbd.mSampleRate
    }

    /// 扫描 ADTS 帧，把文件截到最后一个完整帧。返回完整帧数。
    @discardableResult
    static func trimToCompleteFrames(_ url: URL) -> Int {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return 0 }
        var off = 0, frames = 0
        data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            while off + 7 <= p.count {
                guard p[off] == 0xFF, p[off + 1] & 0xF6 == 0xF0 else { break }
                let len = (Int(p[off + 3] & 0x03) << 11) | (Int(p[off + 4]) << 3) | (Int(p[off + 5]) >> 5)
                guard len > 7, off + len <= p.count else { break }
                off += len
                frames += 1
            }
        }
        if off < data.count {
            Log.info("\(url.lastPathComponent) 末尾有 \(data.count - off) 字节不完整，已截掉（保留 \(frames) 帧）")
            if let h = try? FileHandle(forWritingTo: url) { try? h.truncate(atOffset: UInt64(off)); try? h.close() }
        }
        return frames
    }

    private static func copyCookie(from inF: AudioFileID, to outF: AudioFileID) {
        var cookieSize: UInt32 = 0
        guard AudioFileGetPropertyInfo(inF, kAudioFilePropertyMagicCookieData, &cookieSize, nil) == noErr, cookieSize > 0 else { return }
        let cookie = UnsafeMutableRawPointer.allocate(byteCount: Int(cookieSize), alignment: 8)
        defer { cookie.deallocate() }
        if AudioFileGetProperty(inF, kAudioFilePropertyMagicCookieData, &cookieSize, cookie) == noErr {
            AudioFileSetProperty(outF, kAudioFilePropertyMagicCookieData, cookieSize, cookie)
        }
    }

    private static func check(_ st: OSStatus, _ what: String) throws {
        if st != noErr { throw RecorderError.coreAudio(what, st) }
    }
}
