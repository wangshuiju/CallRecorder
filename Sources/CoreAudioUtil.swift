import CoreAudio
import Foundation

/// Core Audio 属性读写的薄封装。
enum CA {
    static func address(_ sel: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: element)
    }

    static func get<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, default value: T) -> T {
        var addr = address(sel, scope)
        var v = value
        var size = UInt32(MemoryLayout<T>.size)
        let err = withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, $0) }
        return err == noErr ? v : value
    }

    static func array<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, of: T.Type) -> [T] {
        var addr = address(sel, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        let buf = UnsafeMutablePointer<T>.allocate(capacity: count)
        defer { buf.deallocate() }
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, buf) == noErr else { return [] }
        return Array(UnsafeBufferPointer(start: buf, count: Int(size) / MemoryLayout<T>.stride))
    }

    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var addr = address(sel)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var ref: Unmanaged<CFString>? = nil
        let err = withUnsafeMutablePointer(to: &ref) { AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, $0) }
        guard err == noErr, let s = ref else { return nil }
        return s.takeRetainedValue() as String
    }

    /// 自测用：环境变量 CALLREC_TEST_INPUT 指向一个文本文件，里面写输入设备名，拿它当系统默认输入。
    /// 不用改系统设置就能测换麦克风，也不会占用用户正在用的蓝牙耳机。写「无」= 电脑上没有麦克风
    private static let testInput = ProcessInfo.processInfo.environment["CALLREC_TEST_INPUT"]

    static var defaultInputDevice: AudioObjectID {
        if let testInput, let name = try? String(contentsOfFile: testInput, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) {
            return array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices, of: AudioObjectID.self)
                .first { deviceName($0) == name && inputChannelCount($0) > 0 } ?? AudioObjectID(kAudioObjectUnknown)
        }
        return CA.get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, default: AudioObjectID(0))
    }

    static func deviceName(_ dev: AudioObjectID) -> String {
        string(dev, kAudioObjectPropertyName) ?? "设备\(dev)"
    }

    static func inputChannelCount(_ dev: AudioObjectID) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return abl.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
