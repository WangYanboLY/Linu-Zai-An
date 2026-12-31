import AppKit
import SwiftUI

/// The work page: the tasks in hand, one line each with the name and how far it is. Everything else opens on demand.
struct WorkPage: View {
    @Environment(\.panelTheme) private var theme
    @ObservedObject var work: WorkStore
    @ObservedObject var library: ConversationLibrary
    let tasks: [AgentTask]
    /// The item a notification or a conversation asked for.
    @Binding var focus: String?
    /// Leaves for the conversation's own app or page.
    let onOpen: (WorkLink) -> Void
    /// Shows the conversation inside the panel, with the way back to this item.
    let onLocate: (WorkLink, WorkItem, String?) -> Void
    var returnStep: String? = nil
    /// Opens the conversation an event came from, nil when it has no address.
    let source: (WorkEvent) -> (() -> Void)?
    let onFinish: (WorkEvent) -> Void
    /// Requests the user has dealt with together with their conversation.
    let isHandled: (WorkEvent) -> Bool
    let empty: AnyView
    var phase: Binding<AssistantPhase?> = .constant(nil)
    var routeVersion = 0
    @ObservedObject private var local = AssistantLocal.shared

    /// What stays closed below the list. One opens at a time.
    private enum Fold { case others, history, quota }

    @State private var opened: Set<String> = []
    @State private var destinationStep: WorkStepAnchor?
    @StateObject private var summary = DispatchSummary.shared
    @State private var showMissed = false
    @State private var fold: Fold?
    @State private var expandedTopics = Set<String>()

    var body: some View {
        let shelf = WorkShelf(work: work, isHandled: isHandled)
        let selected = phase.wrappedValue
        let shown = shelf.selection(selected)
        let personal = local.visible(selected, now: Date())
        VStack(spacing: 0) {
            if selected != nil || summary.canOpen || !shelf.missed.isEmpty {
                header(shelf).padding(.horizontal, 15).padding(.top, 8)
            }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        if fold == .quota && summary.available { DispatchStrip(rows: summary.rows) }
                        if selected == nil && showMissed { missed(shelf) }
                        if let selected, selected == .action || selected == .results {
                            ForEach(shelf.loose.filter { $0.isResult == (selected == .results) }) { event in
                                RequestCard(event: event, title: title(of: event), onOpen: source(event)) { onFinish(event) }
                            }
                        }
                        if !personal.isEmpty {
                            if selected == nil { PanelText("我的待办", bold: true).foregroundStyle(theme.colors.ink) }
                            reminders(personal)
                        }
                        if !shown.isEmpty {
                            ForEach(WorkTopic.sections(shown.map { $0.displaying(summary.detail($0.item.number)) })) { section in
                                let isExpanded = expandedTopics.contains(section.id)
                                TopicDeck(group: section, expanded: isExpanded) {
                                    if isExpanded { expandedTopics.remove(section.id) } else { expandedTopics.insert(section.id) }
                                }
                                if isExpanded { list(section.lines, showsCalls: selected == .results || selected == .action) }
                            }
                        } else if personal.isEmpty && selected == nil && shelf.calling.isEmpty && shelf.loose.isEmpty {
                            if shelf.groups.isEmpty && shelf.history.isEmpty { empty }
                            else { noMatch("暂无在办任务") }
                        } else if let selected, personal.isEmpty,
                                  !shelf.loose.contains(where: { $0.isResult ? selected == .results : selected == .action }) {
                            noMatch("暂无相关事项")
                        }
                        if selected == nil { folds(shelf) }
                        if let error = local.error { PanelText(error).foregroundStyle(theme.colors.muted) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12).padding(.trailing, 14).padding(.top, 8).padding(.bottom, 12)
                    .id("work-top")
                }
                .scrollIndicators(.never)
                .onAppear { summary.refresh(); reveal(focus, shelf, scroll) }
                .onChange(of: focus) { reveal($0, shelf, scroll) }
                .onChange(of: selected) { _ in
                    if focus == nil { expandedTopics.removeAll(); scroll.scrollTo("work-top", anchor: .top) }
                }
                .onChange(of: routeVersion) { _ in
                    if focus == nil { expandedTopics.removeAll(); scroll.scrollTo("work-top", anchor: .top) }
                }
            }
        }
    }

    private func noMatch(_ title: String) -> some View {
        Text(title).font(.system(size: 14)).foregroundStyle(theme.colors.muted)
            .frame(maxWidth: .infinity).padding(.vertical, 28)
    }

    private func reminders(_ rows: [PersonalReminder]) -> some View {
        VStack(spacing: 0) {
            ForEach(rows) { r in
                if r.id != rows.first?.id { PanelRule(faint: true) }
                Button { local.toggle(r.id) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: r.done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(theme.mark).font(.system(size: 16))
                        PanelText(r.title, bold: true, limit: 2).strikethrough(r.done)
                        Spacer(minLength: 0)
                        if let due = r.due {
                            Text(due, format: .dateTime.month(.defaultDigits).day().hour().minute())
                                .monospacedDigit().font(.system(size: 13)).fixedSize()
                                .padding(.horizontal, 5).padding(.vertical, 3)
                                .background(!r.done && due <= Date() ? theme.colors.attention.opacity(0.38) : .clear,
                                            in: RoundedRectangle(cornerRadius: 4))
                        }
                    }.padding(.horizontal, 11).padding(.vertical, 10).contentShape(Rectangle())
                        .foregroundStyle(theme.colors.ink)
                }.buttonStyle(.plain).help(r.done ? "恢复待办" : "完成待办")
            }
        }.padding(3).panelFrame(theme.colors.card)
    }

    private func reveal(_ id: String?, _ shelf: WorkShelf, _ scroll: ScrollViewProxy) {
        guard let id else { return }
        // A notification may still use a name the item had before.
        guard let id = work.item(id)?.id else { focus = nil; return }
        let anchor = returnStep.flatMap { step -> WorkStepAnchor? in
            guard let group = work.goals.groups[id], group.steps.contains(where: { $0.stepID == step }) else { return nil }
            return WorkStepAnchor(goal: group.taskID, step: step)
        }
        if let line = shelf.current.first(where: { $0.id == id }) { expandedTopics.insert(line.topic.id) }
        destinationStep = anchor
        opened.insert(id)
        if shelf.calling.contains(where: { $0.id == id }) { showMissed = true }
        if shelf.others.contains(where: { $0.id == id }) { fold = .others }
        if shelf.history.contains(where: { $0.id == id }) { fold = .history }
        DispatchQueue.main.async {
            if let anchor { scroll.scrollTo(anchor, anchor: .top) }
            else { scroll.scrollTo(id, anchor: UnitPoint(x: 0, y: 0.045)) }
            focus = nil
        }
    }

    // MARK: Around the list

    private func header(_ shelf: WorkShelf) -> some View {
        let requests = shelf.missed.filter { !$0.isResult }.count
        let results = shelf.missed.count - requests
        return HStack(spacing: 9) {
            if let selected = phase.wrappedValue {
                Button { phase.wrappedValue = nil } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                        PanelText(selected.rawValue, bold: true, limit: 1)
                    }.foregroundStyle(theme.colors.ink).frame(height: 24)
                }.buttonStyle(.plain)
            }
            if phase.wrappedValue == nil && requests + results > 0 {
                let text = requests > 0 && results > 0 ? "\(requests + results) 项" : (requests > 0 ? "\(requests) 项待处理" : "\(results) 项待看")
                toggle("另有 " + text, isOpen: showMissed) { showMissed.toggle() }
                    .padding(.horizontal, 6)
                    .background(theme.color(requests > 0 ? .attention : .answers).opacity(0.35),
                                in: PanelBox(theme.style, .control, themeID: theme.id))
            }
            Spacer(minLength: 0)
            if summary.canOpen {
                if summary.available {
                    progressPage
                        .contextMenu {
                            Button(fold == .quota ? "收起余量" : "查看余量") { toggleQuota() }
                        }
                        .accessibilityAction(named: Text(fold == .quota ? "收起余量" : "查看余量")) { toggleQuota() }
                } else { progressPage }
            }
        }
    }

    private func toggleQuota() {
        fold = fold == .quota ? nil : .quota
    }

    private var progressPage: some View {
        Button { summary.openMonitor() } label: {
            HStack(spacing: 4) {
                PanelText("任务进度表", limit: 1)
                PanelIcon(.open)
            }
            .foregroundStyle(theme.colors.muted)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(DeskLinkStyle())
        .fixedSize()
        .help("打开任务进度表")
        .accessibilityLabel("打开任务进度表")
    }

    /// Requests and results that belong to no work, then work that waits for the user without being in hand.
    @ViewBuilder
    private func missed(_ shelf: WorkShelf) -> some View {
        ForEach(shelf.loose) { event in
            RequestCard(event: event, title: title(of: event), onOpen: source(event)) { onFinish(event) }
        }
        if !shelf.calling.isEmpty { list(shelf.calling, showsCalls: true) }
    }

    @ViewBuilder
    private func folds(_ shelf: WorkShelf) -> some View {
        HStack(spacing: 16) {
            if !shelf.others.isEmpty { toggle("其他未完 \(shelf.others.count)", .others) }
            if !shelf.history.isEmpty { toggle("历史 \(shelf.history.count)", .history) }
            if summary.available && !summary.canOpen { toggle("余量", .quota) }
        }
        switch fold {
        case .others:
            if !shelf.others.isEmpty { list(shelf.others) }
        case .history:
            if !shelf.history.isEmpty { list(shelf.shownHistory(with: opened).map { TaskBrief.Line(item: $0) }) }
        case .quota, nil:
            EmptyView()
        }
    }

    private func toggle(_ title: String, _ part: Fold) -> some View {
        toggle(title, isOpen: fold == part) { fold = fold == part ? nil : part }
    }

    private func toggle(_ title: String, isOpen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                PanelIcon(isOpen ? .down : .right).frame(width: 12, height: 12)
                PanelText(title, limit: 1)
            }
            .foregroundStyle(theme.colors.muted)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityValue(isOpen ? "已展开" : "已折叠")
    }

    // MARK: The list

    private func title(of event: WorkEvent) -> String {
        event.conversation.map(WorkLink.canonical).flatMap { id in
            tasks.first { WorkLink.canonical($0.id) == id }?.displayTitle
                ?? library.conversations.first { WorkLink.canonical($0.id) == id }?.title
        } ?? "未归属对话"
    }

    private func list(_ lines: [TaskBrief.Line], showsCalls: Bool = false) -> some View {
        VStack(spacing: 0) {
            ForEach(lines) { line in
                VStack(spacing: 0) {
                    if line.id != lines.first?.id { PanelRule(faint: true) }
                    card(line, showsCalls: showsCalls)
                }
                .id(line.id)
            }
        }
        .padding(4)
        .panelFrame(theme.colors.card, lifted: true)
    }

    private func card(_ line: TaskBrief.Line, showsCalls: Bool) -> some View {
        let item = line.item, isOpen = opened.contains(item.id)
        let detail = summary.detail(item.number)
        return WorkCard(line: line.displaying(detail), detail: detail, conversations: work.conversations(of: item),
                        pending: isOpen || line.call != nil ? work.pending(for: item).filter { $0.isResult || !isHandled($0) } : [], tasks: tasks,
                        library: library, isOpen: isOpen, showsCalls: showsCalls,
                        onToggle: { if opened.remove(item.id) == nil { opened.insert(item.id) } },
                        onOpen: onOpen, onLocate: { onLocate($0, item, $1) }, source: source, onFinish: onFinish,
                        group: work.goals.details(item.id), goalLinks: work.goals,
                        returnStep: destinationStep?.goal == work.goals.groups[item.id]?.taskID ? destinationStep?.step : nil)
    }
}

/// Sorts all work for the page: the tasks it lists, what waits for the user without a line, what else is unfinished, history.
struct WorkShelf {
    struct Group: Identifiable {
        let project: String
        var items: [WorkItem]
        var id: String { project }
    }

    /// The tasks in hand, the same ones in the same order as in the preview.
    let current: [TaskBrief.Line]
    /// Waits for the user without being in hand, such as work that is over or paused.
    let calling: [TaskBrief.Line]
    /// Requests and results without a line in `current`.
    let missed: [WorkEvent]
    /// Unfinished, but not in hand or with nothing delivered yet.
    let others: [TaskBrief.Line]
    let history: [WorkItem]
    /// Requests nobody has assigned to work, then results whose work is no longer listed.
    let loose: [WorkEvent]
    /// Everything but history. What waits comes first, then what runs.
    private let active: [WorkItem]

    @MainActor
    init(work: WorkStore, now: Date = Date(), isHandled: (WorkEvent) -> Bool = { _ in false }) {
        let pending = work.pending.filter { $0.isResult || !isHandled($0) }
        let waiting = Set(pending.flatMap { work.items(of: $0).map(\.id) })
        func rank(_ item: WorkItem) -> Int { waiting.contains(item.id) ? 0 : (item.state == .running ? 1 : 2) }
        func isCurrent(_ item: WorkItem) -> Bool {
            if rank(item) < 2 { return true }
            if work.goals.groups[item.id] != nil { return item.state == .open }
            return item.isOpen(now: now)
        }
        let visible = work.items.filter { !work.goals.registered || work.goals.groups[$0.id] != nil }
        let sorted = visible.sorted {
            (rank($0), $1.updatedAt ?? "", $0.id) < (rank($1), $0.updatedAt ?? "", $1.id)
        }
        let active = sorted.filter { isCurrent($0) }
        self.active = active
        history = sorted.filter { !isCurrent($0) }.sorted { ($0.updatedAt ?? "") > ($1.updatedAt ?? "") }
        let ids = Set(visible.map(\.id))
        let unassigned = pending.filter { event in
            (event.isResult || !isHandled(event)) && !work.items(of: event).contains { ids.contains($0.id) }
        }
        loose = unassigned.filter { !$0.isResult } + unassigned.filter(\.isResult)

        let shortlist = TaskBrief.Shortlist(work: work, now: now, isHandled: isHandled)
        let listed = Set((shortlist.current + shortlist.calling).map(\.id))
        current = shortlist.current
        currentIDs = Set(shortlist.current.map(\.id))
        resultIDs = Set(pending.filter(\.isResult).flatMap { work.items(of: $0).map(\.id) })
        calling = shortlist.calling
        missed = shortlist.missed
        others = active.filter { !listed.contains($0.id) }.map { TaskBrief.Line(item: $0) }
    }

    /// Filters are views onto this shelf. Never infer progress from a chat ending.
    func selection(_ phase: AssistantPhase?) -> [TaskBrief.Line] {
        guard let phase else { return current }
        if phase == .risk || phase == .personal { return [] }
        let lines = current + calling + others
        if phase == .results { return lines.filter { resultIDs.contains($0.id) } }
        if phase == .action { return lines.filter { $0.call == .attention } }
        let pool = (phase == .done || phase == .paused)
            ? lines + history.map { TaskBrief.Line(item: $0) } : lines
        return pool.filter { line in
            let item = line.item
            if phase == .running && line.call == .attention { return false }
            let state = AssistantPhase.classify(state: item.state, stage: TaskBrief.Line.short(item.stage) ?? item.stage, needsUser: false)
            if phase == .running && item.state == .open {
                return state == .running && (item.stage == "在办" || currentIDs.contains(item.id))
            }
            return state == phase
        }
    }
    private let resultIDs: Set<String>
    private let currentIDs: Set<String>

    /// Everything but history, by project. The page only asks whether there is any.
    var groups: [Group] {
        var groups: [Group] = []
        for item in active {
            let project = item.project ?? "未分项目"
            if let index = groups.firstIndex(where: { $0.project == project }) {
                groups[index].items.append(item)
            } else {
                groups.append(Group(project: project, items: [item]))
            }
        }
        return groups
    }

    /// The newest history, and whatever was opened even when it is older.
    func shownHistory(with opened: Set<String>) -> [WorkItem] {
        history.prefix(60) + history.dropFirst(60).filter { opened.contains($0.id) }
    }
}

/// One request or result, with a box to tick it off.
struct RequestCard: View {
    @Environment(\.panelTheme) private var theme
    let event: WorkEvent
    var source: String? = nil
    let title: String
    /// The work it belongs to, each with its own way in.
    var works: [WorkItem] = []
    var onWork: (String) -> Void = { _ in }
    let onOpen: (() -> Void)?
    let onTick: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                PanelCheckbox(isOn: false, label: event.isResult ? "标为已看" : "标为已处理", action: onTick)
                Button { onOpen?() } label: {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                PanelText(title, bold: true, limit: 2).frame(maxWidth: .infinity, alignment: .leading)
                                if let source { PanelText(source).foregroundStyle(theme.colors.muted).fixedSize() }
                            }
                            .padding(.top, 3)
                            PanelText(event.reason, limit: 3)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if onOpen != nil { PanelIcon(.open).foregroundStyle(theme.colors.muted).padding(.top, 6) }
                    }
                    .foregroundStyle(theme.colors.ink)
                    .contentShape(Rectangle())
                }
                .buttonStyle(DeskLinkStyle())
                .disabled(onOpen == nil)
            }
            ForEach(works) { WorkRow(item: $0, onWork: onWork).padding(.leading, 26) }
        }
        .padding(10)
        .panelFrame(theme.colors.card, lifted: true)
    }
}

/// Leads from a conversation or a request to one piece of its work, inside the panel.
struct WorkRow: View {
    @Environment(\.panelTheme) private var theme
    let item: WorkItem
    let onWork: (String) -> Void

    var body: some View {
        Button { onWork(item.id) } label: {
            HStack(spacing: 6) {
                PanelIcon(.right).frame(width: 12, height: 14)
                PanelText(item.title, limit: 1)
                Spacer(minLength: 0)
                if let ratio = item.ratio { PanelText(ratio).fixedSize() }
            }
            .foregroundStyle(theme.colors.muted)
            .frame(height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("任务 \(item.title)")
    }
}

/// One task of the list. The line is only a name and its progress; opening it shows what is asked,
/// the steps and the conversations behind them.
private struct WorkCard: View {
    @Environment(\.panelTheme) private var theme
    let line: TaskBrief.Line
    let detail: DispatchDetail?
    let conversations: [WorkLink]
    let pending: [WorkEvent]
    let tasks: [AgentTask]
    let library: ConversationLibrary
    let isOpen: Bool
    /// Shows what is asked or finished without opening the rest.
    let showsCalls: Bool
    let onToggle: () -> Void
    let onOpen: (WorkLink) -> Void
    let onLocate: (WorkLink, String?) -> Void
    let source: (WorkEvent) -> (() -> Void)?
    let onFinish: (WorkEvent) -> Void
    let group: GoalGroup?
    let goalLinks: WorkGoals
    let returnStep: String?

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) { TaskPreview.Row(line: line) }
                .buttonStyle(DeskLinkStyle())
                .background(theme.colors.ink.opacity(isHovered ? 0.06 : 0), in: PanelBox(theme.style, .control, themeID: theme.id))
                .onHover { isHovered = $0 }
                .help(hint)
                .accessibilityLabel(line.spoken)
                .accessibilityValue(isOpen ? "已展开" : "已折叠")
            if isOpen || (showsCalls && !pending.isEmpty) {
                VStack(alignment: .leading, spacing: 8) {
                    if isOpen && group == nil && !facts.isEmpty { PanelText(facts, limit: 3).foregroundStyle(theme.colors.muted) }
                    ForEach(pending) { call($0) }
                    if isOpen { details }
                }
                .padding(.horizontal, 6).padding(.top, 3).padding(.bottom, 8)
            }
        }
    }

    /// Everything the line leaves out, for a pointer that rests on it.
    private var hint: String {
        let words = [line.item.number, line.item.title, line.count == nil ? line.phase : line.progress, line.item.stage].compactMap { $0 } + pending.map(\.reason)
        return words.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The whole stage, the project, who does it and how long it has taken.
    private var facts: String {
        let stage = line.phase ?? (line.item.stage == line.progress ? nil : line.item.stage)
        return [line.count == nil ? nil : line.progress, stage == line.progress ? nil : stage, line.item.project, detail?.assignee, detail?.elapsed, detail?.remaining]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func call(_ event: WorkEvent) -> some View {
        HStack(alignment: .top, spacing: 8) {
            PanelCheckbox(isOn: false, label: event.isResult ? "标为已看" : "标为已处理") { onFinish(event) }
            let open = source(event)
            Button { open?() } label: {
                HStack(alignment: .top, spacing: 8) {
                    PanelText(event.reason, limit: 3).padding(.top, 3).frame(maxWidth: .infinity, alignment: .leading)
                    if open != nil { PanelIcon(.open).padding(.top, 6) }
                }
                .foregroundStyle(theme.colors.laneInk)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(open == nil)
        }
        .padding(6)
        .background(theme.color(event.isResult ? .answers : .attention).opacity(0.26),
                    in: PanelBox(theme.style, .control, themeID: theme.id))
    }

    @ViewBuilder
    private var details: some View {
        if let group {
            GoalDetails(group: group, returnStep: returnStep) { id, stepID in
                guard let link = conversation(id) else { return nil }
                return AnyView(conversationRow(link, stepID: stepID))
            }
            .font(.system(size: 13))
            .foregroundStyle(theme.colors.ink)
            let assigned = Set(group.steps.flatMap(\.conversationIDs).compactMap { conversation($0) }.map { WorkLink.canonical($0.id) })
            ForEach(conversations.filter { !assigned.contains(WorkLink.canonical($0.id)) }) { conversationRow($0) }
        } else {
            ForEach(conversations) { conversationRow($0) }
        }
    }

    private func conversation(_ id: String) -> WorkLink? {
        let key = WorkLink.canonical(goalLinks.link(id)?.id ?? id)
        return conversations.first { WorkLink.canonical($0.id) == key }
    }

    @ViewBuilder
    private func conversationRow(_ conversation: WorkLink, stepID: String? = nil) -> some View {
        let task = tasks.first { WorkLink.canonical($0.id) == WorkLink.canonical(conversation.id) }
        let known = library.conversations.first { $0.id == conversation.id }
        HStack(spacing: 8) {
            Button { onOpen(conversation) } label: {
                HStack(spacing: 8) {
                    PanelText(SourceStyle.label(conversation.source, id: conversation.id), limit: 1)
                        .frame(width: 83, alignment: .leading)
                        .foregroundStyle(theme.colors.muted).fixedSize()
                    PanelText(conversation.name(task, else: known?.title), limit: 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let status = Self.status(task) { PanelText(status).foregroundStyle(theme.colors.muted).fixedSize() }
                    if (task?.destination ?? known?.destination ?? conversation.destination) != nil {
                        PanelIcon(.open).foregroundStyle(theme.colors.muted)
                    }
                }
                .foregroundStyle(theme.colors.ink)
                .contentShape(Rectangle())
            }
            .buttonStyle(DeskLinkStyle())
            .disabled((task?.destination ?? known?.destination ?? conversation.destination) == nil)
            Button {
                onLocate(WorkLink(id: conversation.id, source: conversation.source,
                                  title: conversation.name(task, else: known?.title), url: conversation.url), stepID)
            } label: {
                DeskSymbol(kind: .conversation, selected: false).frame(width: 26, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("在面板里看")
            .accessibilityLabel("在面板里看这条对话")
        }
        .frame(minHeight: 24)
    }

    private static func status(_ task: AgentTask?) -> String? {
        switch task?.normalizedStatus {
        case "working": return "进行中"
        case "waiting": return "在等你"
        case "failed": return "停下了"
        default: return nil
        }
    }
}

/// What is left of each subscription. It stands below the tasks and only when asked for.
private struct DispatchStrip: View {
    @Environment(\.panelTheme) private var theme
    let rows: [DispatchRow]

    var body: some View {
        HStack(spacing: 8) {
            column("", "5 小时", "本周").foregroundStyle(theme.colors.muted)
            ForEach(rows, id: \.name) { row in
                column(row.name, row.fiveHour ?? "—", row.weekly)
            }
        }
        .font(.system(size: 12)).monospacedDigit()
        .foregroundStyle(theme.colors.ink)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(theme.colors.desk.opacity(0.34), in: RoundedRectangle(cornerRadius: 9))
    }

    private func column(_ title: String, _ short: String, _ long: String) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(title.isEmpty ? " " : title).fontWeight(.semibold)
            Text(short)
            Text(long)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }
}

extension WorkLink {
    /// Visit each candidate once. A lazy collection may evaluate a filter again while slicing it.
    static func suggestions(live: [WorkLink], stored: [WorkLink], excluding linked: [WorkLink], query: String) -> [WorkLink] {
        var known = Set(linked.map { canonical($0.id) })
        let words = query.split(separator: " ")
        var matches: [WorkLink] = []
        for source in [live, stored] {
            for link in source {
                guard words.allSatisfy({ link.title.localizedCaseInsensitiveContains($0) }),
                      known.insert(canonical(link.id)).inserted else { continue }
                matches.append(link)
                if matches.count == 8 { return matches }
            }
        }
        return matches
    }
}
