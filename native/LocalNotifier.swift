import Foundation
import os
import UserNotifications

private let notificationLogger = Logger(subsystem: "local.agentpet.desktop", category: "notifications")

/// Where a click on a notification leads. Older notifications only name a conversation.
struct NotificationTarget {
    var conversation: String?
    var work: String?
    var event: String?
}

/// Sends every notification, and opens the work or conversation of the one that is clicked.
@MainActor
final class LocalNotifier: NSObject, UNUserNotificationCenterDelegate {
    private struct Message {
        let target: NotificationTarget
        let title: String
        let body: String
        let silent: Bool

        /// "交办 · 做完了，等你看" over the work's title. A long reason moves into the body.
        init(_ event: WorkEvent, work: WorkItem?, conversation: AgentTask?, silent: Bool) {
            self.silent = silent
            target = NotificationTarget(conversation: event.conversation, work: work?.id, event: event.id)
            let place = work?.project ?? conversation.map { SourceStyle.label($0.source, id: $0.id) } ?? "Agent Pet"
            let name = work?.title ?? conversation?.displayTitle ?? "未命名对话"
            let isShort = event.reason.count <= 16
            title = String("\(place) · \(isShort ? event.reason : (event.isResult ? "等你看" : "等你决定"))".prefix(80))
            body = String((isShort ? name : name + "\n" + event.reason).prefix(500))
        }
    }

    private let center = UNUserNotificationCenter.current()
    private var pending: [Message] = []
    private var onOpen: ((NotificationTarget) -> Void)?

    /// Call before the app has finished launching: a click on a notification may be what started it.
    func prepare(onOpen: @escaping (NotificationTarget) -> Void) {
        self.onOpen = onOpen
        center.delegate = self
    }

    /// Asks for permission only when there is something to show. macOS puts the question to the user once and
    /// answers from System Settings afterwards, so a change made there counts without a restart.
    func notify(_ event: WorkEvent, work: WorkItem?, conversation: AgentTask?, silent: Bool = false) {
        guard !event.id.isEmpty, event.id.utf8.count <= 1024 else { return }
        pending.append(Message(event, work: work, conversation: conversation, silent: silent))
        guard pending.count == 1 else { return }
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            if let error {
                notificationLogger.error("Notification authorization failed: \(error.localizedDescription, privacy: .public)")
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if granted { self.pending.forEach(self.schedule) }
                self.pending.removeAll()
            }
        }
    }

    private func schedule(_ message: Message) {
        let content = UNMutableNotificationContent()
        content.title = message.title
        content.body = message.body
        if !message.silent { content.sound = .default }
        content.userInfo = ["taskID": message.target.conversation, "workID": message.target.work,
                            "eventID": message.target.event].compactMapValues { $0 }
        center.add(UNNotificationRequest(identifier: "agent-pet.\(UUID().uuidString)", content: content, trigger: nil)) { error in
            if let error {
                notificationLogger.error("Could not schedule local notification: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.content.sound == nil ? [.banner] : [.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        func identifier(_ key: String) -> String? {
            (info[key] as? String).flatMap { $0.isEmpty || $0.utf8.count > 1024 ? nil : $0 }
        }
        let target = NotificationTarget(conversation: identifier("taskID"), work: identifier("workID"), event: identifier("eventID"))
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              target.conversation != nil || target.work != nil else {
            completionHandler()
            return
        }
        Task { @MainActor [weak self] in
            self?.onOpen?(target)
            completionHandler()
        }
    }
}
