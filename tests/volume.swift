// 读写虚拟声卡的主音量（给 tests/test-multi.sh 用）。
// 用法：volume <设备名> 打印当前值（0～1）；volume <设备名> <值|-20dB> 设置输入和输出两侧。
import CoreAudio
import Foundation

func addr(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}
let args = CommandLine.arguments
let system = AudioObjectID(kAudioObjectSystemObject)
var list = addr(kAudioHardwarePropertyDevices), size: UInt32 = 0
AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size)
var ids = [AudioObjectID](repeating: 0, count: Int(size) / 4)
AudioObjectGetPropertyData(system, &list, 0, nil, &size, &ids)
let device = ids.first { id in
    var a = addr(kAudioObjectPropertyName), name: Unmanaged<CFString>?, n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    AudioObjectGetPropertyData(id, &a, 0, nil, &n, &name)
    return name?.takeRetainedValue() as String? == args[1]
}
guard let device else { exit(1) }
for scope in [kAudioObjectPropertyScopeInput, kAudioObjectPropertyScopeOutput] {
    let decibels = args.count > 2 && args[2].hasSuffix("dB")
    var a = addr(decibels ? kAudioDevicePropertyVolumeDecibels : kAudioDevicePropertyVolumeScalar, scope), v: Float32 = 0, n = UInt32(4)
    if args.count > 2 {
        v = Float32(args[2].replacingOccurrences(of: "dB", with: ""))!
        guard AudioObjectSetPropertyData(device, &a, 0, nil, n, &v) == 0 else { exit(1) }
    } else {
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &n, &v) == 0 else { exit(1) }
        print(v); break
    }
}
