import Foundation

/// 引导窗口里的全部文字，和海豚在每种情况下的姿态。
extension GuideStep {
    var title: String { ["麦克风", "系统音频录制", "通知", "下载语音转文字模型"][rawValue] }

    /// 最后一页的清单里用
    var shortTitle: String { self == .model ? "语音转文字模型" : title }

    var why: String {
        switch self {
        case .microphone: return "请打开麦克风，以录制你自己的说话声音。"
        case .systemAudio: return "请打开系统音频，才能录到别人说话的声音。"
        case .notification: return "逐字稿转好或出了问题时，通过弹窗通知告知你。"
        case .model: return "将使用阿里开源的本地免费模型，约 240 MB。"
        }
    }

    /// 在系统设置的哪里打开
    var settingsPath: String {
        switch self {
        case .microphone: return "隐私与安全性 › 麦克风"
        case .systemAudio: return "隐私与安全性 › 录屏与系统录音 最下面的「仅系统录音」里"
        case .notification: return "通知 › \(AppInfo.name)"
        case .model: return ""
        }
    }

    func badge(_ s: GuideStatus) -> String {
        switch s {
        case .checking: return "正在检查"
        case .passed: return self == .model ? "已装好" : "已打开"
        case .off, .denied: return self == .model ? "未下载" : "未打开"
        case .downloading, .verifying, .configuring: return "正在安装"
        case .failed: return "下载失败"
        }
    }

    /// 正在做这一步时，告诉用户怎么做
    func tip(_ s: GuideStatus, checkedInVain: Bool) -> String? {
        switch s {
        case .denied:
            let open = self == .notification ? "打开「允许通知」" : "打开「\(AppInfo.name)」"
            let what = self == .notification ? "系统尚未允许通知。\n" : "系统不再弹出询问窗口，请手动打开。\n"
            return what + "请点击「打开系统设置」，在 \(settingsPath) \(open)。\n返回本窗口后将自动检查。"
        case .off:
            switch self {
            case .model: return nil
            case .notification:
                return (checkedInVain ? "通知权限尚未打开。" : "") + "请将鼠标移到屏幕右上角的通知上，点击「选项」，再选择「允许」。\n直接点击通知不会打开权限。"
            default:
                return checkedInVain ? "权限尚未打开。请先点击「请求权限」，再在系统弹窗中选择「允许」。" : "请点击「请求权限」，并在系统弹窗中选择「允许」。"
            }
        case .failed(let why): return "下载失败：\(why)。请点击「重试」重新下载。"
        default: return nil
        }
    }
}

enum DolphinPose: String, CaseIterable { case wave, listen, bell, carry, cheer, puzzled }

extension GuideState {
    /// 海豚的姿态和它说的话
    var dolphin: (pose: DolphinPose, says: String) {
        if isChecking, !started { return (.wave, "你好，我是小望。\n正在检查当前设置。") }
        guard let s = current else {
            return missing.isEmpty ? (.cheer, "设置已完成，\n现在可以开始使用。") : missing.contains(.microphone) || missing.contains(.systemAudio)
                ? (.puzzled, "部分权限未打开，\n录音可能不完整。") : (.wave, "现在可以使用，\n其余设置可稍后完成。")
        }
        if case .failed = self[s] { return (.puzzled, "模型下载失败，\n请重试。") }
        if self[s] == .denied || checkedInVain == s { return (.puzzled, "权限尚未打开，\n请按右侧说明操作。") }
        if !started, s != .model {
            let n = GuideStep.switches.filter { self[$0] != .passed }.count
            return (.wave, n == 1 ? "你好，我是小望。\n请打开一项权限。" : "你好，我是小望。\n请打开\(n == 2 ? "两" : "三")项权限。")
        }
        if self[s] == .passed { return (.cheer, s == .model ? "模型安装完成。" : "已打开，\n请继续下一步。") }
        switch s {
        case .microphone: return (.listen, "请打开\n麦克风权限。")
        case .systemAudio: return (.listen, "请打开\n系统音频权限。")
        case .notification: return (.bell, "请打开\n通知权限。")
        case .model:
            switch self[s] {
            case .downloading: return (.carry, "模型正在下载，\n请稍候。")
            case .verifying, .configuring: return (.carry, "下载完成，\n正在检查和配置。")
            default: return (.carry, "最后一步，\n请下载模型。")
            }
        }
    }
}
