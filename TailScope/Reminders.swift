import Foundation
import UserNotifications

/// 到期提醒（本地通知，不需要服务器）：
///  - API Key：保存时按你选的有效期，提前几天提醒换（过期后清单会 401）
///  - 设备密钥：到期前 3 天提醒（到期后该设备会被 Tailscale 踢下线）
enum Reminders {
    private static let notifiedKey = "tailscope.expNotified"

    static func requestAuth() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: API Key

    static func scheduleAPIKeyReminder(validityDays: Int) {
        let lead = max(1, min(10, validityDays / 5))
        guard let fire = Calendar.current.date(byAdding: .day, value: validityDays - lead, to: Date()) else { return }
        let c = UNMutableNotificationContent()
        c.title = "TailScope：API Key 快到期"
        c.body = "约 \(lead) 天后失效，失效后设备清单会报 401。去 Tailscale 管理台换一个新 Key。"
        schedule(id: "apikey-expiry", content: c, at: fire)
    }

    static func cancelAPIKeyReminder() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["apikey-expiry"])
    }

    // MARK: 设备密钥

    static func scheduleDeviceExpiry(_ devices: [TSDevice]) {
        var notified = Set(UserDefaults.standard.stringArray(forKey: notifiedKey) ?? [])
        for d in devices {
            guard let days = d.keyDaysLeft, days >= 0, let exp = d.expires else { continue } // 已过期的卡片角标已标红
            let mark = "\(d.id)@\(Int(exp.timeIntervalSince1970))"
            guard !notified.contains(mark) else { continue }
            let c = UNMutableNotificationContent()
            c.title = "设备密钥即将到期：\(d.displayName)"
            c.body = "还剩约 \(max(days, 1)) 天，到期后会被踢下线。到管理台点 Disable key expiry 或重新登录。"
            let fire = exp.addingTimeInterval(-3 * 86400)
            if fire > Date().addingTimeInterval(10) {
                schedule(id: "devexp-\(d.id)", content: c, at: fire)       // 还早：排程，同一 id 重复排程是覆盖
            } else {
                deliverSoon(id: "devexp-\(d.id)", content: c)               // 已进入 3 天窗口：马上提醒一次
                notified.insert(mark)
            }
        }
        UserDefaults.standard.set(Array(notified), forKey: notifiedKey)
    }

    // MARK: 工具

    private static func schedule(id: String, content: UNMutableNotificationContent, at date: Date) {
        content.sound = .default
        // 当天上午 10 点提醒；若当天 10 点已过，日历触发器会落空，改为马上提醒
        guard let target = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: date), target > Date() else {
            deliverSoon(id: id, content: content); return
        }
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: target)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    private static func deliverSoon(id: String, content: UNMutableNotificationContent) {
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
