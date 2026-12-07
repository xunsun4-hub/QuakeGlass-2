import Foundation
import AppKit
import UserNotifications

/// 本地通知。通知由本机在发现新地震记录后发出，不经过任何推送服务器。
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// 用户点击通知后调用，参数是地震的 id。
    var onOpenQuake: ((String) -> Void)?

    private static let quakeIDKey = "quakeID"

    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }

    /// 把自己设为通知中心的代理。应在应用启动时调用一次。
    func install() {
        center.delegate = self
    }

    /// 请求通知权限；系统只会在第一次调用时弹出询问。
    @discardableResult
    func requestAuthorization() async -> Bool {
        do {
            return try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            return false
        }
    }

    /// 当前的授权状态，转成中文说明。
    func authorizationDescription() async -> String {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            return "已允许"
        case .denied:
            return "已被拒绝（可在“系统设置 › 通知”中重新开启）"
        case .notDetermined:
            return "尚未询问"
        default:
            return "未知"
        }
    }

    /// 为一次地震发通知。distanceKm 是震中到“我的位置”的距离，没有设置位置时传 nil。
    /// level 为 .major 时标题加“重要”字样。
    func post(quake: Earthquake, distanceKm: Double?, level: AlertLevel) {
        let content = UNMutableNotificationContent()
        let headline = "\(Fmt.magnitude(quake.magnitude)) 级地震 · \(quake.place)"
        content.title = (level == .major) ? "【重要】\(headline)" : headline

        var subtitleParts: [String] = []
        if let type = quake.nonNaturalType { subtitleParts.append("事件类型：\(type)") }
        if let label = quake.status.label { subtitleParts.append(label) }
        subtitleParts.append(quake.source.shortName)
        content.subtitle = subtitleParts.joined(separator: " · ")

        var body = "\(Fmt.shortTime.string(from: quake.time))（北京时间），震源深度 \(Fmt.depth(quake.depthKm))"
        if let distanceKm {
            body += "，距你\(Fmt.roundedDistance(distanceKm))"
        }
        body += "。"
        // 如实说明这条速报到达本机时离发震已经过去多久，避免被误当成即时消息。
        let delayMinutes = Int((Date().timeIntervalSince(quake.time) / 60).rounded())
        if delayMinutes >= 2 {
            body += "本机收到这条速报时，距发震约 \(delayMinutes) 分钟。"
        }
        content.body = body
        content.sound = .default
        content.userInfo = [Notifier.quakeIDKey: quake.id]

        // 用地震 id 作通知标识：同一次地震的记录更新时会替换旧通知，而不是重复堆叠。
        let request = UNNotificationRequest(identifier: quake.id, content: content, trigger: nil)
        center.add(request) { _ in }
    }

    /// 发送“主动服务”生成的解读。点开通知会定位到对应的地震。
    func postInsight(title: String, body: String, quakeID: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = "由语言模型生成，可能有误，请以发布机构为准"
        // 通知里放不下太长的文字。
        content.body = body.count > 260 ? String(body.prefix(260)) + "…" : body
        content.userInfo = [Notifier.quakeIDKey: quakeID]
        let request = UNNotificationRequest(identifier: "insight.\(quakeID)", content: content, trigger: nil)
        center.add(request) { _ in }
    }

    /// 发送一条测试通知，用于在设置里检查通知是否正常。
    func postTest() {
        let content = UNMutableNotificationContent()
        content.title = "测试通知"
        content.body = "如果你看到了这条通知，说明通知功能工作正常。这不是一次真实的地震。"
        content.sound = .default
        let request = UNNotificationRequest(identifier: "quakeglass.test", content: content, trigger: nil)
        center.add(request) { _ in }
    }

    /// 重要警告的提示音：连续播放三次系统提示音。可以在设置里关闭。
    func playAlarm() {
        guard UserDefaults.standard.bool(forKey: PrefKey.alarmSoundEnabled) else { return }
        Task { @MainActor in
            for _ in 0..<3 {
                if let sound = NSSound(named: NSSound.Name("Sosumi")) {
                    sound.stop()
                    sound.play()
                } else {
                    NSSound.beep()
                }
                try? await Task.sleep(for: .milliseconds(900))
            }
        }
    }

    /// 让程序坞图标持续跳动，直到用户切换到本应用。
    func requestAttention() {
        DispatchQueue.main.async {
            NSApplication.shared.requestUserAttention(.criticalRequest)
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// 应用在前台时也显示横幅。
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    /// 用户点击了通知。
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let quakeID = response.notification.request.content.userInfo[Notifier.quakeIDKey] as? String
        DispatchQueue.main.async { [weak self] in
            if let quakeID {
                self?.onOpenQuake?(quakeID)
            }
        }
        completionHandler()
    }
}
