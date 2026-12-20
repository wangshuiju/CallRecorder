import AppKit
import UserNotifications

/// 系统通知。权限在引导窗口里请求；没允许就不发，录音和转写不受影响。
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private static let shared = Notifier()
    private static var howToEnable: String { "要收通知：系统设置 › 通知 › \(AppInfo.name)，打开「允许通知」" }

    /// 程序启动时调用：点通知要由它处理
    static func listen() { UNUserNotificationCenter.current().delegate = shared }

    /// 当前的通知权限。done 在主线程调用
    static func permission(_ done: @escaping (Permissions.State) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let state: Permissions.State = s.authorizationStatus == .notDetermined ? .unknown : s.authorizationStatus == .denied ? .denied : .granted
            DispatchQueue.main.async { done(state) }
        }
    }

    static let pane = "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Instance.id)"

    /// 弹出系统的询问。用户不理它时 done 一直不来，调用方不要等。点了弹窗本身、没点「允许」，系统也按拒绝记
    static func requestPermission(_ done: @escaping () -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, error in
            Log.info(ok ? "通知授权结果：true" : "通知授权结果：false\(error.map { "（\($0.localizedDescription)）" } ?? "")。\(howToEnable)")
            DispatchQueue.main.async(execute: done)
        }
    }

    static func logDisabled(_ what: String) { Log.info("\(what)。\(howToEnable)") }

    /// 点通知打开 folder
    static func post(_ text: String, folder: URL? = nil) {
        permission { state in
            guard state == .granted else { return logDisabled("通知没有发：没有通知权限") }
            let c = UNMutableNotificationContent()
            c.title = AppInfo.name
            c.body = text
            c.sound = .default
            if let folder { c.userInfo = ["folder": folder.path] }
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)) { e in
                if let e { Log.error("通知没有发出去：\(e.localizedDescription)") }
            }
        }
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        if r.actionIdentifier == UNNotificationDefaultActionIdentifier, let p = r.notification.request.content.userInfo["folder"] as? String {
            Log.info("点了通知，打开结果文件夹")
            NSWorkspace.shared.open(URL(fileURLWithPath: p))
        }
        done()
    }

    /// 程序正在最前面（例如开着设置窗口）时也照样显示
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }
}
