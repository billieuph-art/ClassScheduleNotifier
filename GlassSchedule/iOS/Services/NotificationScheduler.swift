import Foundation
import UIKit
import UserNotifications

@MainActor
final class NotificationScheduler: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationScheduler()

    nonisolated static let categoryID = "CLASS_REMINDER"
    nonisolated static let startActivityAction = "START_LIVE_ACTIVITY"
    private nonisolated static let idPrefix = "class-"

    private let center = UNUserNotificationCenter.current()

    func configure() {
        center.delegate = self
        let start = UNNotificationAction(identifier: Self.startActivityAction,
                                         title: L.t("在灵动岛显示倒计时"),
                                         options: [.foreground],
                                         icon: UNNotificationActionIcon(systemImageName: "timer"))
        let category = UNNotificationCategory(identifier: Self.categoryID, actions: [start], intentIdentifiers: [])
        center.setNotificationCategories([category])
    }

    enum PermissionOutcome: Equatable {
        case granted
        case deniedNeedsSettings
        case provisional
        case failed(String)

        var message: String {
            switch self {
            case .granted:
                return L.t("通知权限已开启，上课前提醒会生效。可再点「发送测试通知」确认。")
            case .deniedNeedsSettings:
                return L.t("请在 iPhone 的「设置」中选择「通知」和「Classio」，打开「允许通知」。")
            case .provisional:
                return L.t("已开启安静通知（不弹横幅）。如需横幅，请到「Classio › 通知」改成横幅提醒。")
            case .failed(let detail):
                return L.t("请求失败：{0}\\n请在系统设置中查看 Classio 的通知权限。", detail)
            }
        }

        var shouldOpenSettings: Bool {
            switch self {
            case .deniedNeedsSettings, .failed: return true
            default: return false
            }
        }
    }

    var authorizationStatusText: String {
        get async {
            let settings = await center.notificationSettings()
            let pending = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(Self.idPrefix) }.count
            let base: String
            switch settings.authorizationStatus {
            case .authorized: base = L.t("已开启")
            case .provisional: base = L.t("安静通知")
            case .ephemeral: base = L.t("临时授权")
            case .denied: base = L.t("已关闭（去 App 设置页开启）")
            case .notDetermined: base = L.t("尚未请求授权")
            @unknown default: base = L.t("未知")
            }
            return pending > 0 ? L.t("{0} · 已排 {1} 条", base, pending) : base
        }
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        let outcome = await ensurePermission()
        return outcome == .granted || outcome == .provisional
    }

    @discardableResult
    func ensurePermission() async -> PermissionOutcome {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized: return .granted
        case .provisional, .ephemeral: return .provisional
        case .denied: return .deniedNeedsSettings
        case .notDetermined:
            do {
                let allowed = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                return allowed ? .granted : .deniedNeedsSettings
            } catch {
                return .failed(error.localizedDescription)
            }
        @unknown default: return .failed(L.t("未知的授权状态"))
        }
    }

    func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    /// 优先打开通知专用设置；不可用则退回本 App 设置页。
    func openNotificationSettings() {
        let candidates = [
            UIApplication.openNotificationSettingsURLString,
            UIApplication.openSettingsURLString,
        ]
        for raw in candidates {
            if let url = URL(string: raw), UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url)
                return
            }
        }
    }

    /// iOS 最多保留 64 条待发通知，这里只排未来 7 天内的前 60 节课，每次打开 App 或后台刷新时滚动更新。
    func reschedule(courses: [CourseSnapshot]) async {
        let settings = await center.notificationSettings()
        let pending = await center.pendingNotificationRequests()
        guard !Task.isCancelled else { return }
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(Self.idPrefix) })
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }

        let lead = SharedSettings.reminderMinutes
        let reminders = ScheduleQuery.reminders(courses: courses, semesterStart: SharedSettings.semesterStart,
                                                now: .now, leadMinutes: lead)
        for (occurrence, fireDate) in reminders {
            guard !Task.isCancelled else { return }
            guard fireDate > .now else { continue }

            let content = UNMutableNotificationContent()
            let course = occurrence.course
            content.title = L.t("{0} · {1} 分钟后上课", course.name, lead)
            content.subtitle = course.classroom.isEmpty ? course.periodText : "\(course.classroom) · \(course.periodText)"
            content.body = "\(L.day(course.weekday)) \(course.timeText)" + (course.teacher.isEmpty ? "" : " · \(course.teacher)")
            content.sound = .default
            content.interruptionLevel = .active
            content.categoryIdentifier = Self.categoryID
            content.threadIdentifier = course.id.uuidString
            content.userInfo = ["courseID": course.id.uuidString, "start": occurrence.start.timeIntervalSince1970]

            let comps = SemesterCalendar.calendar.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute], from: fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let request = UNNotificationRequest(identifier: Self.idPrefix + occurrence.id, content: content, trigger: trigger)
            try? await center.add(request)
        }
    }

    /// 发一条 5 秒后的测试通知，方便确认权限是否真的可用。
    func scheduleTestNotification() async -> (message: String, shouldOpenSettings: Bool) {
        let permission = await ensurePermission()
        guard permission == .granted || permission == .provisional else {
            return (permission.message, permission.shouldOpenSettings)
        }
        let content = UNMutableNotificationContent()
        content.title = "Classio"
        content.body = L.t("通知已接通。上课前会按你设置的时间提醒。")
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        let request = UNNotificationRequest(identifier: "glassschedule-test", content: content, trigger: trigger)
        do {
            try await center.add(request)
            return (L.t("已安排 5 秒后的测试通知，请回到桌面或锁屏查看。"), false)
        } catch {
            return (L.t("测试通知发送失败：{0}。请检查系统设置中的通知权限。", error.localizedDescription), true)
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        if notification.request.content.categoryIdentifier == Self.categoryID {
            await startActivity(from: notification.request.content.userInfo)
        }
        return [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let explicit = response.actionIdentifier == Self.startActivityAction
        guard explicit || response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await startActivity(from: response.notification.request.content.userInfo, explicit: explicit)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            openSettingsFor notification: UNNotification?) {
        // 系统「App 通知设置」按钮会回调这里；界面已在设置里，无需额外跳转。
    }

    private nonisolated func startActivity(from userInfo: [AnyHashable: Any], explicit: Bool = false) async {
        guard let idString = userInfo["courseID"] as? String, let id = UUID(uuidString: idString),
              let startTS = userInfo["start"] as? TimeInterval else { return }
        await startActivity(id: id, start: Date(timeIntervalSince1970: startTS), explicit: explicit)
    }

    private func startActivity(id: UUID, start: Date, explicit: Bool) async {
        guard explicit || SharedSettings.autoLiveActivity,
              let course = DataStore.shared.course(id: id)?.snapshot,
              let occurrence = ScheduleQuery.scheduledClass(course: course, start: start,
                                                             semesterStart: SharedSettings.semesterStart) else { return }
        await LiveActivityManager.shared.start(occurrence)
    }
}
