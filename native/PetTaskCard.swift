import SwiftUI

// MARK: What the card and its preview are given

/// The few tasks worth a glance, with the counts shown above the pet.
struct TaskBrief: Equatable {
    struct Chat: Identifiable, Equatable {
        let id: String
        /// The short topic when there is one, otherwise the conversation's own title.
        let title: String
        let source: String
        /// Running or waiting for the user, nil otherwise.
        let lane: Lane?
    }

    struct Entry: Identifiable, Equatable {
        let id: String
        /// The work, or the request itself when no work is known for it.
        let title: String
        let project: String?
        /// A request, an unread result or running, in that order. Nil for work that rests.
        let lane: Lane?
        let stage: String
        /// What is asked or finished, in the words of the event.
        var note: String? = nil
        /// How many requests, or results when nothing is asked.
        var calls = 0
        /// Both are nil unless completed and total were really recorded.
        let fraction: Double?
        let ratio: String?
        /// The conversation that called first, then active ones, at most `chatLimit`.
        let chats: [Chat]
        let chatCount: Int

        var status: String {
            let name: String
            switch lane {
            case .attention: name = "待决定"
            case .answers: name = "待看"
            case .running: name = "进行中"
            case nil: return stage
            }
            return calls > 1 ? "\(name) \(calls)" : name
        }
        /// The one line that says what this is about.
        var summary: String? {
            if let note { return note }
            return lane == .running && !stage.isEmpty && stage != status ? stage : nil
        }
    }

    /// A request or a result, whether or not its work is known.
    private struct Call {
        let id: String
        let isResult: Bool
        let reason: String
        let at: String
        let chat: String?
        let items: [String]
    }

    static let entryLimit = 4
    static let chatLimit = 3
    /// Lines in the preview. The page lists every one.
    static let lineLimit = 12

    /// Results nobody has looked at yet.
    let unread: Int
    let attention: Int
    let running: Int
    let entries: [Entry]
    /// Entries that did not fit.
    let hidden: Int
    /// What the preview shows: the tasks of the page in the same order, one line each.
    let lines: [Line]
    /// What those lines leave out, nil when that is nothing.
    let rest: String?
    /// Every task of the page, those without a line here too. The number on the desk object.
    let taskCount: Int

    @MainActor
    init(tasks: [AgentTask], work: WorkStore, inbox: AnswerInbox, resolutions: ManualResolutionStore, now: Date = Date()) {
        let overview = Overview(tasks: tasks, work: work, inbox: inbox, resolutions: resolutions)
        unread = overview.count(.answers)
        attention = overview.count(.attention)
        running = overview.count(.running)

        func call(_ event: WorkEvent) -> Call {
            Call(id: event.id, isResult: event.isResult, reason: event.reason, at: event.at,
                 chat: event.conversation, items: work.items(of: event).map(\.id))
        }
        var calls = (overview.requests + overview.results).map(call)
        for task in overview.items(.attention) {
            let asked = work.requests(in: task.id).filter { event in !calls.contains { $0.id == event.id } }
            // A conversation can wait without saying what for. Its work is not guessed.
            calls += asked.isEmpty && work.requests(in: task.id).isEmpty
                ? [Call(id: "chat:" + task.id, isResult: false, reason: task.reason ?? "在等你处理", at: task.updatedAt,
                        chat: task.id, items: [])]
                : asked.map(call)
        }
        // Requests before results, the newest of each first.
        calls.sort { ($0.isResult ? 1 : 0, $1.at, $0.id) < ($1.isResult ? 1 : 0, $0.at, $1.id) }
        let byWork = Dictionary(calls.flatMap { call in call.items.map { ($0, [call]) } }, uniquingKeysWith: +)

        let live = Dictionary(tasks.map { (WorkLink.canonical($0.id), $0) }) { first, _ in first }
        func chat(_ id: String, _ link: WorkLink?) -> Chat? {
            let task = live[WorkLink.canonical(id)]
            guard let source = task?.source ?? link?.source else { return nil }
            let lane: Lane? = task.flatMap {
                $0.lane == .running || ($0.lane == .attention && $0.needsUser && !resolutions.isResolved(id: $0.id))
                    ? $0.lane : nil
            }
            return Chat(id: id, title: link?.name(task) ?? task?.displayTitle ?? "未命名对话", source: source, lane: lane)
        }
        func rank(_ lane: Lane?) -> Int {
            switch lane {
            case .attention: return 0
            case .answers: return 1
            case .running: return 2
            case nil: return 3
            }
        }
        var found: [(entry: Entry, at: String)] = work.items.compactMap { item in
            guard !work.goals.registered || work.goals.groups[item.id] != nil else { return nil }
            let own = byWork[item.id] ?? [], first = own.first
            let lane: Lane? = first.map { $0.isResult ? .answers : .attention } ?? (item.state == .running ? .running : nil)
            guard lane != nil || item.isOpen(now: now) || (item.state == .open && work.goals.groups[item.id] != nil) else { return nil }
            let chats = work.conversations(of: item).compactMap { chat($0.id, $0) }
            let caller = first?.chat.map(WorkLink.canonical)
            func order(_ chat: Chat) -> Int { WorkLink.canonical(chat.id) == caller ? 0 : (chat.lane != nil ? 1 : 2) }
            let ordered = (0...2).flatMap { place in chats.filter { order($0) == place } }
            return (Entry(id: item.id, title: item.title, project: item.project, lane: lane, stage: item.stage,
                          note: first?.reason, calls: own.filter { $0.isResult == first?.isResult }.count,
                          fraction: item.fraction, ratio: item.ratio,
                          chats: Array(ordered.prefix(first == nil ? Self.chatLimit : 1)), chatCount: chats.count),
                    item.updatedAt ?? "")
        }
        for call in calls where call.items.isEmpty {
            let source = call.chat.flatMap { chat($0, nil) }
            found.append((Entry(id: "call:" + call.id, title: call.reason, project: nil, lane: call.isResult ? .answers : .attention,
                                stage: "", calls: 1, fraction: nil, ratio: nil,
                                chats: source.map { [$0] } ?? [], chatCount: source == nil ? 0 : 1), call.at))
        }
        found.sort { (rank($0.entry.lane), $1.at, $0.entry.id) < (rank($1.entry.lane), $0.at, $1.entry.id) }
        entries = found.prefix(Self.entryLimit).map(\.entry)
        hidden = found.count - entries.count

        let shortlist = Shortlist(work: work, now: now) { event in
            event.conversation.map { resolutions.isResolved(id: $0) } ?? false
        }
        let shown = Array(shortlist.current.prefix(Self.lineLimit)), listed = Set(shown.map(\.id))
        let missed = calls.filter { call in call.items.allSatisfy { !listed.contains($0) } }
        lines = shown
        taskCount = shortlist.current.count
        rest = Self.restText(tasks: taskCount - shown.count,
                             attention: missed.filter { !$0.isResult }.count, answers: missed.filter(\.isResult).count)
    }

    /// Nothing that waits for the user is left out without a word.
    static func restText(tasks: Int = 0, attention: Int, answers: Int) -> String? {
        let parts = [(tasks, "个任务"), (attention, "个待决定"), (answers, "个待看")].filter { $0.0 > 0 }
        return parts.isEmpty ? nil : "另有 " + parts.map { "\($0.0) \($0.1)" }.joined(separator: "，")
    }
}

// MARK: One line per task, for the page and the preview alike

extension TaskBrief {
    /// A task as the lists show it: its name, and one place for how far it is.
    struct Line: Identifiable, Equatable {
        let item: WorkItem
        /// A request or an unread result that waits for the user, nil when neither does.
        var call: Lane? = nil
        var phase: String? = nil

        /// Change the label only. Membership and alerts still use the original status.
        func displaying(_ detail: DispatchDetail?) -> Self {
            guard let number = item.number, item.id == "dispatch:" + number,
                  !isOver, count == nil, Self.short(item.stage) == "在办",
                  let phase = detail?.phase else { return self }
            var line = self
            line.phase = phase
            return line
        }

        var id: String { item.id }
        var isOver: Bool { item.state == .done || item.state == .stopped }

        /// Only numbers that were really recorded make a bar. Work that is over needs none.
        var count: (completed: Int, total: Int)? {
            guard !isOver, item.fraction != nil, let completed = item.completed, let total = item.total else { return nil }
            return (completed, total)
        }

        /// The figures of the count, or else a short stage. Never a percentage.
        var progress: String {
            if let count { return "\(count.completed)/\(count.total)" }
            return asked ?? phase ?? Self.short(item.stage) ?? state
        }

        /// For a screen reader, which cannot see the color behind the line.
        var spoken: String {
            let call = count == nil ? nil : asked
            return [item.title, call, progress].compactMap { $0 }.joined(separator: "，")
        }

        private var asked: String? {
            switch call {
            case .attention: return "待决定"
            case .answers: return "待看"
            case .running, nil: return nil
            }
        }

        /// Stands in for a stage nobody recorded.
        private var state: String {
            switch item.state {
            case .running: return "进行中"
            case .open: return "未完"
            case .done: return "已完成"
            case .stopped: return "已停"
            }
        }

        /// The first clause of a stage, at most eight wide characters, so that the name keeps its room.
        /// A percentage written into a report has no count behind it here and is passed over.
        static func short(_ stage: String) -> String? {
            let clauses = stage.split { "，。；（）()\n".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }
            guard let clause = clauses.first(where: { !$0.isEmpty && !$0.contains("%") && !$0.contains("％") }) else { return nil }
            var width = 0
            let kept = clause.prefix { character in
                width += character.unicodeScalars.first!.value < 0x2E80 ? 1 : 2
                return width <= 16
            }
            return kept.count == clause.count ? clause : String(kept.dropLast()) + "…"
        }
    }

    /// Decides which work gets a line. The page and the preview both ask here, so they never disagree.
    struct Shortlist {
        /// Registered work in hand, then other work that asks something or has delivered something.
        /// In both parts, what waits for the user comes first. No id comes twice, so this counts tasks.
        let current: [Line]
        /// Waits for the user without being in hand: over, paused, not taken yet, or no more than a folder or an old report.
        let calling: [Line]
        /// Requests and results without a line in `current`.
        let missed: [WorkEvent]

        @MainActor
        init(work: WorkStore, now: Date = Date(), isHandled: (WorkEvent) -> Bool = { _ in false }) {
            let waiting = work.pending.filter { $0.isResult || !isHandled($0) }
                .map { (event: $0, items: work.items(of: $0).map(\.id)) }
            var calls: [String: Lane] = [:]
            for (event, items) in waiting {
                for id in items where calls[id] != .attention { calls[id] = event.isResult ? .answers : .attention }
            }
            let results = work.events.filter(\.isResult)

            /// Part of it was counted as finished, or a result came in. Corrected links count.
            func hasDelivered(_ item: WorkItem) -> Bool {
                if let fraction = item.fraction, fraction > 0 { return true }
                let chats = Set(work.conversations(of: item).map { WorkLink.canonical($0.id) })
                return results.contains { event in
                    let isNamed = !Set(item.names).isDisjoint(with: event.works)
                    let isLinked = event.conversation.map { chats.contains(WorkLink.canonical($0)) } ?? false
                    return (isNamed || isLinked) && work.items(of: event).contains { $0.id == item.id }
                }
            }
            func isInHand(_ line: Line) -> Bool {
                let item = line.item
                if line.isOver { return false }
                if work.goals.registered { return work.goals.groups[item.id] != nil }
                if item.id.hasPrefix("dispatch:") {
                    // The dispatch list says "open" of work in hand too, just as of what is paused or not taken yet.
                    return item.state == .running || Line.short(item.stage) == "在办"
                }
                // A folder is only where work lies, and an old report is no work in hand.
                if item.title == item.project || item.title.hasPrefix("/") || item.title.hasPrefix("~/") { return false }
                if line.call == .attention { return true }
                guard let touched = TimeText.date(item.updatedAt), now.timeIntervalSince(touched) < 3 * 86_400 else { return false }
                return hasDelivered(item)
            }
            func rank(_ line: Line) -> Int {
                let part = line.item.id.hasPrefix("dispatch:") || work.goals.groups[line.id] != nil ? 0 : 3
                return part + (line.call == .attention ? 0 : (line.call == .answers ? 1 : 2))
            }

            let lines = work.items.filter { !work.goals.registered || work.goals.groups[$0.id] != nil }
                .map { Line(item: $0, call: calls[$0.id]) }.sorted {
                (rank($0), $1.item.updatedAt ?? "", $0.id) < (rank($1), $0.item.updatedAt ?? "", $1.id)
            }
            // Records with the same id are one task. Only one in hand takes the id, so history never pushes it out.
            var listed: Set<String> = []
            current = lines.filter { isInHand($0) && listed.insert($0.id).inserted }
            calling = lines.filter { $0.call != nil && !listed.contains($0.id) }
            missed = waiting.filter { entry in entry.items.allSatisfy { !listed.contains($0) } }.map { $0.event }
        }
    }
}

/// Keeps the card's size, name and action, whatever the card looks like.
struct TaskCardEntry: View {
    @ObservedObject var store: TaskStore
    @ObservedObject var work: WorkStore
    @ObservedObject var inbox: AnswerInbox
    @ObservedObject var resolutions: ManualResolutionStore
    @ObservedObject var look: PetLook
    @ObservedObject var entrance: PetEntrance
    let onPress: () -> Void

    var body: some View {
        let brief = TaskBrief(tasks: store.tasks, work: work, inbox: inbox, resolutions: resolutions)
        let isSelected = entrance.state.selected == .card
        TaskCard(theme: look.panelTheme, brief: brief, isSelected: isSelected, isHovered: entrance.isCardHovered)
            .frame(width: PetPlacement.cardSize.width, height: PetPlacement.cardSize.height)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("当前任务 \(brief.taskCount) 个，待看 \(brief.unread)，需要处理 \(brief.attention)")
            .accessibilityValue(isSelected ? "已展开" : "已收起")
            .accessibilityHint(brief.entries.first.map { "\($0.status)，\($0.title)" + ($0.note.map { "，\($0)" } ?? "") } ?? "")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, onPress)
    }
}

// MARK: Desk object and quick view

struct TaskCard: View {
    let theme: PanelTheme
    let brief: TaskBrief
    let isSelected: Bool
    let isHovered: Bool

    var body: some View {
        DeskToken(theme: theme, count: brief.taskCount, hovering: isHovered, pinned: isSelected)
    }
}

struct TaskPreview: View {
    @StateObject private var summary = DispatchSummary.shared
    let theme: PanelTheme
    let brief: TaskBrief

    var body: some View {
        let palette = theme.stationery
        InkLeaf(theme: theme) {
            VStack(alignment: .leading, spacing: 0) {
                if brief.lines.isEmpty {
                    HStack(spacing: 9) {
                        DeskSymbol(kind: .checklist, selected: false)
                        PanelText("没有在办的任务")
                    }.padding(.vertical, 8)
                }
                ForEach(brief.lines) { line in
                    if line.id != brief.lines.first?.id {
                        Rectangle().fill(palette.colors.ink.opacity(0.13)).frame(height: 0.65)
                    }
                    // The color behind a line may reach into the margin; the names stay where the text begins.
                    Row(line: line.displaying(summary.detail(line.item.number))).padding(.horizontal, -8)
                }
                if let rest = brief.rest {
                    PanelText(rest).foregroundStyle(palette.colors.muted).padding(.vertical, 6)
                }
            }
            .environment(\.panelTheme, palette)
            .environment(\.deskReading, true)
        }
        .frame(width: 304)
        .onAppear { summary.refresh() }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The name of a task and one place for its progress, drawn the same here and on the page.
    struct Row: View {
        @Environment(\.panelTheme) private var theme
        let line: TaskBrief.Line

        var body: some View {
            ViewThatFits(in: .horizontal) {
                if let count = line.count {
                    HStack(spacing: 8) {
                        PanelText(line.item.title, bold: true, limit: 1)
                            .fixedSize()
                        Spacer(minLength: 0)
                        PanelText(line.progress, limit: 1)
                            .foregroundStyle(theme.colors.muted)
                            .fixedSize()
                            .frame(minWidth: 38, alignment: .trailing)
                        DeskMeter(completed: count.completed, total: count.total)
                    }
                }
                HStack(spacing: 8) {
                    PanelText(line.item.title, bold: true, limit: 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let count = line.count {
                        DeskMeter(completed: count.completed, total: count.total)
                    } else {
                        PanelText(line.progress, limit: 1)
                            .foregroundStyle(line.call == nil ? theme.colors.muted : theme.colors.ink)
                            .fixedSize()
                    }
                }
            }
            .foregroundStyle(theme.colors.ink)
            .padding(.horizontal, 8).padding(.vertical, 8)
            .background(line.call.map { theme.color($0).opacity(0.4) } ?? .clear,
                        in: PanelBox(theme.style, .control, themeID: theme.id))
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.spoken)
        }
    }
}
