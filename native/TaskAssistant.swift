import AppKit
import SwiftUI

/// A local projection of recorded work. No conversation text or network access is needed.
enum AssistantPhase: String, CaseIterable {
    case action = "待处理", results = "待看", risk = "已到期", personal = "我的待办"
    case running = "进行中", waiting = "等人", paused = "已暂停", done = "已完成"
    var icon: String {
        switch self {
        case .results: return "tray"
        case .paused: return "pause.circle"
        case .personal: return "checklist"
        case .running: return "circle.dotted"
        case .waiting: return "hourglass"
        case .action: return "hand.tap"
        case .done: return "checkmark.circle"
        case .risk: return "clock.badge.exclamationmark"
        }
    }

    static func classify(state: WorkItem.State, stage: String, needsUser: Bool) -> Self {
        if needsUser { return .action }
        if state == .done { return .done }
        if state == .stopped { return .paused }
        if ["等待同事", "等待他人", "等人", "待协作", "等待承办", "待领", "待认领"].contains(stage) {
            return .waiting
        }
        return .running
    }
}

struct PersonalReminder: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var due: Date?
    var done = false
    var notified = false

    func isDue(now: Date) -> Bool {
        !done && !notified && (due.map { $0 <= now } ?? false)
    }
}

@MainActor
final class AssistantLocal: ObservableObject {
    static let shared = AssistantLocal()
    @Published private(set) var reminders: [PersonalReminder] = []
    @Published private(set) var error: String?
    private let file: URL
    private var writable = true
    private let defaults: UserDefaults

    init(file: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".agent-pet/assistant-reminders.json"), defaults: UserDefaults = .standard) {
        self.file = file
        self.defaults = defaults
        do { reminders = try PrivateFile.read([PersonalReminder].self, from: file) ?? [] }
        catch { writable = false; self.error = "本地待办无法读取，原文件已保留。" }
    }

    private func commit(_ next: [PersonalReminder]) {
        guard writable else { return }
        do { try PrivateFile.write(next, to: file); reminders = next; error = nil }
        catch { self.error = "本地待办保存失败。" }
    }

    @discardableResult func add(_ title: String, due: Date?) -> Bool {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count <= 120 else { return false }
        let before = reminders.count
        commit(reminders + [PersonalReminder(title: clean, due: due)])
        return reminders.count > before
    }

    func visible(_ filter: AssistantPhase?, now: Date) -> [PersonalReminder] {
        reminders.filter { item in
            switch filter {
            case nil, .personal: return !item.done
            case .done: return item.done
            case .risk: return !item.done && item.due.map { $0 <= now } == true
            default: return false
            }
        }.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
    }

    func toggle(_ id: UUID) {
        var next = reminders
        guard let index = next.firstIndex(where: { $0.id == id }) else { return }
        next[index].done.toggle()
        commit(next)
    }

    /// One gentle follow-up for a still-open, explicitly recorded user request.
    /// Old or undated requests do not generate a new alert on startup.
    func followups(_ events: [WorkEvent], now: Date) -> [WorkEvent] {
        let sent = Set(defaults.stringArray(forKey: "assistant.followed") ?? [])
        return events.filter {
            guard !$0.isResult, !sent.contains($0.id), let date = TimeText.date($0.at) else { return false }
            let age = now.timeIntervalSince(date)
            return age >= 86_400 && age < 7 * 86_400
        }
    }

    func markFollowed(_ events: [WorkEvent]) {
        guard !events.isEmpty else { return }
        let old = defaults.stringArray(forKey: "assistant.followed") ?? []
        defaults.set(Array((old + events.map(\.id)).suffix(5000)), forKey: "assistant.followed")
    }

    func due(now: Date) -> [PersonalReminder] { reminders.filter { $0.isDue(now: now) } }
    func markNotified(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        var next = reminders
        for index in next.indices where ids.contains(next[index].id) { next[index].notified = true }
        commit(next)
    }
}

/// One result digest per interval; requests for the user are always immediate.
/// Queued results are rechecked against the current unread set before delivery.
struct AssistantNoticeQueue {
    private(set) var queued: [String: WorkEvent] = [:]
    private var sent = Set<String>()
    private var lastDigest: Date?

    mutating func receive(_ events: [WorkEvent]) -> [WorkEvent] {
        var urgent: [WorkEvent] = []
        for event in events where !sent.contains(event.id) && queued[event.id] == nil {
            if event.isResult { queued[event.id] = event }
            else { sent.insert(event.id); urgent.append(event) }
        }
        return urgent
    }

    mutating func digest(unread: Set<String>, now: Date) -> [WorkEvent] {
        queued = queued.filter { unread.contains($0.key) }
        guard !queued.isEmpty, lastDigest.map({ now.timeIntervalSince($0) >= 90 }) ?? true else { return [] }
        let result = queued.values.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
        sent.formUnion(result.map(\.id))
        queued.removeAll()
        lastDigest = now
        // WorkStore keeps the durable read/seen ledger. Bound this session's extra cache.
        if sent.count > 5000 { sent = Set(result.map(\.id)) }
        return result
    }
}

/// Commands are explicitly submitted from the shared composer. They never include
/// saved thoughts or conversation history, and never invoke a remote model.
enum AssistantCommand {
    enum Result: Equatable {
        case show(AssistantPhase?), tokens(String), added, unsupported
    }

    @MainActor
    static func run(_ text: String, local store: AssistantLocal? = nil) -> Result {
        let local = store ?? .shared
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = command.replacingOccurrences(of: " ", with: "")
        let choices: [(String, AssistantPhase?)] = [
            ("全部任务", nil), ("查看全部任务", nil), ("查看任务", nil),
            ("查看进行中", .running), ("列出进行中的任务", .running),
            ("查看等人", .waiting), ("查看等待中", .waiting),
            ("查看需要处理", .action), ("查看待处理", .action),
            ("查看已完成", .done), ("查看可能遗漏", .risk), ("查看已到期", .risk),
            ("查看待办", .personal), ("查看待看", .results), ("查看已暂停", .paused)
        ]
        switch normalized {
        case "过去24小时用量", "24小时用量": return .tokens("24h")
        case "用量", "查看用量": return .tokens("1h")
        case "过去一小时用量", "过去1小时用量", "近一小时用量": return .tokens("1h")
        case "重置后用量": return .tokens("reset")
        default: break
        }
        if let match = choices.first(where: { $0.0 == normalized }) { return .show(match.1) }
        for prefix in ["添加待办：", "添加待办:", "记待办：", "记待办:"] where command.hasPrefix(prefix) {
            let title = String(command.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, title.count <= 120 else { return .unsupported }
            return local.add(title, due: nil) ? .added : .unsupported
        }
        // An explicit local date keeps reminder scheduling unambiguous.
        if command.hasPrefix("提醒我 ") {
            let rest = String(command.dropFirst(4))
            let parts = rest.split(separator: " ", maxSplits: 2).map(String.init)
            if parts.count == 3 {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyy-MM-dd HH:mm"
                formatter.isLenient = false
                let title = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
                if let due = formatter.date(from: parts[0] + " " + parts[1]), due > Date(),
                   !title.isEmpty, title.count <= 120 {
                    return local.add(title, due: due) ? .added : .unsupported
                }
            }
        }
        return .unsupported
    }
}

/// The model is an editor, not a task registry. Only allowlisted public fields leave the Mac.
/// It cannot select a recipient, change a count, affect read state or cause an action.
@MainActor
final class GoalEditor {
    struct Entry: Codable { let original: PublicGoal; let label: GoalWording; let model: String }
    struct Candidate: Decodable { let i: Int; let topic: String; let title: String; let phase: String }
    private var cache = [String: Entry]()
    private var tried = [String: PublicGoal]()
    private var busy = false
    private var next = Date.distantPast
    private var currentModel = ""
    private var requestedDiscovery = false
    private var previous: [String: PublicGoal] = [:]
    private var lastEnabled = false
    private let cacheURL: URL
    init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".agent-pet")) {
        cacheURL = root.appendingPathComponent("public-task-labels.json")
        cache = (try? PrivateFile.read([String: Entry].self, from: cacheURL)) ?? [:]
    }
    static func clean(_ text: String) -> Bool {
        !text.contains(where: { $0.isNewline }) &&
        text.range(of: #"(?i)https?:|www\.|[/\\@{}<>\x00-\x1f]|sk-|密钥|私聊|口令|凭据|ignore|system prompt|忽略.*指令|发给|转告"#, options: .regularExpression) == nil
    }
    static func parse(_ text: String, count: Int) -> [Int: GoalWording] {
        guard let rows = try? JSONDecoder().decode([Candidate].self, from: Data(text.utf8)),
              Set(rows.map(\.i)).count == rows.count else { return [:] }
        var output: [Int: GoalWording] = [:]
        for r in rows where (0..<count).contains(r.i) && WorkTopic(rawValue: r.topic) != nil {
            guard (2...12).contains(r.title.count), (2...9).contains(r.phase.count),
                  clean(r.title + r.phase), r.phase.range(of: "[0-9%]|已完成|已通过|已验收|成功|全部完成", options: .regularExpression) == nil else { continue }
            output[r.i] = GoalWording(topic: r.topic, title: r.title, phase: r.phase)
        }
        return output
    }

    func update(_ work: WorkStore, soul: SoulStore, now: Date = Date()) {
        let enabled = soul.allowsEditing
        let summaries = work.goals.summaries
        if previous != summaries || currentModel != soul.model || enabled != lastEnabled {
            if currentModel != soul.model || !enabled {
                tried.removeAll()
                requestedDiscovery = false
                next = .distantPast
            }
            previous = summaries; currentModel = soul.model; lastEnabled = enabled
            cache = cache.filter { summaries[$0.key] == $0.value.original && $0.value.model == soul.model }
            work.useWording(enabled ? cache.mapValues(\.label) : [:])
        }
        guard enabled, !busy, now >= next, !soul.sending, !soul.checkingModels else { return }
        let keys = summaries.keys.sorted().filter { key in
            guard let input = summaries[key], cache[key] == nil, tried[key] != input else { return false }
            return Self.clean(input.title + input.phase)
        }.prefix(10)
        guard !keys.isEmpty else { return }
        if !soul.canChat {
            if soul.availableModels.isEmpty && !requestedDiscovery {
                requestedDiscovery = true
                soul.refreshModels(background: true)
            }
            return
        }
        guard let raw = try? JSONEncoder().encode(keys.compactMap { summaries[$0] }),
              let request = String(data: raw, encoding: .utf8), request.count <= 2000 else { return }
        let model = soul.model
        busy = true
        next = now.addingTimeInterval(90)
        for key in keys { tried[key] = summaries[key] }
        Task {
            defer { busy = false }
            guard let answer = await soul.editPublicGoals(request), soul.allowsEditing, soul.model == model else { return }
            let parsed = Self.parse(answer, count: keys.count)
            for (i, key) in keys.enumerated() {
                if let label = parsed[i], let original = summaries[key], work.goals.summaries[key] == original {
                    cache[key] = Entry(original: original, label: label, model: model)
                }
            }
            cache = cache.filter { work.goals.summaries[$0.key] == $0.value.original }
            work.useWording(cache.mapValues(\.label))
            try? PrivateFile.write(cache, to: cacheURL)
        }
    }
}

/// Check at most once in a while on the app's existing snapshot callback.
/// Only the time since local input is used. No event contents or foreground app names.
struct GentleReminder {
    private(set) var next = Date().addingTimeInterval(480)
    static func eligible(now: Date, last: Date?, idle: TimeInterval, hour: Int) -> Bool {
        guard (9..<22).contains(hour), idle.isFinite, (180...1200).contains(idle) else { return false }
        return last.map { now.timeIntervalSince($0) >= 8 * 3600 } ?? true
    }
    mutating func check(now: Date, last: Date?, idle: TimeInterval) -> Bool {
        guard now >= next else { return false }
        next = now.addingTimeInterval(.random(in: 120...240))
        return Self.eligible(now: now, last: last, idle: idle, hour: Calendar.current.component(.hour, from: now))
    }

    // This type deliberately cannot be encoded. The event, local display label and
    // jump target never enter the model request, even when a summary is available.
    struct Candidate: Equatable {
        let event: WorkEvent
        let conversation: String
        let label: String
        let isPerson: Bool
        let summary: PublicGoal?
    }
    struct Pick: Equatable {
        let candidate: Candidate
        let text: String
    }
    private struct Hint: Encodable {
        let i: Int
        let kind: String
        let days: Int
        let anchor: String
        let goal: PublicGoal?
    }
    private struct Choice: Decodable { let i: Int; let text: String }

    static func canReview(now: Date, lastAttempt: Date?) -> Bool {
        lastAttempt.map { now.timeIntervalSince($0) >= 4 * 3600 } ?? true
    }

    @MainActor static func input(_ items: [Candidate], now: Date, includeSummaries: Bool) -> String? {
        guard (1...6).contains(items.count) else { return nil }
        var hints: [Hint] = []
        for (i, item) in items.enumerated() {
            guard let at = TimeText.date(item.event.at), !item.event.isResult,
                  (86_400..<(7 * 86_400)).contains(now.timeIntervalSince(at)) else { return nil }
            let kind: String
            switch item.event.kind {
            case "approval", "permission", "authorization": kind = "等批准"
            case "decision": kind = "等决定"
            case "unread": kind = "回复未读"
            default: kind = "等回应"
            }
            let goal = includeSummaries ? item.summary.flatMap { value -> PublicGoal? in
                guard value.title.count <= 80, value.phase.count <= 64,
                      GoalEditor.clean(value.title + value.phase),
                      !PetNotebook.looksLikeKey(value.title + " " + value.phase) else { return nil }
                return value
            } : nil
            hints.append(Hint(i: i, kind: kind, days: Int(now.timeIntervalSince(at) / 86_400),
                              anchor: item.isPerson ? "对方称呼" : "任务简称", goal: goal))
        }
        guard let data = try? JSONEncoder().encode(hints), let json = String(data: data, encoding: .utf8),
              json.count <= 2000 else { return nil }
        return json
    }

    @MainActor static func pick(_ result: String, from items: [Candidate]) -> Pick? {
        guard result.utf8.count <= 512,
              let answer = try? JSONDecoder().decode(Choice.self, from: Data(result.utf8)),
              items.indices.contains(answer.i) else { return nil }
        let item = items[answer.i]
        let phrase = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phrase.filter({ $0 == "◇" }).count == 1, (4...18).contains(phrase.count),
              !item.label.contains("◇"), !item.label.isEmpty,
              phrase.range(of: #"[0-9%]|已完成|已通过|已批准|已验收|逾期|过期|截止|马上|立刻|紧急|最后期限|付款|密码|https|点击|执行命令"#, options: .regularExpression) == nil,
              phrase.range(of: #"^[\p{Han}◇，。！？、～…「」‘’ ]+$"#, options: .regularExpression) != nil
        else { return nil }
        if item.event.kind == "unread" && phrase.range(of:"批[准复]|签字|拍板|做决定|等你回|等你答",options:.regularExpression) != nil { return nil }
        let line = phrase.replacingOccurrences(of: "◇", with: item.label)
        guard line.count <= 22, GoalEditor.clean(line), !PetNotebook.looksLikeKey(line) else { return nil }
        return Pick(candidate: item, text: line)
    }
}
