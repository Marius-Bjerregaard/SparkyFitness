import BackgroundTasks
import Foundation
import SparkyKit
import UserNotifications

/// The server cannot push, so iOS wakes the app now and then to look for new
/// coach messages. iOS decides when, so a message can come late.
enum CoachNotifier {
    static let taskID = "app.sparkysimple.ios.coach"
    private static let lastCheckKey = "lastCoachCheck"

    static func askPermission() async {
        _ = try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound])
    }

    /// Whether the person has said no to notifications on this iPhone.
    static func isMuted() async -> Bool {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { @Sendable settings in
                continuation.resume(returning: settings.authorizationStatus == .denied)
            }
        }
    }

    /// Soon when an answer is under way, otherwise now and then.
    static func scheduleNextCheck(soon: Bool = false) {
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = .now.addingTimeInterval(soon ? 60 : 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func check() async {
        scheduleNextCheck()
        guard let account = AccountStorage.load() else { return }
        let defaults = UserDefaults.standard
        let since =
            defaults.object(forKey: lastCheckKey) as? Date ?? .now.addingTimeInterval(-3600)
        let now = Date.now
        guard
            let messages = try? await SparkyAPI(account: account).unreadCoachMessages(since: since)
        else { return }
        defaults.set(now, forKey: lastCheckKey)
        for message in messages {
            await notify(message.text, from: message.coach, id: message.id)
        }
    }

    static func notify(_ text: String, from title: String, id: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// Opening the app shows the messages themselves.
    static func removeDelivered() {
        UserDefaults.standard.set(Date.now, forKey: lastCheckKey)
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    static func removeAll() {
        BGTaskScheduler.shared.cancelAllTaskRequests()
        removeDelivered()
    }
}
