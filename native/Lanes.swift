import SwiftUI

/// The three things the pet counts. A lane has the same color and the same number
/// above the pet and in the panel.
enum Lane: String, CaseIterable, Identifiable, Decodable {
    case running
    case answers
    case attention

    var id: String { rawValue }

    var title: String {
        switch self {
        case .running: return "进行中"
        case .answers: return "待看"
        case .attention: return "需要处理"
        }
    }

    var emptyMessage: String {
        switch self {
        case .running: return "没有正在跑的对话"
        case .answers: return "没有等你看的结果"
        case .attention: return "没有等你处理的对话"
        }
    }
}

extension AgentTask {
    @MainActor
    func isVisible(inbox: AnswerInbox, resolutions: ManualResolutionStore) -> Bool {
        SourceCategory.allCases.contains { $0.includes(source) }
            && !inbox.isRead(self) && !resolutions.isResolved(id: id)
    }
}

/// What each lane holds right now. The pet and the panel both read this.
/// An answer that merely ended is kept as history and counts nowhere.
struct Overview {
    private let lanes: [Lane: [AgentTask]]
    /// Finished work and results the user has not looked at yet.
    let results: [WorkEvent]
    /// Requests from work or conversations that are not in the attention lane themselves, such as running ones.
    let requests: [WorkEvent]
    let recentAnswers: [AgentTask]
    let showingNewAnswer: Bool

    @MainActor
    init(tasks: [AgentTask], work: WorkStore, inbox: AnswerInbox, resolutions: ManualResolutionStore) {
        showingNewAnswer = work.showingNewResult
        let open = tasks.filter { $0.isVisible(inbox: inbox, resolutions: resolutions) }.sorted { $0.updatedAt > $1.updatedAt }
        let asking = work.events.filter { !$0.isResult }, pending = work.pending
        // A conversation that asked more than once is listed by its open requests, so each is ticked on its own.
        let waiting = open.filter { task in
            guard task.lane == .attention && task.needsUser else { return false }
            return asking.filter { $0.concerns(task.id) }.count < 2 || work.requests(in: task.id).isEmpty
        }
        lanes = [.running: open.filter { $0.lane == .running }, .attention: waiting]
        recentAnswers = open.filter { $0.lane == .answers || ($0.lane == .attention && !$0.needsUser) }
        let listed = Set(waiting.map { WorkLink.canonical($0.id) })
        results = pending.filter(\.isResult)
        requests = pending.filter { event in
            guard !event.isResult else { return false }
            guard let id = event.conversation else { return true }
            return !listed.contains(where: event.concerns) && !resolutions.isResolved(id: id)
        }
    }

    func items(_ lane: Lane, in category: SourceCategory? = nil) -> [AgentTask] {
        lanes[lane, default: []].filter { category?.includes($0.source) ?? true }
    }

    func count(_ lane: Lane) -> Int {
        switch lane {
        case .running: return items(lane).count
        case .answers: return results.count
        case .attention: return items(lane).count + requests.count
        }
    }
}

/// Any conversation this Mac knows about, however old.
struct Conversation: Decodable, Identifiable {
    let id: String
    let source: String
    let title: String
    let project: String?
    let updatedAt: String?
    let url: String?

    var destination: URL? { DestinationURL.forTask(id: id, source: source, raw: url) }
}

/// Reads the collector's list of every conversation.
@MainActor
final class ConversationLibrary: ObservableObject {
    @Published private(set) var conversations: [Conversation] = []

    private struct File: Decodable { let conversations: [Conversation] }
    private let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".agent-pet/conversations.json")
    private var loadedAt: Date?

    func reload() {
        let modified = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
        guard let modified, modified != loadedAt, let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let file = try? decoder.decode(File.self, from: data) else { return }
        conversations = file.conversations
        loadedAt = modified
    }

    func conversations(in category: SourceCategory, matching query: String) -> [Conversation] {
        let words = query.split(separator: " ")
        return conversations.filter { conversation in
            category.includes(conversation.source) && words.allSatisfy { word in
                conversation.title.localizedCaseInsensitiveContains(word)
                    || conversation.project?.localizedCaseInsensitiveContains(word) == true
            }
        }
    }
}
