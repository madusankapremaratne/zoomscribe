import Foundation
import UserNotifications

/// Local notifications: "Zoom call started, record?" and "call ended, stop?".
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    enum Action: String { case record = "RECORD", stop = "STOP" }

    var onAction: ((Action) -> Void)?

    /// UNUserNotificationCenter needs a real app bundle; `swift run` has none.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    func setUp() {
        guard let center else { return }
        center.delegate = self
        let record = UNNotificationAction(identifier: Action.record.rawValue, title: "Record", options: [])
        let stop = UNNotificationAction(identifier: Action.stop.rawValue, title: "Stop recording", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "MEETING_STARTED", actions: [record], intentIdentifiers: []),
            UNNotificationCategory(identifier: "MEETING_ENDED", actions: [stop], intentIdentifiers: []),
        ])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func postMeetingStarted() {
        post(title: "Zoom call started", body: "Record it? Tell everyone on the call before you do.",
             category: "MEETING_STARTED", id: "meeting-started")
    }

    func postMeetingEnded() {
        post(title: "Zoom call seems to be over", body: "ZoomScribe is still recording.",
             category: "MEETING_ENDED", id: "meeting-ended")
    }

    func post(title: String, body: String, category: String? = nil, id: String = UUID().uuidString) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let category { content.categoryIdentifier = category }
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = Action(rawValue: response.actionIdentifier)
            ?? (response.notification.request.content.categoryIdentifier == "MEETING_STARTED" ? .record : nil)
        DispatchQueue.main.async { [weak self] in
            if let action { self?.onAction?(action) }
            completionHandler()
        }
    }
}
