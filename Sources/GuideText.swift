import Foundation

/// 引导窗口里的全部文字，和海豚在每种情况下的姿态。
extension GuideStep {
    var title: String { ["麦克风", "系统音频录制", "通知", "下载语音转文字模型"][rawValue] }

    /// 最后一页的清单里用
    var shortTitle: String { self == .model ? "语音转文字模型" : title }

    var why: String {
        switch self {
        case .microphone: return "用来录下你说的话。没有它，录音里就只有对方的声音。"
        case .systemAudio: return "用来录下电脑里对方的声音。我们只录声音，不录屏幕画面。"
        case .notification: return "逐字稿转好后告诉你一声，不发广告。"
        case .model: return "阿里开源的免费模型，约 240 MB，用来在本机把语音转成文字。"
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
        case .checking: return "正在检测"
        case .passed: return self == .model ? "已装好" : "已打开"
        case .off, .denied: return self == .model ? "还没下载" : "还没打开"
        case .downloading, .verifying, .configuring: return "正在安装"
        case .failed: return "没下载成功"
        }
    }

    /// 正在做这一步时，告诉用户怎么做
    func tip(_ s: GuideStatus, checkedInVain: Bool) -> String? {
        switch s {
        case .denied:
            let open = self == .notification ? "打开「允许通知」" : "打开「\(AppInfo.name)」"
            let what = self == .notification ? "系统没有收到「允许」。\n" : "系统不会再弹窗询问了。\n"
            return what + "点「打开系统设置」，在 \(settingsPath) \(open)。\n回到这里会自动再查一次。"
        case .off:
            switch self {
            case .model: return nil
            case .notification:
                return (checkedInVain ? "还没通过。" : "") + "询问在屏幕右上角：鼠标移上去，点「选项」，再选「允许」。\n只点弹窗本身不算。"
            default:
                return checkedInVain ? "还没通过。先点「请求权限」，再在弹出的窗口里点「允许」。" : "点「请求权限」后，系统会弹窗询问，请点「允许」。"
            }
        case .failed(let why): return "原因：\(why)。点「重试」再来一次。"
        default: return nil
        }
    }
}

enum DolphinPose: String, CaseIterable { case wave, listen, bell, carry, cheer, puzzled }

extension GuideState {
    /// 海豚的姿态和它说的话
    var dolphin: (pose: DolphinPose, says: String) {
        if isChecking, !started { return (.wave, "你好，我是小望。\n我先看看哪些已经准备好了。") }
        guard let s = current else {
            return missing.isEmpty ? (.cheer, "太好了！\n以后通话，我来记。") : missing.contains(.microphone) || missing.contains(.systemAudio)
                ? (.puzzled, "开关没开全，\n有的声音我听不见。") : (.wave, "先这样也能用。\n差的几步，随时回来补。")
        }
        if case .failed = self[s] { return (.puzzled, "咦，没搬成。\n再试一次就好。") }
        if self[s] == .denied || checkedInVain == s { return (.puzzled, "咦，这个开关还关着。\n照右边写的做就行。") }
        if !started, s != .model {
            let n = GuideStep.switches.filter { self[$0] != .passed }.count
            return (.wave, n == 1 ? "你好，我是小望。\n还差一个开关，帮我打开它。" : "你好，我是小望。\n花一分钟，帮我打开\(n == 2 ? "两" : "三")个开关。")
        }
        if self[s] == .passed { return (.cheer, s == .model ? "装好了！" : "这个开好了！\n我们接着来。") }
        switch s {
        case .microphone: return (.listen, "先让我听见\n你说的话。")
        case .systemAudio: return (.listen, "再让我听见\n对方说的话。")
        case .notification: return (.bell, "逐字稿转好了，\n我来喊你一声。")
        case .model:
            switch self[s] {
            case .downloading: return (.carry, "我正在搬，\n你可以先去忙。")
            case .verifying, .configuring: return (.carry, "搬到了！\n我再检查一下。")
            default: return (.carry, "最后一步！\n我把转文字的本领搬过来。")
            }
        }
    }
}
