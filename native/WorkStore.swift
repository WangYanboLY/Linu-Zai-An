import Combine
import Darwin
import Foundation

/// A conversation that belongs to a work item.
struct WorkLink: Codable, Identifiable, Equatable {
    let id: String
    let source: String
    let title: String
    let url: String?

    var destination: URL? { DestinationURL.forTask(id: id, source: source, raw: url) }

    /// What the work page, the card and its preview all call this conversation.
    func name(_ task: AgentTask?, else known: String? = nil) -> String {
        [task?.displayTitle, title, known].compactMap { $0 }.first { !$0.isEmpty } ?? "未命名对话"
    }

    /// The desktop app and the browser each name the same Claude chat in their own way.
    static func canonical(_ id: String) -> String {
        for prefix in ["claude-desktop:", "web:claude:"] where id.hasPrefix(prefix) {
            if let chat = UUID(uuidString: String(id.dropFirst(prefix.count))) {
                return "web:claude:" + chat.uuidString.lowercased()
            }
        }
        return id.hasPrefix("codex:") ? id.lowercased() : id
    }
}

/// Something being done, whichever conversations it is done in.
struct WorkItem: Decodable, Identifiable, Equatable {
    enum State: String, Decodable { case running, open, done, stopped }

    let id: String
    let number: String?
    let project: String?
    let title: String
    let owner: String?
    let state: State
    let stage: String
    let completed: Int?
    let total: Int?
    let updatedAt: String?
    let conversations: [WorkLink]
    /// Names it went by before two entries turned out to be one, or an older version named it.
    var aliases: [String]? = nil

    var names: [String] { [id] + (aliases ?? []) }

    /// Unfinished work that is registered or was touched in the last three days.
    func isOpen(now: Date = Date()) -> Bool {
        state == .open && (id.hasPrefix("dispatch:")
            || TimeText.date(updatedAt).map { now.timeIntervalSince($0) < 3 * 86_400 } ?? false)
    }

    /// Nil unless both numbers were really recorded.
    var fraction: Double? {
        guard let completed, let total, total > 0, (0...total).contains(completed) else { return nil }
        return Double(completed) / Double(total)
    }
    var ratio: String? { fraction == nil ? nil : "\(completed!)/\(total!)" }
}

/// A moment the user is needed: a result to look at, or a request that only they can answer.
struct WorkEvent: Decodable, Identifiable, Equatable {
    let id: String
    let kind: String
    let reason: String
    let at: String
    let works: [String]
    let conversation: String?
    /// Every conversation that put the same request, when several did.
    var conversations: [String]? = nil
    /// 原交办对象的姓名，有确证时才有。
    var noticeRecipient: String? = nil

    /// Whether the event came from this conversation, or was repeated in it.
    func concerns(_ id: String) -> Bool {
        let id = WorkLink.canonical(id)
        return ([conversation].compactMap { $0 } + (conversations ?? [])).contains { WorkLink.canonical($0) == id }
    }
    func onlyInternal(_ hidden: Set<String>) -> Bool {
        let keys = ([conversation].compactMap { $0 } + (conversations ?? [])).map(WorkLink.canonical)
        return !keys.isEmpty && keys.allSatisfy(hidden.contains)
    }
    var isResult: Bool { kind == "done" || kind == "ready" }
}

/// Reads the collector's work items and remembers which events the user was told about and has dealt with.
@MainActor
final class WorkStore: ObservableObject {
    @Published private(set) var items: [WorkItem] = []
    @Published private(set) var events: [WorkEvent] = []
    @Published private(set) var showingNewResult = false
    @Published private(set) var wording: [String: GoalWording] = [:]
    func useWording(_ updated: [String: GoalWording]) {
        if updated != wording { wording = updated }
    }
    @Published private(set) var storageError: String?
    @Published private var record = Record()
    @Published private var links = Links()

    private struct Snapshot: Decodable {
        let works: [WorkItem]
        let events: [WorkEvent]
    }

    private struct Record: Codable, Equatable {
        var version = 1
        /// Nothing from before this moment is news.
        var baseline: Date?
        var seen: [String: Date] = [:]
        var read: [String: Date] = [:]
        /// When a chat that only the desktop app knows started to wait.
        var waits: [String: Date] = [:]
    }

    private struct Links: Codable, Equatable {
        var version = 1
        var added: [String: [WorkLink]] = [:]
        var removed: [String: [String]] = [:]
    }

    private static let limit = 5000
    private let snapshotURL: URL
    private let recordURL: URL
    private let linksURL: URL
    private var snapshotStamp: Date?
    @Published private(set) var goals = WorkGoals()
    private let register: GoalRegister
    private var originalItems: [WorkItem] = []
    private var collected: [WorkEvent] = []
    // Only the original, ungrouped snapshot can establish ledger membership.
    private var internalIDs: Set<String> = []
    var hasEventSnapshot: Bool { snapshotStamp != nil }
    func isInternalEvent(_ id: String) -> Bool { internalIDs.contains(id) }
    private var recordIsReadable = true
    private var linksAreReadable = true
    private var expiry: Task<Void, Never>?

    init(directory: URL? = nil, assignments: GoalRegister? = nil) {
        let root = directory ?? FileManager.default.homeDirectoryForCurrentUser
        register = assignments ?? GoalRegister(root: root.appendingPathComponent("AISys-Local", isDirectory: true))
        let directory = directory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".agent-pet", isDirectory: true)
        snapshotURL = directory.appendingPathComponent("work.json")
        recordURL = directory.appendingPathComponent("work-events.json")
        linksURL = directory.appendingPathComponent("work-links.json")
        do { record = try PrivateFile.read(Record.self, from: recordURL) ?? Record() } catch { recordIsReadable = false }
        do { links = try PrivateFile.read(Links.self, from: linksURL) ?? Links() } catch { linksAreReadable = false }
        if !recordIsReadable || !linksAreReadable { storageError = "任务记录无法读取；请检查本机存储。" }
    }

    deinit { expiry?.cancel() }

    // MARK: Events

    /// Takes the latest snapshot and returns the events the user has not been told about yet.
    func refresh(tasks: [AgentTask] = [], now: Date = Date()) -> [WorkEvent] {
        let nextGoals = register.read(now: now)
        var changed = nextGoals != goals
        let modified = (try? FileManager.default.attributesOfItem(atPath: snapshotURL.path))?[.modificationDate] as? Date
        if let modified, modified != snapshotStamp, let data = try? Data(contentsOf: snapshotURL) {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            // Keep the last good snapshot when this one cannot be read.
            if let snapshot = try? decoder.decode(Snapshot.self, from: data) {
                if originalItems != snapshot.works { originalItems = snapshot.works; changed = true }
                let raw = snapshot.events.map { $0.ledgerEntry }
                let split = LedgerFrame(events: raw, works: snapshot.works.map { $0.ledgerWork })
                internalIDs = Set(split.ledgerOnly.map { $0.id }).subtracting(split.published.map { $0.id })
                // Match in original order. An ID may occur in both groups.
                var remaining = split.published[...]
                collected = snapshot.events.indices.compactMap { index in
                    guard raw[index] == remaining.first else { return nil }
                    remaining.removeFirst()
                    return snapshot.events[index]
                }
                snapshotStamp = modified
            }
        }
        if changed {
            if goals != nextGoals { goals = nextGoals }
            let rows = goals.rows(originalItems, links: correctedLinks)
            if items != rows { items = rows }
        }
        var next = record
        let current = collected + waits(in: tasks, record: &next, now: now)
        if events != current { events = current }
        guard snapshotStamp != nil || !current.isEmpty else { return [] }

        let baseline = next.baseline ?? now
        next.baseline = baseline
        var arrived: [WorkEvent] = []
        for event in current where next.seen[event.id] == nil {
            next.seen[event.id] = now
            if record.baseline != nil, let at = TimeText.date(event.at), at >= baseline {
                arrived.append(event)
            } else if event.isResult {
                // An old result is history. A request that is still open keeps counting, without a call.
                next.read[event.id] = now
            }
        }
        store(next, keeping: Set(current.map(\.id)))
        return arrived
    }

    /// Ordinary chats of the desktop app are only visible here, so their waiting is noted here as well.
    private func waits(in tasks: [AgentTask], record: inout Record, now: Date) -> [WorkEvent] {
        tasks.compactMap { task in
            guard task.id.hasPrefix("claude-desktop:") || task.id.hasPrefix("claude-project:") else { return nil }
            if task.status == "working" || task.status == "idle" { record.waits[task.id] = nil }
            guard task.status == "waiting" else { return nil }
            let since = record.waits[task.id] ?? now
            record.waits[task.id] = since
            let at = ISO8601DateFormatter().string(from: since.addingTimeInterval(1))
            return WorkEvent(id: "wait:\(task.id):\(Int(since.timeIntervalSince1970))", kind: "approval",
                             reason: task.reason ?? "在等你处理", at: at, works: [], conversation: task.id)
        }
    }

    func isRead(_ event: WorkEvent) -> Bool { record.read[event.id] != nil }

    /// What still waits for the user, newest first.
    var pending: [WorkEvent] { events.filter { !isRead($0) }.sorted { $0.at > $1.at } }

    func markRead(_ events: [WorkEvent], now: Date = Date()) {
        var next = record
        for event in events where !isInternalEvent(event.id) { next.read[event.id] = now; next.seen[event.id] = next.seen[event.id] ?? now }
        store(next, keeping: Set(self.events.map(\.id)))
        if !pending.contains(where: \.isResult) { stopReaction() }
    }

    /// Answers what a conversation asked. Its unseen results stay until they are looked at.
    func markRead(conversation id: String) {
        markRead(requests(in: id))
    }

    /// What still waits for an answer in one conversation, newest first.
    func requests(in conversation: String) -> [WorkEvent] {
        pending.filter { !$0.isResult && $0.concerns(conversation) }
    }

    /// Whether ticking this request leaves nothing else to answer in the conversation.
    func isLastRequest(_ event: WorkEvent, in conversation: String) -> Bool {
        !requests(in: conversation).contains { $0.id != event.id }
    }

    private func store(_ next: Record, keeping current: Set<String>) {
        guard next != record else { return }
        // Keep old receipts in both ledger maps even if they are absent from the view.
        let current = current.union(internalIDs)
        var next = next
        for path in [\Record.seen, \Record.read] where next[keyPath: path].count > Self.limit {
            let old = next[keyPath: path].filter { !current.contains($0.key) }.sorted { $0.value < $1.value }
            for entry in old.prefix(next[keyPath: path].count - Self.limit) { next[keyPath: path][entry.key] = nil }
        }
        record = next
        guard recordIsReadable else { return }
        save(next, to: recordURL)
    }

    // MARK: The reaction to a new result

    /// Three seconds of the theme's own picture for a result that has just come in.
    func react() {
        expiry?.cancel()
        showingNewResult = true
        let deadline = ContinuousClock.now + .seconds(3)
        expiry = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.stopReaction()
        }
    }

    func stopReaction() {
        expiry?.cancel()
        expiry = nil
        if showingNewResult { showingNewResult = false }
    }

    // MARK: Which conversation belongs to which work

    func item(_ id: String) -> WorkItem? {
        let key = goals.displayID(id)
        return items.first { $0.id == key } ?? items.first { $0.names.contains(id) }
    }

    /// The recorded conversations, with the user's corrections.
    func conversations(of item: WorkItem) -> [WorkLink] {
        goals.groups[item.id] == nil ? correctedLinks(item) : item.conversations
    }

    private func correctedLinks(_ item: WorkItem) -> [WorkLink] {
        let removed = Set(item.names.flatMap { links.removed[$0] ?? [] })
        var known: Set<String> = []
        return (item.conversations + item.names.flatMap { links.added[$0] ?? [] }).filter {
            let id = WorkLink.canonical($0.id)
            return !removed.contains(id) && known.insert(id).inserted
        }
    }

    func items(of conversation: String) -> [WorkItem] {
        let id = WorkLink.canonical(conversation)
        return items.filter { item in conversations(of: item).contains { WorkLink.canonical($0.id) == id } }
    }

    /// The work an event is about. Corrected links count; work nobody can name stays unassigned.
    func items(of event: WorkEvent) -> [WorkItem] {
        let keys = Set(event.works.map(goals.displayID))
        if !keys.isDisjoint(with: goals.groups.keys) {
            // Explicit assignment survives a link correction in a different step of the same goal.
            return items.filter { keys.contains($0.id) || !Set($0.names).isDisjoint(with: event.works) }
        }
        guard let conversation = event.conversation else { return items.filter { !Set($0.names).isDisjoint(with: event.works) } }
        let linked = items(of: conversation)
        let named = linked.filter { !Set($0.names).isDisjoint(with: event.works) }
        if !named.isEmpty { return named }
        let id = WorkLink.canonical(conversation)
        return linked.filter { item in
            item.state != .done && item.names.contains { links.added[$0]?.contains { WorkLink.canonical($0.id) == id } == true }
        }
    }

    func pending(for item: WorkItem) -> [WorkEvent] {
        pending.filter { event in items(of: event).contains { $0.id == item.id } }
    }

    func link(_ conversation: WorkLink, to item: WorkItem) {
        let id = WorkLink.canonical(conversation.id)
        var next = links
        for name in item.names { next.removed[name]?.removeAll { $0 == id } }
        if !(item.conversations + item.names.flatMap { next.added[$0] ?? [] }).contains(where: { WorkLink.canonical($0.id) == id }) {
            next.added[item.id, default: []].append(conversation)
        }
        store(next)
    }

    func unlink(_ conversation: String, from item: WorkItem) {
        let id = WorkLink.canonical(conversation)
        var next = links
        for name in item.names { next.added[name]?.removeAll { WorkLink.canonical($0.id) == id } }
        if next.removed[item.id]?.contains(id) != true { next.removed[item.id, default: []].append(id) }
        store(next)
    }

    private func store(_ next: Links) {
        guard linksAreReadable, next != links else { return }
        var next = next
        next.added = next.added.filter { !$0.value.isEmpty }
        next.removed = next.removed.filter { !$0.value.isEmpty }
        if save(next, to: linksURL) { links = next }
    }

    @discardableResult
    private func save<Value: Encodable>(_ value: Value, to url: URL) -> Bool {
        do {
            try PrivateFile.write(value, to: url)
            storageError = nil
            return true
        } catch {
            storageError = "任务记录暂时无法保存；请检查本机存储。"
            return false
        }
    }
}

/// Small files only this user can read, replaced in one step and never through a link.
enum PrivateFile {
    static func read<Value: Decodable>(_ type: Value.Type, from url: URL) throws -> Value? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= 32 * 1024 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(type, from: Data(contentsOf: url))
    }

    static func write<Value: Encodable>(_ value: Value, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(value), directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var info = stat()
        if lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) != S_IFREG { throw CocoaError(.fileWriteUnknown) }
        let temporary = directory.appendingPathComponent(".work-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        guard rename(temporary.path, url.path) == 0 else {
            let code = errno
            unlink(temporary.path)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}

extension WorkEvent {
    var ledgerEntry: LedgerEvent {
        let single = works.count == 1 ? works[0] : nil
        let other = conversations?.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var row = LedgerEvent(id: id, kind: kind, purpose: nil)
        row.sources = works
        row.workID = single
        row.workKey = single
        row.conversationID = conversation
        row.sideConversationID = other
        row.isDamaged = (conversations?.isEmpty == false && other == nil)
        row.at = TimeText.date(at)
        row.signature = noticeRecipient ?? ""
        return row
    }
}
private extension WorkItem {
    var ledgerWork: LedgerWork {
        LedgerWork(id: id, number: number, state: state.rawValue, conversationID: conversations.first?.id)
    }
}
