import AudioToolbox
import Foundation

/// 给 0.3 及更早的录音（左本人、右对方分开）做转写用的临时混音，不改原文件。
/// 直接转写也能听到双方，但其中一方声音太小时不会放大。新录音保存时就是双方合在一起的，不走这里。
/// 临时文件只放在转写工作目录里，由转写进程用完即删，不进结果文件夹。
enum Mix {
    static func make(from src: URL, to dst: URL, bitrate: UInt32 = 64000) throws {
        var inF: ExtAudioFileRef?
        try check(ExtAudioFileOpenURL(src as CFURL, &inF), "打开录音")
        defer { ExtAudioFileDispose(inF!) }
        var client = Recorder.stereoFloat(SegmentWriter.sampleRate)
        let asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(ExtAudioFileSetProperty(inF!, kExtAudioFileProperty_ClientDataFormat, asbdSize, &client), "设置读取格式")

        var fmt = AudioStreamBasicDescription()
        fmt.mFormatID = kAudioFormatMPEG4AAC
        fmt.mSampleRate = SegmentWriter.sampleRate
        fmt.mChannelsPerFrame = 2
        fmt.mFramesPerPacket = 1024
        var outF: ExtAudioFileRef?
        try check(ExtAudioFileCreateWithURL(dst as CFURL, kAudioFileM4AType, &fmt, nil, AudioFileFlags.eraseFile.rawValue, &outF), "创建临时混音")
        try check(ExtAudioFileSetProperty(outF!, kExtAudioFileProperty_ClientDataFormat, asbdSize, &client), "设置写入格式")
        var conv: AudioConverterRef?
        var size = UInt32(MemoryLayout<AudioConverterRef?>.size)
        if ExtAudioFileGetProperty(outF!, kExtAudioFileProperty_AudioConverter, &size, &conv) == noErr, let c = conv {
            var br = bitrate
            AudioConverterSetProperty(c, kAudioConverterEncodeBitRate, UInt32(MemoryLayout<UInt32>.size), &br)
            var cfg: CFPropertyList? = nil
            _ = withUnsafeMutablePointer(to: &cfg) {
                ExtAudioFileSetProperty(outF!, kExtAudioFileProperty_ConverterConfig, UInt32(MemoryLayout<CFPropertyList?>.size), $0)
            }
        }

        let frames = 32768
        let buf = UnsafeMutablePointer<Float32>.allocate(capacity: frames * 2)
        let out = UnsafeMutablePointer<Float32>.allocate(capacity: (frames + VoiceMixer.block * 2) * 2)
        defer { buf.deallocate(); out.deallocate() }
        func list(_ p: UnsafeMutablePointer<Float32>, _ n: UInt32) -> AudioBufferList {
            AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: n * 8, mData: UnsafeMutableRawPointer(p)))
        }
        let mixer = VoiceMixer()
        while true {
            var n = UInt32(frames)
            var inABL = list(buf, n)
            try check(ExtAudioFileRead(inF!, &n, &inABL), "读取录音")
            let m = UInt32(n > 0 ? mixer.process(buf, frames: Int(n), into: out) : mixer.finish(into: out))
            var outABL = list(out, m)
            try check(ExtAudioFileWrite(outF!, m, &outABL), "写入临时混音")
            if n == 0 { break }
        }
        try check(ExtAudioFileDispose(outF!), "完成临时混音")
    }

    private static func check(_ st: OSStatus, _ what: String) throws {
        if st != noErr { throw RecorderError.coreAudio(what, st) }
    }
}
