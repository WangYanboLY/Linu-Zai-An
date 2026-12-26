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
    let onLocate: (WorkLink, WorkItem) -> Void
    /// Opens the conversation an event came from, nil when it has no address.
    let source: (WorkEvent) -> (() -> Void)?
    let onFinish: (WorkEvent) -> Void
    /// Requests the user has dealt with together with their conversation.
    let isHandled: (WorkEvent) -> Bool
    let empty: AnyView

    /// What stays closed below the list. One opens at a time.
    private enum Fold { case others, history, quota }

    @State private var opened: Set<String> = []
    @StateObject private var summary = DispatchSummary.shared
    @State private var showMissed = false
    @State private var fold: Fold?

    var body: some View {
        let shelf = WorkShelf(work: work, isHandled: isHandled)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    header(shelf)
                    if fold == .quota && summary.available { DispatchStrip(rows: summary.rows) }
                    if showMissed { missed(shelf) }
                    if !shelf.current.isEmpty {
                        list(shelf.current)
                    } else if shelf.groups.isEmpty && shelf.loose.isEmpty {
                        empty
                    } else {
                        PanelText("现在没有在办的任务").foregroundStyle(theme.colors.muted).padding(.vertical, 8)
                    }
                    folds(shelf)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 12).padding(.trailing, 14).padding(.vertical, 10)
            }
            .scrollIndicators(.never)
            .onAppear { summary.refresh(); reveal(focus, shelf, scroll) }
            .onChange(of: focus) { reveal($0, shelf, scroll) }
        }
    }

    private func reveal(_ id: String?, _ shelf: WorkShelf, _ scroll: ScrollViewProxy) {
        guard let id else { return }
        // A notification may still use a name the item had before.
        guard let id = work.item(id)?.id else { focus = nil; return }
        opened.insert(id)
        if shelf.calling.contains(where: { $0.id == id }) { showMissed = true }
        if shelf.others.contains(where: { $0.id == id }) { fold = .others }
        if shelf.history.contains(where: { $0.id == id }) { fold = .history }
        DispatchQueue.main.async {
            scroll.scrollTo(id, anchor: UnitPoint(x: 0, y: 0.045))
            focus = nil
        }
    }

    // MARK: Around the list

    /// What waits for the user without a line below, and the way to the progress page. One line for both.
    @ViewBuilder
    private func header(_ shelf: WorkShelf) -> some View {
        let requests = shelf.missed.filter { !$0.isResult }.count
        let text = TaskBrief.restText(attention: requests, answers: shelf.missed.count - requests)
        if text != nil || summary.canOpen {
            HStack(spacing: 8) {
                if let text {
                    toggle(text, isOpen: showMissed) { showMissed.toggle() }
                        .padding(.horizontal, 6)
                        .background(theme.color(requests > 0 ? .attention : .answers).opacity(0.4),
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
                        pending: isOpen || line.call != nil ? work.pending(for: item) : [], tasks: tasks,
                        library: library, isOpen: isOpen, showsCalls: showsCalls,
                        onToggle: { if opened.remove(item.id) == nil { opened.insert(item.id) } },
                        onOpen: onOpen, onLocate: { onLocate($0, item) }, source: source, onFinish: onFinish,
                        onLink: { work.link($0, to: item) }, onUnlink: { work.unlink($0, from: item) })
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
        let pending = work.pending
        let waiting = Set(pending.flatMap { work.items(of: $0).map(\.id) })
        func rank(_ item: WorkItem) -> Int { waiting.contains(item.id) ? 0 : (item.state == .running ? 1 : 2) }
        func isCurrent(_ item: WorkItem) -> Bool {
            if rank(item) < 2 { return true }
            return item.isOpen(now: now)
        }
        let sorted = work.items.sorted {
            (rank($0), $1.updatedAt ?? "", $0.id) < (rank($1), $0.updatedAt ?? "", $1.id)
        }
        let active = sorted.filter { isCurrent($0) }
        self.active = active
        history = sorted.filter { !isCurrent($0) }.sorted { ($0.updatedAt ?? "") > ($1.updatedAt ?? "") }
        let unassigned = pending.filter { work.items(of: $0).isEmpty && ($0.isResult || !isHandled($0)) }
        loose = unassigned.filter { !$0.isResult } + unassigned.filter(\.isResult)

        let shortlist = TaskBrief.Shortlist(work: work, now: now, isHandled: isHandled)
        let listed = Set((shortlist.current + shortlist.calling).map(\.id))
        current = shortlist.current
        calling = shortlist.calling
        missed = shortlist.missed
        others = active.filter { !listed.contains($0.id) }.map { TaskBrief.Line(item: $0) }
    }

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
/// the conversations behind it and the way to correct them.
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
    let onLocate: (WorkLink) -> Void
    let source: (WorkEvent) -> (() -> Void)?
    let onFinish: (WorkEvent) -> Void
    let onLink: (WorkLink) -> Void
    let onUnlink: (String) -> Void

    @State private var isHovered = false
    @State private var isLinking = false
    @State private var isSorting = false
    /// The link that was just taken away, until the card is closed.
    @State private var unlinked: WorkLink?
    @State private var query = ""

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
                    if isOpen && !facts.isEmpty { PanelText(facts, limit: 3).foregroundStyle(theme.colors.muted) }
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
        ForEach(conversations) { conversation in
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
                if isSorting {
                    Button {
                        onUnlink(conversation.id)
                        unlinked = conversation
                    } label: {
                        PanelText("取消关联").padding(.horizontal, 8).frame(height: 24)
                    }
                    .buttonStyle(PanelButtonStyle())
                    .fixedSize()
                } else {
                    Button {
                        onLocate(WorkLink(id: conversation.id, source: conversation.source,
                                          title: conversation.name(task, else: known?.title), url: conversation.url))
                    } label: {
                        DeskSymbol(kind: .conversation, selected: false).frame(width: 26, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("在面板里看")
                    .accessibilityLabel("在面板里看这条对话")
                }
            }
            .frame(minHeight: 24)
        }
        if let unlinked {
            HStack(spacing: 8) {
                PanelText("已取消关联 " + unlinked.name(tasks.first { WorkLink.canonical($0.id) == WorkLink.canonical(unlinked.id) }), limit: 1)
                    .foregroundStyle(theme.colors.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    onLink(unlinked)
                    self.unlinked = nil
                } label: {
                    PanelText("撤销").padding(.horizontal, 10).frame(height: 24)
                }
                .buttonStyle(PanelButtonStyle())
                .fixedSize()
            }
        }
        if isLinking {
            TextField("", text: $query, prompt: Text("搜对话").foregroundColor(theme.colors.muted))
                .font(theme.font(bold: false, scale: 1))
                .foregroundColor(theme.colors.ink)
                .textFieldStyle(.plain)
                .accessibilityLabel("搜对话")
                .padding(.horizontal, 10).frame(height: 32)
                .panelFrame(theme.colors.paper)
            ForEach(candidates) { conversation in
                Button {
                    onLink(conversation)
                    isLinking = false
                    query = ""
                } label: {
                    HStack(spacing: 8) {
                        PanelText(SourceStyle.label(conversation.source, id: conversation.id))
                            .foregroundStyle(theme.colors.muted).fixedSize()
                        PanelText(conversation.title, limit: 1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .foregroundStyle(theme.colors.ink)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        HStack(spacing: 8) {
            Button { isLinking.toggle() } label: {
                PanelText(isLinking ? "取消" : "关联对话").padding(.horizontal, 10).frame(height: 26)
            }
            if !conversations.isEmpty {
                Button { isSorting.toggle() } label: {
                    PanelText(isSorting ? "完成" : "整理").padding(.horizontal, 10).frame(height: 26)
                }
            }
        }
        .buttonStyle(PanelButtonStyle())
        .onChange(of: conversations.isEmpty) { if $0 { isSorting = false } }
    }

    /// Running and recent conversations first, then everything the library knows.
    private var candidates: [WorkLink] {
        let live = tasks.map { WorkLink(id: $0.id, source: $0.source, title: $0.displayTitle, url: $0.url) }
        let stored = library.conversations.map { WorkLink(id: $0.id, source: $0.source, title: $0.title, url: $0.url) }
        return WorkLink.suggestions(live: live, stored: stored, excluding: conversations, query: query)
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
