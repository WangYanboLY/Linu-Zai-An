import AppKit
import ApplicationServices

struct TaskSnapshot: Decodable {
    let generatedAt: String
    let tasks: [AgentTask]
}

/// An earlier answer can still be unread while a different turn is running.
/// This is not another conversation, or an event for WorkStore.
struct PendingAnswer: Decodable {
    let revision: String
    let at: String
    let evidence: String
}

struct AgentTask: Decodable, Identifiable {
    let id: String
    let source: String
    let familyId: String
    let family: String
    let title: String
    let topicLabel: String?
    let status: String
    let updatedAt: String
    let detail: String?
    let completed: Int?
    let total: Int?
    let url: String?
    let answerRevision: String?
    /// The circle it belongs to, or nil when it needs nothing.
    let lane: Lane?
    /// Why it needs the user, in a few words.
    let reason: String?
    /// Whether something was really requested or broke, rather than guessed from how an answer ends.
    var needsYou: Bool? = nil
    var pendingAnswer: PendingAnswer? = nil
    var answerEvidence: String? = nil
    var interrupted: Bool? = nil
    var audience: String? = nil
    var seat: String? = nil
    var familiar: Bool? = nil
    var startedAt: String? = nil
    var durationMs: Int? = nil
    var forReader: Bool { audience != "internal" && audience != "relay" }

    var needsUser: Bool { needsYou ?? (normalizedStatus == "waiting" || interrupted == true) }
    /// Changes with every new answer.
    var revision: String { answerRevision ?? updatedAt }
    var normalizedStatus: String { status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    /// Nil for chats that were started without a folder.
    var projectName: String? { familyId == id || familyId.hasPrefix("web:") || family.isEmpty ? nil : family }
    var displayTitle: String {
        let label = topicLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !label.isEmpty { return label }
        return title.isEmpty ? "未命名对话" : title
    }
    var hasDistinctTopicLabel: Bool {
        guard let label = topicLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !label.isEmpty, !title.isEmpty else { return false }
        return label != title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var observedProgress: String? {
        guard let completed, let total, total > 0, completed >= 0, completed <= total else { return nil }
        return "\(completed)/\(total)"
    }

    var destination: URL? {
        DestinationURL.forTask(id: id, source: source, raw: url)
    }

    /// Constructed only for the inbox. Keep the original identity for read receipts.
    var recentAnswer: AgentTask? {
        guard forReader else { return nil }
        guard let answer = pendingAnswer, !answer.revision.isEmpty else {
            return isRecentAnswer ? self : nil
        }
        return AgentTask(id: id, source: source, familyId: familyId, family: family,
                         title: title, topicLabel: topicLabel, status: "idle", updatedAt: answer.at,
                         detail: nil, completed: nil, total: nil, url: url,
                         answerRevision: answer.revision, lane: .answers, reason: nil,
                         needsYou: false, answerEvidence: answer.evidence,
                         audience: audience, seat: seat, familiar: familiar)
    }
}

enum SourceCategory: String, CaseIterable, Identifiable {
    case gpt
    case claude

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gpt: return "GPT"
        case .claude: return "Claude"
        }
    }

    func includes(_ source: String) -> Bool {
        switch self {
        case .gpt: return ["codex", "chatgpt", "gpt"].contains(SourceStyle.normalized(source))
        case .claude: return ["claude", "claude_code", "claudecode"].contains(SourceStyle.normalized(source))
        }
    }
}

@MainActor
final class TaskStore: ObservableObject {
    @Published private(set) var tasks: [AgentTask] = []
    @Published private(set) var generatedAt: String?
    @Published private(set) var message: String = "正在读取任务…"
    @Published private(set) var hasSnapshot = false
    @Published private(set) var claudeDesktopAccessRequired = false

    let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".agent-pet/tasks.json")

    private var timer: Timer?
    private var collectorTasks: [AgentTask] = []
    private var desktopTasks: [AgentTask] = []
    private var projectTasks: [AgentTask] = []
    private var projectSince: [String: (status: String, at: String)] = [:]
    private var collectorHasSnapshot = false
    private var desktopScanInFlight = false
    private let desktopState = ClaudeDesktopTaskState()
    var onSnapshot: (([AgentTask]) -> Void)?

    init() {
        reload()
        pollClaudeDesktop()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.reload()
                self?.pollClaudeDesktop()
            }
        }
    }

    func reload() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            collectorTasks = []
            generatedAt = nil
            collectorHasSnapshot = false
            publishTasks()
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let snapshot = try decoder.decode(TaskSnapshot.self, from: data)
            collectorTasks = snapshot.tasks
            generatedAt = snapshot.generatedAt
            collectorHasSnapshot = true
            publishTasks()
        } catch {
            // Keep the last good snapshot if a writer is replacing the file.
            message = "本次读取失败：\(error.localizedDescription)"
        }
    }

    func requestClaudeDesktopAccess() {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        pollClaudeDesktop()
    }

    private func pollClaudeDesktop() {
        guard !desktopScanInFlight else { return }
        desktopScanInFlight = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let scan = ClaudeDesktopAX.scan()
            let threads = ClaudeDesktopAX.windows().compactMap(ClaudeProjectThreadAX.scan)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.desktopScanInFlight = false
                self.applyProjectThreads(threads)
                self.applyClaudeDesktop(scan)
            }
        }
    }

    private func applyClaudeDesktop(_ scan: ClaudeDesktopScan) {
        if case .unavailable(let reason) = scan {
            claudeDesktopAccessRequired = reason == "accessibility_permission_denied"
        } else {
            claudeDesktopAccessRequired = false
        }
        desktopTasks = desktopState.update(scan).map { chat in
            AgentTask(id: "claude-desktop:\(chat.key)", source: "Claude",
                      familyId: "claude-desktop:\(chat.family)", family: chat.family,
                      title: chat.title, topicLabel: nil, status: chat.status,
                      updatedAt: chat.updatedAt, detail: "Claude 桌面聊天",
                      completed: nil, total: nil, url: chat.url, answerRevision: nil,
                      lane: ["working": .running, "waiting": .attention][chat.status],
                      reason: chat.status == "waiting" ? "在等你回复" : nil)
        }
        publishTasks()
    }

    /// The project threads on screen. One without evidence of its state is only a link, in no lane.
    private func applyProjectThreads(_ threads: [ClaudeProjectThread], now: Date = Date()) {
        var next: [String: (status: String, at: String)] = [:]
        let unique = ClaudeDesktopAX.strongest(threads, key: \.link.threadID, status: \.status)
        projectTasks = unique.compactMap { thread in
            let id = "claude-project:" + thread.link.threadID, status = thread.status ?? "unknown"
            guard next[id] == nil else { return nil }
            let earlier = projectSince[id]
            let at = earlier?.status == status ? earlier!.at : ISO8601DateFormatter().string(from: now)
            next[id] = (status, at)
            return AgentTask(id: id, source: "Claude", familyId: id, family: "Claude Project",
                             title: thread.title ?? "Claude Project 对话", topicLabel: nil, status: status, updatedAt: at,
                             detail: "Claude Project", completed: nil, total: nil, url: thread.link.url, answerRevision: nil,
                             lane: ["working": .running, "waiting": .attention][status],
                             reason: status == "waiting" ? "在等你批准" : nil)
        }
        projectSince = next
    }

    private func publishTasks() {
        tasks = Self.combined(collectorTasks, desktopTasks) + projectTasks
        hasSnapshot = collectorHasSnapshot || !tasks.isEmpty
        message = tasks.isEmpty
            ? (collectorHasSnapshot ? "目前没有观察到任务。" : "等待任务数据。采集器尚未写入 tasks.json。")
            : ""
        onSnapshot?(tasks)
    }

    /// Only a shared chat UUID establishes that the browser and app show the same chat.
    static func combined(_ feed: [AgentTask], _ desktop: [AgentTask]) -> [AgentTask] {
        var output = feed
        var web: [String: Int] = [:]
        for (index, task) in feed.enumerated() where task.id.hasPrefix("web:claude:") {
            web[WorkLink.canonical(task.id)] = index
        }
        for local in desktop {
            guard let index = web[WorkLink.canonical(local.id)] else { output.append(local); continue }
            let tab = output[index]
            guard local.lane == .attention || local.lane == .running,
                  !tab.needsUser, tab.lane != .running || local.lane == .attention else { continue }
            // Preserve the web identity for receipts and links even if only AX sees activity.
            let prior = tab.isRecentAnswer ? PendingAnswer(revision: tab.revision, at: tab.updatedAt,
                                                          evidence: tab.answerEvidence ?? "browser") : nil
            output[index] = AgentTask(id: tab.id, source: tab.source, familyId: tab.familyId, family: tab.family,
                                      title: tab.title, topicLabel: tab.topicLabel, status: local.status,
                                      updatedAt: local.updatedAt, detail: local.detail, completed: nil, total: nil,
                                      url: tab.url, answerRevision: nil, lane: local.lane, reason: local.reason,
                                      needsYou: local.needsUser, pendingAnswer: prior)
        }
        return output
    }

    var isStale: Bool {
        guard collectorHasSnapshot else { return false }
        guard let date = TimeText.date(generatedAt) else { return true }
        return abs(Date().timeIntervalSince(date)) > 15
    }
}

enum TimeText {
    static func date(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let regular = ISO8601DateFormatter()
        regular.formatOptions = [.withInternetDateTime]
        return precise.date(from: raw) ?? regular.date(from: raw)
    }

    static func display(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "未提供" }
        guard let parsed = date(raw) else { return raw }
        return display(parsed)
    }

    static func display(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
        return formatter.string(from: date)
    }

    /// Clock time for today, with the date in front for anything older.
    static func compact(_ raw: String?) -> String {
        let isToday = date(raw).map(Calendar.current.isDateInToday) ?? false
        return format(raw, isToday ? "HH:mm" : "M-d HH:mm")
    }

    static func format(_ raw: String?, _ format: String) -> String {
        guard let parsed = date(raw) else { return "时间未知" }
        let formatter = DateFormatter()
        formatter.dateFormat = format
        return formatter.string(from: parsed)
    }
}

enum SourceStyle {
    static func normalized(_ source: String) -> String {
        source.lowercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
    }

    /// Claude Code sessions opened in the desktop app also call themselves "Claude".
    static func label(_ source: String, id: String) -> String {
        if id.hasPrefix("claude-code-2:") { return "Claude Code Ⅱ" }
        return id.hasPrefix("claude-code:") ? "Claude Code" : label(source)
    }

    static func label(_ source: String) -> String {
        switch normalized(source) {
        case "codex": return "Codex"
        case "claude_code", "claudecode": return "Claude Code"
        case "claude": return "Claude"
        case "chatgpt", "gpt": return "ChatGPT"
        default: return source.isEmpty ? "其他" : source
        }
    }
}

enum DestinationURL {
    static func forTask(id: String, source: String, raw: String?) -> URL? {
        // The system's URL handler cannot select a specific local Code profile.
        guard !id.hasPrefix("claude-code-2:") else { return nil }
        if let raw, let parsed = URL(string: raw),
           let scheme = parsed.scheme?.lowercased() {
            if ["https", "http", "codex"].contains(scheme) { return parsed }
            if scheme == "claude", SourceStyle.normalized(source) == "claude",
               id.hasPrefix("claude-code:"), parsed.host == "code", parsed.path == "/continue",
               parsed.fragment == nil,
               let components = URLComponents(url: parsed, resolvingAgainstBaseURL: false),
               let items = components.queryItems, items.count == 1,
               items[0].name == "session", let sessionID = items[0].value,
               sessionID.hasPrefix("local_"),
               UUID(uuidString: String(sessionID.dropFirst("local_".count))) != nil {
                return parsed
            }
            if scheme == "claude", SourceStyle.normalized(source) == "claude",
               id.hasPrefix("claude-desktop:"), parsed.host == "claude.ai",
               parsed.fragment == nil, parsed.query == nil,
               parsed.path.hasPrefix("/chat/"),
               let taskUUID = UUID(uuidString: String(id.dropFirst("claude-desktop:".count))),
               let linkUUID = UUID(uuidString: String(parsed.path.dropFirst("/chat/".count))),
               taskUUID == linkUUID {
                return parsed
            }
        }
        guard SourceStyle.normalized(source) == "codex", id.hasPrefix("codex:") else { return nil }
        let threadID = String(id.dropFirst("codex:".count))
        guard UUID(uuidString: threadID) != nil else { return nil }
        return URL(string: "codex://threads/\(threadID)")
    }
}
