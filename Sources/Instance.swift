import Foundation

/// 程序实例的身份。正式版用固定的 Bundle ID；自测时把 App 副本改成别的 Bundle ID，
/// LaunchAgent 名、配置目录、日志、默认结果目录就全部自动分开，可以完整走一遍「首次安装」而不碰正式版。
enum Instance {
    private static let officialID = "com.wangshuiju.callrecorder"
    static let id = Bundle.main.bundleIdentifier ?? officialID
    static let isOfficial = id == officialID
    static let dirName = isOfficial ? "CallRecorder" : id
    /// 环境变量 CALLRECORDER_HOME：另一套配置和日志目录（不注册开机自启）
    static let homeOverride = ProcessInfo.processInfo.environment["CALLRECORDER_HOME"].map { URL(fileURLWithPath: $0) }
}
