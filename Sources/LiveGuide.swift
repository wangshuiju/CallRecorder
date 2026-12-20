import AppKit

/// 引导窗口接上真实的权限和模型下载。
final class LiveGuide: GuideBackend {
    /// 记着上次自动弹出引导（或者四步都齐、不用弹）时的版本号
    private static let seenFile = Config.dir.appendingPathComponent(".guide-seen")

    /// 程序启动时调用。每个版本最多自动弹一次：首次打开，或者升级后还缺东西。四步都齐的不弹。
    static func showOnLaunch() {
        let seen = (try? String(contentsOf: seenFile, encoding: .utf8)) == AppInfo.version
        let guide = LiveGuide()
        var status: [GuideStep: GuideStatus] = [:]
        for s in GuideStep.allCases {
            guide.check(s) { r in
                status[s] = r
                guard status.count == GuideStep.allCases.count else { return }
                let missing = GuideStep.allCases.filter { status[$0] != .passed }
                Log.info("引导检查：" + (missing.isEmpty ? "四步都齐" : "还差\(missing.map { $0.shortTitle }.joined(separator: "、"))") + (seen ? "；这个版本已经弹过" : ""))
                guard !seen else { return }
                do {
                    try FileManager.default.createDirectory(at: Config.dir, withIntermediateDirectories: true)
                    try AppInfo.version.write(to: seenFile, atomically: true, encoding: .utf8)
                } catch { Log.error("引导：记录写不进去，下次打开还会弹：\(error)") }
                if !missing.isEmpty { GuideWindow.show(guide) }
            }
        }
    }

    func check(_ s: GuideStep, done: @escaping (GuideStatus) -> Void) {
        switch s {
        case .microphone: done(Self.status(Permissions.microphone))
        case .systemAudio: done(Self.status(Permissions.audioCaptureOrGuess))
        case .notification: Notifier.permission { done(Self.status($0)) }
        case .model: done(Self.modelStatus)
        }
    }

    func request(_ s: GuideStep, done: @escaping (GuideStatus) -> Void) {
        let finish = { self.check(s, done: done) }
        switch s {
        case .microphone: Permissions.requestMicrophone(finish)
        case .systemAudio: Permissions.requestAudioCapture(finish)
        case .notification: Notifier.requestPermission(finish)
        case .model: break
        }
    }

    func openSettings(_ s: GuideStep) {
        switch s {
        case .microphone: Permissions.openSettings(Permissions.micPane)
        case .systemAudio: Permissions.openSettings(Permissions.audioCapturePane)
        case .notification: Permissions.openSettings(Notifier.pane)
        case .model: break
        }
    }

    func installModel(progress: @escaping (GuideStatus) -> Void) {
        Transcriber.onModelChange = { progress(Self.modelStatus) }
        _ = Transcriber.installModel()   // 已经在下的，这里什么都不做
        progress(Self.modelStatus)
    }

    private static func status(_ s: Permissions.State) -> GuideStatus {
        switch s {
        case .granted: return .passed
        case .denied: return .denied
        case .unknown: return .off
        }
    }

    private static var modelStatus: GuideStatus {
        switch Transcriber.model {
        case .missing: return .off
        case .ready: return .passed
        case .failed(let why): return .failed(why)
        case .installing(.downloading(let n)): return .downloading(got: n, total: Model.totalSize)
        case .installing(.verifying): return .verifying
        case .installing(.configuring): return .configuring
        }
    }
}
