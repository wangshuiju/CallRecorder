import AppKit
import AVFoundation
import CoreAudio

/// 录音需要的两项权限：查询、请求、打开对应的系统设置页面。界面在引导窗口（Guide*.swift）。
/// - 麦克风：系统公开 API（AVCaptureDevice）。
/// - 系统音频录制：没有公开查询 API。用系统私有的 TCC 接口（TCCAccessPreflight / TCCAccessRequest）查询和请求；
///   私有接口拿不到时，退回老办法：建一次临时 Tap 触发系统弹窗，对方全程无声时靠通知提醒用户检查。
enum Permissions {
    static let micPane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    static let audioCapturePane = "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"
    private static let promptedFlag = Config.dir.appendingPathComponent(".permissions-prompted")

    enum State { case granted, denied, unknown }

    private static let testAudioCapture = ProcessInfo.processInfo.environment["CALLREC_TEST_AUDIO_CAPTURE"]

    // MARK: 查询

    static var microphone: State {
        if ProcessInfo.processInfo.environment["CALLREC_TEST_MIC"] == "denied" { return .denied }   // 自测用：当作用户拒绝了麦克风
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .unknown
        default: return .denied
        }
    }

    /// nil = 系统私有接口不可用，无法查询
    static var audioCapture: State? {
        // 自测用：环境变量 CALLREC_TEST_AUDIO_CAPTURE 指向一个文本文件，内容 granted / denied / unavailable 代替真实状态
        if let f = testAudioCapture, let s = try? String(contentsOfFile: f, encoding: .utf8) {
            return ["granted": .granted, "denied": .denied][s.trimmingCharacters(in: .whitespacesAndNewlines)]
        }
        guard let f = TCC.preflight else { return nil }
        switch f("kTCCServiceAudioCapture" as CFString, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    /// 缺的权限，给菜单用。查不到的不算缺
    static var missing: [String] {
        (microphone == .granted ? [] : ["麦克风"]) + ([nil, .granted].contains(audioCapture) ? [] : ["系统音频录制"])
    }

    /// 界面用的系统音频录制状态。查不到时，请求过就当作打开了
    static var audioCaptureOrGuess: State {
        audioCapture ?? (FileManager.default.fileExists(atPath: promptedFlag.path) ? .granted : .unknown)
    }

    // MARK: 请求。已经拒绝过的，系统不会再弹窗。done 在主线程调用

    static func requestMicrophone(_ done: @escaping () -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { ok in
            Log.info("麦克风授权结果：\(ok)")
            DispatchQueue.main.async(execute: done)
        }
    }

    static func requestAudioCapture(_ done: @escaping () -> Void) {
        guard audioCapture != nil, let request = TCC.request else { triggerAudioCapturePrompt(); return done() }
        request("kTCCServiceAudioCapture" as CFString, nil) { ok in
            Log.info("系统音频录制授权结果：\(ok)")
            DispatchQueue.main.async(execute: done)
        }
    }

    /// 私有接口不可用时：建一个临时全局 Tap（立即销毁，不录任何东西），让系统弹出「系统音频录制」授权。只做一次。
    private static func triggerAudioCapturePrompt() {
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.isPrivate = true
        var tap = AudioObjectID(kAudioObjectUnknown)
        let st = AudioHardwareCreateProcessTap(desc, &tap)
        Log.info("触发系统音频录制授权：\(st)")
        if st == noErr { AudioHardwareDestroyProcessTap(tap) }
        try? FileManager.default.createDirectory(at: Config.dir, withIntermediateDirectories: true)
        try? Data().write(to: promptedFlag)
    }

    static func openSettings(_ pane: String) { NSWorkspace.shared.open(URL(string: pane)!) }
}

/// 系统私有的 TCC 接口（/System/Library/PrivateFrameworks/TCC.framework）。
/// 开源录音工具常用它查询「系统音频录制」授权；接口拿不到时返回 nil，调用方走兜底逻辑。
private enum TCC {
    typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int
    typealias RequestFn = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    static let preflight: PreflightFn? = handle.flatMap { dlsym($0, "TCCAccessPreflight") }.map { unsafeBitCast($0, to: PreflightFn.self) }
    static let request: RequestFn? = handle.flatMap { dlsym($0, "TCCAccessRequest") }.map { unsafeBitCast($0, to: RequestFn.self) }
}
