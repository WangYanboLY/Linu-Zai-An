import SwiftUI

/// 运行、回答、待人判断三类，猫头三个图标各对一类。
/// title 用于任务口径；猫头信封数的是最近回答，名称取 badgeTitle。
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


    /// 猫头图标的名称。信封数的是最近回答，不是任务交件。
    var badgeTitle: String { self == .answers ? "最近回答" : title }
    var emptyMessage: String {
        switch self {
        case .running: return "没有正在跑的对话"
        case .answers: return "没有等你看的结果"
        case .attention: return "没有等你处理的对话"
        }
    }
}

extension AgentTask {
    /// 最近回答：普通回答，加上只是猜测要人看、并没有真正提问的 attention。
    var isRecentAnswer: Bool {
        lane == .answers || (lane == .attention && !needsUser)
    }

    @MainActor
    func isVisible(inbox: AnswerInbox, resolutions: ManualResolutionStore) -> Bool {
        forReader && SourceCategory.allCases.contains { $0.includes(source) }
            && !inbox.isRead(self) && !resolutions.isResolved(id: id)
    }
}

/// 猫头和点猫后的面板共用的一份快照。
/// count 是任务口径，answers 数任务交件；badgeCount 供猫头用，信封数 recentAnswers。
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
        let hidden = Set(tasks.filter { !$0.forReader }.map { WorkLink.canonical($0.id) })
        let asking = work.events.filter { !$0.isResult }, pending = work.pending
        // A conversation that asked more than once is listed by its open requests, so each is ticked on its own.
        let waiting = open.filter { task in
            guard task.lane == .attention && task.needsUser else { return false }
            return asking.filter { $0.concerns(task.id) }.count < 2 || work.requests(in: task.id).isEmpty
        }
        lanes = [.running: open.filter { $0.lane == .running }, .attention: waiting]
        recentAnswers = tasks.compactMap(\.recentAnswer)
            .filter { $0.isVisible(inbox: inbox, resolutions: resolutions) }
            .sorted { $0.updatedAt > $1.updatedAt }
        let listed = Set(waiting.map { WorkLink.canonical($0.id) })
        results = pending.filter { $0.isResult && !$0.onlyInternal(hidden) }
        requests = pending.filter { event in
            guard !event.isResult, !event.onlyInternal(hidden) else { return false }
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

    /// 猫头图标上的数。信封与点猫后的列表同取 recentAnswers，其余沿用任务口径。
    func badgeCount(_ lane: Lane) -> Int {
        lane == .answers ? recentAnswers.count : count(lane)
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

    var audience: String? = nil
    var seat: String? = nil
    var familiar: Bool? = nil
    var forReader: Bool { audience != "internal" && audience != "relay" }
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
            conversation.forReader && category.includes(conversation.source) && words.allSatisfy { word in
                conversation.title.localizedCaseInsensitiveContains(word)
                    || conversation.seat?.localizedCaseInsensitiveContains(word) == true
            }
        }
    }
}
