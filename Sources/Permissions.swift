import AppKit
import AVFoundation
import CoreAudio

/// 启动时检查录音需要的两项权限，缺了就主动弹窗说明，并引导到系统设置。
/// - 麦克风：系统公开 API（AVCaptureDevice）。
/// - 系统音频录制：没有公开查询 API。用系统私有的 TCC 接口（TCCAccessPreflight / TCCAccessRequest）查询和请求；
///   私有接口拿不到时，退回老办法：首次运行建一次临时 Tap 触发系统弹窗，录完后靠「没有录到对方的声音」告警兜底。
enum Permissions {
    static let micPane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    static let audioCapturePane = "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"
    private static let promptedFlag = Config.dir.appendingPathComponent(".permissions-prompted")

    enum State { case granted, denied, unknown }

    // MARK: 查询

    static var microphone: State {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .unknown
        default: return .denied
        }
    }

    /// nil = 系统私有接口不可用，无法查询
    static var audioCapture: State? {
        guard let f = TCC.preflight else { return nil }
        switch f("kTCCServiceAudioCapture" as CFString, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    // MARK: 启动检查

    /// 程序启动时调用（主线程）。还没问过的先说明再请求；被拒绝的弹窗引导到系统设置。
    static func checkOnLaunch() {
        let mic = microphone
        let cap = audioCapture
        Log.info("权限检查：麦克风=\(mic) 系统音频录制=\(cap.map { "\($0)" } ?? "无法查询")")

        let needAsk = mic == .unknown || cap == .unknown || (cap == nil && !FileManager.default.fileExists(atPath: promptedFlag.path))
        if needAsk {
            alert("请允许两项权限",
                  "\(AppInfo.name)会在微信、钉钉、腾讯会议通话时自动录音：\n• 麦克风：录你的声音\n• 系统音频录制：录对方的声音\n\n接下来系统会询问「麦克风」和「系统音频录制」，请都点「允许」。\n录音只保存在本机。",
                  pane: nil) { request(mic: mic, cap: cap) { remindDenied() } }
        } else {
            remindDenied()
        }
    }

    private static func request(mic: State, cap: State?, then done: @escaping () -> Void) {
        let group = DispatchGroup()
        if mic == .unknown {
            group.enter()
            AVCaptureDevice.requestAccess(for: .audio) { ok in Log.info("麦克风授权结果：\(ok)"); group.leave() }
        }
        group.notify(queue: .main) {
            // 两个系统弹窗依次出现，不要叠在一起
            if cap == .unknown, let req = TCC.request {
                req("kTCCServiceAudioCapture" as CFString, nil) { ok in
                    Log.info("系统音频录制授权结果：\(ok)")
                    DispatchQueue.main.async(execute: done)
                }
            } else {
                if cap == nil { triggerAudioCapturePrompt() }
                done()
            }
        }
    }

    /// 被拒绝的权限：说明后果，按钮直达系统设置对应页面。
    private static func remindDenied() {
        var lines: [String] = []
        var pane: String?
        if microphone == .denied {
            lines.append("• 麦克风：没有它，录不到你的声音。\n  位置：系统设置 › 隐私与安全性 › 麦克风 › \(AppInfo.name)")
            pane = micPane
        }
        if audioCapture == .denied {
            lines.append("• 系统音频录制：没有它，录不到对方的声音。\n  位置：系统设置 › 隐私与安全性 › 录屏与系统录音 › 底部「仅系统录音」› \(AppInfo.name)")
            pane = pane ?? audioCapturePane
        }
        guard !lines.isEmpty else { return }
        Log.error("缺少权限：\(lines.count) 项")
        alert("\(AppInfo.name)缺少权限", lines.joined(separator: "\n\n") + "\n\n打开后不用重启程序。", pane: pane)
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

    private static func alert(_ title: String, _ text: String, pane: String?, then next: @escaping () -> Void = {}) {
        Dialog.show(title, text, buttons: pane == nil ? ["好"] : ["打开系统设置", "稍后"]) { i in
            if let pane, i == 0 { openSettings(pane) }
            next()
        }
    }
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
