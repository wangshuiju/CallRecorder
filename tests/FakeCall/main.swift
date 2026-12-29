// 模拟通话软件，用于无人值守自测：
// 扬声器持续循环播放一段音频（扮演「对方」），麦克风按计划开关（扮演「通话中 / 闭麦」）。
// 用法：FakeCall <音频文件> <计划>，计划如 "in:30,off:12,in:25"（秒）。
// 环境变量：
//   FAKECALL_OUTPUT=<输出设备名>  声音放到该设备（如 BlackHole 2ch：房间里听不到，Tap 照样录得到）
//   FAKECALL_WARMUP=<秒>          先放音这么久，再按计划开麦
//   FAKECALL_INPUT=<输入设备名>   固定用该麦克风（如 MacBook Pro麦克风：不占用正在用的蓝牙耳机）
// 设备变化（如有人连上蓝牙耳机）时 AVAudioEngine 会自动停掉，这里像真实通话软件一样自动重开。
import AVFoundation
import CoreAudio

func log(_ s: String) { print(Date(), s); fflush(stdout) }

func device(named name: String?) -> AudioObjectID? {
    guard let name else { return nil }
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
    for id in ids {
        var na = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cf: Unmanaged<CFString>?
        var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        AudioObjectGetPropertyData(id, &na, 0, nil, &sz, &cf)
        if (cf?.takeRetainedValue() as String?) == name { return id }
    }
    log("找不到设备 \(name)")
    return nil
}

func bind(_ unit: AudioUnit?, to dev: AudioObjectID?) {
    guard let unit, var d = dev else { return }
    AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &d, 4)
}

let args = CommandLine.arguments
guard args.count == 3 else { print("用法：FakeCall <音频文件> in:30,off:12,in:25"); exit(1) }
let env = ProcessInfo.processInfo.environment
let file = try! AVAudioFile(forReading: URL(fileURLWithPath: args[1]))

// 「对方」：循环播放。始终预排两份，保证循环无缝（测分段接缝时正弦波相位必须连续）
var speaker: AVAudioEngine?
var observers: [ObjectIdentifier: NSObjectProtocol] = [:]

func restartOnChange(_ e: AVAudioEngine, _ restart: @escaping () -> Void) {
    observers[ObjectIdentifier(e)] = NotificationCenter.default.addObserver(
        forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { _ in
        guard !e.isRunning else { return }   // 绑定设备本身也会发通知；引擎仍在跑就不用重开
        if let o = observers.removeValue(forKey: ObjectIdentifier(e)) { NotificationCenter.default.removeObserver(o) }
        e.stop(); restart()
    }
}

func startSpeaker() {
    let e = AVAudioEngine(), player = AVAudioPlayerNode()
    e.attach(player)
    e.connect(player, to: e.mainMixerNode, format: file.processingFormat)
    let outDev = device(named: env["FAKECALL_OUTPUT"])
    bind(e.outputNode.audioUnit, to: outDev)
    e.mainMixerNode.outputVolume = outDev == nil ? 0.05 : 1
    func loop() { player.scheduleFile(file, at: nil) { DispatchQueue.main.async { if speaker === e { loop() } } } }
    loop(); loop()
    try? e.start(); player.play()
    speaker = e
    restartOnChange(e) { log("输出设备变化，重开播放"); startSpeaker() }
}

// 「本人」：开麦。用 AudioQueue 直接指定设备（AVAudioEngine 要求输入输出同一设备，指定内置麦克风会失败），
// 不受系统默认设备变化影响。
var mic: AudioQueueRef?
func startMic() {
    var fmt = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
        mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    var q: AudioQueueRef?
    AudioQueueNewInputWithDispatchQueue(&q, &fmt, 0, DispatchQueue(label: "mic")) { q, buf, _, _, _ in
        AudioQueueEnqueueBuffer(q, buf, 0, nil)
    }
    guard let q else { log("开麦失败"); return }
    if let dev = device(named: env["FAKECALL_INPUT"]) {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var uid: Unmanaged<CFString>?
        var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        AudioObjectGetPropertyData(dev, &addr, 0, nil, &sz, &uid)
        var cf = uid!.takeRetainedValue()
        AudioQueueSetProperty(q, kAudioQueueProperty_CurrentDevice, &cf, UInt32(MemoryLayout<CFString>.size))
    }
    for _ in 0..<3 {
        var b: AudioQueueBufferRef?
        AudioQueueAllocateBuffer(q, 4800 * 4, &b)
        AudioQueueEnqueueBuffer(q, b!, 0, nil)
    }
    let st = AudioQueueStart(q, nil)
    if st != noErr { log("开麦失败 \(st)") }
    mic = q
}
func stopMic() {
    guard let q = mic else { return }
    mic = nil
    AudioQueueStop(q, true)
    AudioQueueDispose(q, true)
}

startSpeaker()
// 进程刚启动时，放音引擎会被设备变化反复打断、重开（机器忙时实测 4 秒多）。要核对声音的测试等它稳定了再开麦
RunLoop.main.run(until: Date().addingTimeInterval(env["FAKECALL_WARMUP"].flatMap(Double.init) ?? 0))
for step in args[2].split(separator: ",") {
    let p = step.split(separator: ":"); let sec = Double(p[1])!
    if p[0] == "in" { startMic(); log("麦克风开 \(sec)s") } else { stopMic(); log("麦克风关 \(sec)s") }
    RunLoop.main.run(until: Date().addingTimeInterval(sec))
}
stopMic(); speaker?.stop(); log("通话结束")
