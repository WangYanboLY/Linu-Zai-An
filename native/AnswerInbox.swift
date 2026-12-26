import Foundation

/// The answers ticked off or opened from the pet. Codex and Claude only notice
/// the ones that are opened in their own windows.
@MainActor
final class AnswerInbox: ObservableObject {
    /// The last answer dealt with in each conversation.
    @Published private var read: [String: String]
    private static let key = "readAnswers"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        read = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }

    /// 真提问不算回答，即使 id 和版本与读过的回答相同，也不会被当成已读。
    func isRead(_ task: AgentTask) -> Bool {
        task.isRecentAnswer && read[task.id] == task.revision
    }

    func markRead(_ tasks: [AgentTask]) {
        for task in tasks where task.isRecentAnswer {
            read[task.id] = task.revision
        }
        defaults.set(read, forKey: Self.key)
    }
}
