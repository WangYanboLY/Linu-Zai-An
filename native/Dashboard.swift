import AppKit
import SwiftUI

enum DashboardPage: String, CaseIterable, Identifiable {
    case conversations = "对话"
    case work = "任务"
    case library = "全部"

    var id: String { rawValue }
}

/// Lets the pet and notifications bring a particular page or work item forward.
@MainActor
final class DashboardRoute: ObservableObject {
    @Published private(set) var version = 0
    private(set) var page: DashboardPage = .conversations
    private(set) var work: String?
    private var pendingAttention = false

    func takeAttention() -> Bool {
        defer { pendingAttention = false }
        return pendingAttention
    }

    /// Results belong to work, everything else to conversations.
    func show(_ lane: Lane) { go(lane == .answers ? .work : .conversations, nil, attention: lane == .attention) }
    func show(work id: String) { go(.work, id) }

    private func go(_ page: DashboardPage, _ work: String?, attention: Bool = false) {
        pendingAttention = attention
        self.page = page
        self.work = work
        version += 1
    }
}

/// A conversation shown from a work item, which stays one click away.
struct ConversationVisit: Equatable {
    let link: WorkLink
    let work: WorkItem
    var step: String? = nil
    var id: String { WorkLink.canonical(link.id) }
}

struct DashboardView: View {
    static let size = NSSize(width: 418, height: 566)

    @ObservedObject var store: TaskStore
    @ObservedObject var work: WorkStore
    @ObservedObject var inbox: AnswerInbox
    @ObservedObject var resolutions: ManualResolutionStore
    @ObservedObject var thoughtStore: ThoughtStore
    @ObservedObject var library: ConversationLibrary
    @ObservedObject var route: DashboardRoute
    @ObservedObject var look: PetLook
    let onClose: () -> Void
    let onChangeLook: () -> Void
    let onQuit: () -> Void

    @State private var page: DashboardPage = .conversations
    @State private var focus: String?
    @State private var returnStep: String?
    @State private var visit: ConversationVisit?
    @State private var category: SourceCategory = .claude
    @State private var query = ""
    @State private var thoughtDraft = ""
    @State private var feedback = ""
    @State private var showThoughts = false
    @State private var showResolved = false
    @State private var showRequests = true
    @State private var attentionVisit = 0
    @State private var showRunning = true
    @State private var showRecent = true
    @State private var burst: PanelBurst?

    private var theme: PanelTheme { look.panelTheme.stationery }
    private var colors: PanelTheme.Colors { theme.colors }

    var body: some View {
        let overview = Overview(tasks: store.tasks, work: work, inbox: inbox, resolutions: resolutions)
        PanelWindow(theme: theme) {
            VStack(spacing: 0) {
                titleBar
                pageBar(overview)
                if page == .library { sourceTabs }
                Group {
                    switch page {
                    case .conversations: conversationList(overview)
                    case .work:
                        WorkPage(work: work, library: library, tasks: store.tasks, focus: $focus,
                                 onOpen: open, onLocate: locate, returnStep: returnStep, source: source, onFinish: finish,
                                 isHandled: { $0.conversation.map(resolutions.isResolved) ?? false },
                                 empty: AnyView(empty(overview.count(.attention) > 0
                                     ? "\(overview.count(.attention)) 个对话需要处理" : "还没有任务")))
                    case .library: everyConversation
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(colors.paper)
                .environment(\.deskReading, true)
                .overlay(alignment: .top) { PanelRule() }
                .overlay(alignment: .bottom) { PanelRule() }
                .zIndex(-1)
                composer
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .overlay { if let burst { burst.id(burst.id) } }
        .onAppear {
            library.reload()
            follow()
        }
        .onChange(of: route.version) { _ in follow() }
        .onChange(of: store.generatedAt) { _ in library.reload() }
    }

    // MARK: Header

    private var titleBar: some View {
        HStack(spacing: 8) {
            // The decoration doubles as the picker shortcut. Keep the action buttons separate.
            Button(action: onChangeLook) {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("换皮肤和主题")
            .help("换皮肤和主题")
            Button { store.reload() } label: { PanelIcon(.refresh).frame(width: 26, height: 26) }
                .help("立即刷新")
            Button(action: onClose) { PanelIcon(.close).frame(width: 26, height: 26) }
                .help("关闭面板")
            Button(action: onQuit) { PanelIcon(.power).frame(width: 26, height: 26) }
                .help("退出 Agent Pet")
        }
        .buttonStyle(PanelButtonStyle())
        .padding(.leading, 12).padding(.trailing, 14)
        .padding(.top, theme.titleInset)
        .frame(height: 46)
        .background(PanelTitleBar())
        .overlay(alignment: .bottom) { PanelRule() }
    }

    private func pageBar(_ overview: Overview) -> some View {
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(DashboardPage.allCases) { option in
                let selected = page == option
                Button {
                    visit = nil
                    page = option
                } label: {
                    HStack(spacing: 7) {
                        if option == .library {
                            PanelIcon(.search)
                        } else {
                            DeskSymbol(kind: option == .conversations ? .conversation : .checklist, selected: selected)
                        }
                        DeskHeading(title: option.rawValue)
                        if option == .conversations, overview.count(.attention) > 0 {
                            CountChip(count: overview.count(.attention), lane: .attention)
                        }
                    }
                    .foregroundStyle(selected ? colors.ink : colors.muted)
                    .frame(maxWidth: option == .library ? 86 : .infinity)
                    .frame(height: selected ? 40 : 35)
                    .background(alignment: .top) { TabBackground(selected: selected) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, selected ? -2 : 0)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 48, alignment: .bottom)
    }

    private var sourceTabs: some View {
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(SourceCategory.allCases) { option in
                let selected = category == option
                Button { category = option } label: {
                    HStack(spacing: 8) {
                        PanelText(option.title, bold: true)
                        CountChip(count: library.conversations(in: option, matching: query).count)
                    }
                    .foregroundStyle(colors.ink)
                    .frame(maxWidth: .infinity)
                    .frame(height: selected ? 38 : 32)
                    .background(alignment: .top) { TabBackground(selected: selected) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, selected ? -2 : 0)
                .zIndex(selected ? 1 : 0)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40, alignment: .bottom)
    }

    // MARK: Conversations that run or wait, on both sides

    private func conversationList(_ overview: Overview) -> some View {
        let waiting = overview.items(.attention), running = overview.items(.running)
        let listed = Set((waiting + running + overview.recentAnswers).map { WorkLink.canonical($0.id) })
        return VStack(spacing: 0) {
            if let visit { wayBack(visit) }
            ScrollViewReader { scroll in
                conversationScroll(overview, waiting, running, listed)
                    .onAppear { reveal(visit, scroll) }
                    .onChange(of: visit) { reveal($0, scroll) }
                    .onChange(of: attentionVisit) { _ in
                        scroll.scrollTo(Lane.attention, anchor: .top)
                    }
            }
        }
    }

    /// Stays above the list, so the work is one click away however far it is scrolled.
    private func wayBack(_ visit: ConversationVisit) -> some View {
        Button { showWork(visit.work.id, returningTo: visit.step) } label: {
            HStack(spacing: 8) {
                PanelIcon(.right).rotationEffect(.degrees(180)).frame(width: 12, height: 14)
                PanelText("回到任务", bold: true).fixedSize()
                PanelText(work.item(visit.work.id)?.title ?? visit.work.title, limit: 1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(colors.ink)
            .padding(.horizontal, 12).frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(colors.desk.opacity(0.5))
        .overlay(alignment: .bottom) { PanelRule(faint: true) }
    }

    private func reveal(_ visit: ConversationVisit?, _ scroll: ScrollViewProxy) {
        guard let visit else { return }
        DispatchQueue.main.async { scroll.scrollTo(visit.id, anchor: UnitPoint(x: 0, y: 0.045)) }
    }

    private func conversationScroll(_ overview: Overview, _ waiting: [AgentTask], _ running: [AgentTask],
                                    _ listed: Set<String>) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // A conversation that neither runs nor waits has no card below.
                if let visit, !listed.contains(visit.id) {
                    LocatedCard(link: visit.link, works: work.items(of: visit.link.id), onWork: { showWork($0, from: visit.link.id) },
                                onOpen: destination(of: visit.link) == nil ? nil : { open(visit.link) })
                        .overlay { VisitMark() }
                        .id(visit.id)
                }
                if store.isStale { notice("采集器未更新，快照超过 15 秒，以下状态可能过期") }
                if !store.message.isEmpty { notice(store.message) }
                if resolutions.storageError != nil { notice("已处理记录暂时无法保存；请检查本机存储。") }
                if let error = work.storageError { notice(error) }
                if overview.count(.attention) > 0 {
                    disclosure(Lane.attention.title, count: overview.count(.attention), isOpen: $showRequests, lane: .attention)
                        .id(Lane.attention)
                    if showRequests {
                        ForEach(overview.requests) { event in
                            let link = conversation(of: event), works = work.items(of: event)
                            RequestCard(event: event, source: link.map { SourceStyle.label($0.source, id: $0.id) },
                                        title: link?.name(nil) ?? (works.count == 1 ? works[0].title : "未命名对话"),
                                        works: works, onWork: { showWork($0, from: event.conversation) }, onOpen: source(event)) { finish(event) }
                        }
                        ForEach(waiting) { card($0, .attention) }
                    }
                }
                if !running.isEmpty {
                    disclosure(Lane.running.title, count: running.count, isOpen: $showRunning, lane: .running)
                    if showRunning {
                        ForEach(running) { card($0, .running) }
                    }
                }
                if overview.count(.attention) + running.count == 0 && overview.recentAnswers.isEmpty {
                    empty(Lane.running.emptyMessage)
                }
                recentSection(overview.recentAnswers, alongside: Set((waiting + running).map { WorkLink.canonical($0.id) }))
                resolvedSection
                thoughtsSection
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 12).padding(.trailing, 14).padding(.vertical, 14)
        }
        .scrollIndicators(.never)
    }

    private func card(_ task: AgentTask, _ lane: Lane, secondary: Bool = false) -> some View {
        let key = WorkLink.canonical(task.id)
        return ConversationCard(task: task, lane: lane, works: work.items(of: task.id), onWork: { showWork($0, from: task.id) },
                         onOpen: { open(task) }, onTick: { tick(task) })
            .overlay { if !secondary && visit?.id == key { VisitMark() } }
            .id(secondary ? "answer:" + key : key)
    }

    @ViewBuilder
    private func recentSection(_ answers: [AgentTask], alongside current: Set<String>) -> some View {
        if !answers.isEmpty {
            disclosure(Lane.answers.badgeTitle, count: answers.count, isOpen: $showRecent, lane: .answers)
            if showRecent {
                if answers.count > 3 {
                    Button { inbox.markRead(answers) } label: {
                        PanelText("全部已读").padding(.horizontal, 10).frame(height: 28)
                    }
                    .buttonStyle(PanelButtonStyle())
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                ForEach(answers) { reply in
                    card(reply, .answers, secondary: current.contains(WorkLink.canonical(reply.id)))
                }
            }
        }
    }

    private func empty(_ text: String) -> some View {
        VStack(spacing: 4) {
            PetFigure(pet: look.pet, scale: 0.8, pose: PetPose(asleep: true), status: .quiet)
            PanelText(text).foregroundStyle(colors.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 22).padding(.bottom, 14)
    }

    @ViewBuilder
    private var resolvedSection: some View {
        let entries = resolutions.resolved.sorted { $0.resolvedAt > $1.resolvedAt }
        if !entries.isEmpty {
            disclosure("已处理", count: entries.count, isOpen: $showResolved)
            if showResolved {
                ForEach(entries) { entry in
                    let task = store.tasks.first { $0.id == entry.id }
                    HStack(alignment: .top, spacing: 8) {
                        PanelCheckbox(isOn: true, label: "取消勾选即可恢复") { restore(entry.id) }
                        PanelText(task?.displayTitle ?? (entry.title.isEmpty ? "未命名对话" : entry.title), limit: 2)
                            .foregroundStyle(colors.muted)
                            .padding(.top, 4)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var thoughtsSection: some View {
        if !thoughtStore.thoughts.isEmpty {
            disclosure("随手想法", count: thoughtStore.thoughts.count, isOpen: $showThoughts)
            if showThoughts {
                ForEach(thoughtStore.thoughts.prefix(20)) { thought in
                    PanelText(thought.text)
                        .foregroundStyle(colors.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .panelFrame(colors.card)
                }
            }
        }
    }

    private func disclosure(_ title: String, count: Int, isOpen: Binding<Bool>, lane: Lane? = nil) -> some View {
        Button { isOpen.wrappedValue.toggle() } label: {
            HStack(spacing: 8) {
                PanelIcon(isOpen.wrappedValue ? .down : .right).frame(width: 14, height: 14)
                if let lane {
                    DesktopLaneMark(lane: lane, theme: look.panelTheme, ink: colors.ink)
                        .frame(width: 14, height: 14).accessibilityHidden(true)
                }
                PanelText(title, bold: true)
                PanelText("\(count)")
                Spacer()
            }
            .foregroundStyle(colors.muted)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOpen.wrappedValue ? "已展开" : "已折叠")
    }

    private func notice(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            PanelIcon(.alert).padding(.top, 2)
            PanelText(text)
        }
        .foregroundStyle(colors.laneInk)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .panelFrame(colors.answers)
    }

    // MARK: Every conversation

    private var everyConversation: some View {
        let found = library.conversations(in: category, matching: query)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                PanelIcon(.search).foregroundStyle(colors.muted)
                field("搜标题或项目", text: $query)
                if !query.isEmpty {
                    Button { query = "" } label: { PanelIcon(.close).foregroundStyle(colors.muted) }
                        .buttonStyle(.plain)
                        .help("清空")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .panelFrame(colors.card)
            .padding(.leading, 12).padding(.trailing, 14).padding(.vertical, 12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if category == .claude && store.claudeDesktopAccessRequired {
                        Button { store.requestClaudeDesktopAccess() } label: {
                            HStack {
                                PanelText("允许读取 Claude 桌面聊天")
                                Spacer()
                                PanelIcon(.open)
                            }
                            .padding(10)
                        }
                        .buttonStyle(PanelButtonStyle())
                        .padding(.bottom, 12)
                    }
                    if found.isEmpty { empty(query.isEmpty ? "还没有读到对话" : "没有找到") }
                    ForEach(ConversationGroup.split(found)) { group in
                        PanelText(group.title, bold: true)
                            .foregroundStyle(colors.muted)
                            .padding(.top, group.isFirst ? 0 : 14).padding(.bottom, 4)
                        ForEach(group.conversations) { conversation in
                            ConversationLine(conversation: conversation, timeFormat: group.timeFormat) {
                                open(conversation.destination)
                            }
                        }
                    }
                }
                .padding(.leading, 12).padding(.trailing, 14).padding(.bottom, 14)
            }
            .scrollIndicators(.never)
            .id("all:\(category.rawValue)")
        }
    }

    // MARK: Quick thoughts

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField("", text: text, prompt: Text(prompt).foregroundColor(colors.muted), axis: .vertical)
            .font(.system(size: 13.5))
            .foregroundColor(colors.ink)
            .tint(colors.ink)
            .textFieldStyle(.plain)
            .accessibilityLabel(prompt)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 10) {
                field("随手记下一个想法…", text: $thoughtDraft)
                    .lineLimit(1...3)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .frame(minHeight: 34)
                    .panelFrame(colors.card)
                Button(action: saveThought) { PanelIcon(.up).frame(width: 34, height: 34) }
                    .buttonStyle(PanelButtonStyle(fill: colors.running, ink: colors.laneInk))
                    .disabled(thoughtDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("保存想法")
            }
            if !feedback.isEmpty { PanelText(feedback).foregroundStyle(colors.ink) }
        }
        // Inset the composer to clear the folded corner or curved lower rim.
        .padding(theme.style == .pencil || theme.id == "nai" || theme.id == "otto"
                 ? EdgeInsets(top: 11, leading: 20, bottom: 16, trailing: 22)
                 : EdgeInsets(top: 11, leading: 12, bottom: 11, trailing: 14))
    }

    private func saveThought() {
        do {
            try thoughtStore.save(thoughtDraft)
            thoughtDraft = ""
            feedback = "已保存在本机"
        } catch {
            feedback = error.localizedDescription
        }
    }

    // MARK: Actions

    private func follow() {
        visit = nil
        page = route.page
        returnStep = nil
        focus = route.work
        if route.takeAttention() {
            showRequests = true
            attentionVisit += 1
        }
    }

    private func showWork(_ id: String, from conversation: String? = nil, returningTo step: String? = nil) {
        returnStep = step ?? conversation.flatMap { work.goals.step(in: id, conversation: $0) }
        visit = nil
        page = .work
        focus = id
    }

    /// Shows one conversation of a work item without leaving the panel.
    private func locate(_ link: WorkLink, from item: WorkItem, step: String?) {
        let next = ConversationVisit(link: link, work: item, step: step)
        let view = Overview(tasks: store.tasks, work: work, inbox: inbox, resolutions: resolutions)
        if view.items(.attention).contains(where: { WorkLink.canonical($0.id) == next.id })
            || view.requests.contains(where: { $0.concerns(next.id) }) {
            showRequests = true
        }
        if view.items(.running).contains(where: { WorkLink.canonical($0.id) == next.id }) {
            showRunning = true
        } else if !view.items(.attention).contains(where: { WorkLink.canonical($0.id) == next.id }),
                  view.recentAnswers.contains(where: { WorkLink.canonical($0.id) == next.id }) {
            showRecent = true
        }
        visit = next
        page = .conversations
    }

    private func destination(of link: WorkLink) -> URL? {
        let id = WorkLink.canonical(link.id)
        return store.tasks.first { WorkLink.canonical($0.id) == id }?.destination ?? link.destination
            ?? library.conversations.first { WorkLink.canonical($0.id) == id }?.destination
    }

    /// Opens the conversation an event came from. The event itself stays unticked.
    private func source(_ event: WorkEvent) -> (() -> Void)? {
        guard let link = conversation(of: event), destination(of: link) != nil else { return nil }
        return { open(link) }
    }

    /// The conversation behind an event, as the newest source names it.
    private func conversation(of event: WorkEvent) -> WorkLink? {
        guard let id = event.conversation.map(WorkLink.canonical) else { return nil }
        if let task = store.tasks.first(where: { WorkLink.canonical($0.id) == id }) {
            return WorkLink(id: task.id, source: task.source, title: task.displayTitle, url: task.url)
        }
        if let known = library.conversations.first(where: { WorkLink.canonical($0.id) == id }) {
            return WorkLink(id: known.id, source: known.source, title: known.title, url: known.url)
        }
        return work.items.lazy.flatMap(\.conversations).first { WorkLink.canonical($0.id) == id }
    }

    private func open(_ link: WorkLink) {
        if let task = store.tasks.first(where: { WorkLink.canonical($0.id) == WorkLink.canonical(link.id) }) {
            open(task)
        } else {
            open(destination(of: link))
        }
    }

    /// Ticks one event off. The conversation it stopped is done with once nothing else in it asks.
    private func finish(_ event: WorkEvent) {
        if !event.isResult, let id = event.conversation, work.isLastRequest(event, in: id),
           let task = store.tasks.first(where: { WorkLink.canonical($0.id) == WorkLink.canonical(id) }),
           task.lane == .attention, !resolve(task) { return }
        work.markRead([event])
        celebrate()
    }

    private func resolve(_ task: AgentTask) -> Bool {
        do {
            try resolutions.markResolved(TaskResolutionObservation(task))
            return true
        } catch {
            feedback = "保存已处理状态失败：\(error.localizedDescription)"
            return false
        }
    }

    private func open(_ task: AgentTask) {
        if open(task.destination) { inbox.markRead([task]) }
    }

    @discardableResult
    private func open(_ destination: URL?) -> Bool {
        destination.map(NSWorkspace.shared.open) ?? false
    }

    /// Ticking an answer marks it read; ticking anything else files the task under 已处理.
    private func tick(_ task: AgentTask) {
        if task.isRecentAnswer {
            inbox.markRead([task])
        } else {
            guard resolve(task) else { return }
            if task.lane == .attention { work.markRead(conversation: task.id) }
        }
        celebrate()
    }

    private func restore(_ id: String) {
        do { try resolutions.restore(id: id) } catch { feedback = "恢复任务失败：\(error.localizedDescription)" }
    }

    /// Confetti flies out from the box that was just ticked.
    private func celebrate() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let event = NSApp.currentEvent, event.type == .leftMouseUp else { return }
        let next = PanelBurst(origin: CGPoint(x: event.locationInWindow.x, y: Self.size.height - event.locationInWindow.y),
                              theme: theme, start: Date())
        burst = next
        DispatchQueue.main.asyncAfter(deadline: .now() + PanelBurst.duration) {
            if burst?.id == next.id { burst = nil }
        }
    }
}

// MARK: Rows

private struct ConversationCard: View {
    @Environment(\.panelTheme) private var theme
    let task: AgentTask
    let lane: Lane
    let works: [WorkItem]
    @State private var expanded = false
    let onWork: (String) -> Void
    let onOpen: () -> Void
    let onTick: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row
            if works.count > 1 {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        PanelIcon(expanded ? .down : .right).frame(width: 12, height: 14)
                        PanelText("\(works.count) 个任务", bold: true)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(theme.colors.muted)
                    .frame(minHeight: 20)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 26)
                .accessibilityValue(expanded ? "已展开" : "已折叠")
            }
            if expanded || works.count == 1 {
                ForEach(works) { WorkRow(item: $0, onWork: onWork).padding(.leading, works.count > 1 ? 44 : 26) }
            }
        }
        .padding(10)
        .panelFrame(theme.colors.card, lifted: true)
    }

    private var row: some View {
        HStack(alignment: .top, spacing: 8) {
            PanelCheckbox(isOn: false, label: lane == .answers ? "标为已读" : "标为已处理", action: onTick)
            Button(action: onOpen) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        PanelText(task.displayTitle, bold: true, limit: 2).padding(.top, 3)
                        if task.answerEvidence == "unfocused" {
                            PanelText("回复后未再聚焦", limit: 1)
                        } else if let reason = task.reason { PanelText(reason, limit: 3) }
                        HStack(spacing: 8) {
                            PanelText(SourceStyle.label(task.source, id: task.id)).fixedSize()
                            if let project = task.projectName {
                                PanelText("·")
                                PanelText(project, limit: 1)
                            }
                            if let progress = task.observedProgress { PanelText(progress) }
                            Spacer(minLength: 0)
                            PanelText(TimeText.compact(task.updatedAt)).fixedSize()
                        }
                        .foregroundStyle(theme.colors.muted)
                    }
                    .foregroundStyle(theme.colors.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if task.destination != nil {
                        PanelIcon(.open).foregroundStyle(theme.colors.muted).padding(.top, 6)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(DeskLinkStyle())
            .disabled(task.destination == nil)
            .help([task.hasDistinctTopicLabel ? task.title : nil, SourceStyle.label(task.source, id: task.id),
                   TimeText.display(task.updatedAt)].compactMap { $0 }.joined(separator: "\n"))
        }
    }
}

/// The conversation a work item led to, when it is not in the list by itself.
private struct LocatedCard: View {
    @Environment(\.panelTheme) private var theme
    let link: WorkLink
    let works: [WorkItem]
    let onWork: (String) -> Void
    let onOpen: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { onOpen?() } label: {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        PanelText(link.name(nil), bold: true, limit: 2)
                        PanelText(SourceStyle.label(link.source, id: link.id)).foregroundStyle(theme.colors.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if onOpen != nil { PanelIcon(.open).foregroundStyle(theme.colors.muted).padding(.top, 3) }
                }
                .foregroundStyle(theme.colors.ink)
                .contentShape(Rectangle())
            }
            .buttonStyle(DeskLinkStyle())
            .disabled(onOpen == nil)
            ForEach(works) { WorkRow(item: $0, onWork: onWork) }
        }
        .padding(10)
        .panelFrame(theme.colors.card, lifted: true)
    }
}

/// Marks the conversation a work item led to.
private struct VisitMark: View {
    @Environment(\.panelTheme) private var theme

    var body: some View {
        PanelBox(theme.style, .card, themeID: theme.id).inset(by: 1)
            .stroke(theme.colors.ink.opacity(0.55), lineWidth: 2)
            .allowsHitTesting(false)
    }
}

private struct ConversationLine: View {
    @Environment(\.panelTheme) private var theme
    let conversation: Conversation
    let timeFormat: String
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 4) {
                PanelText(conversation.title, limit: 1).foregroundStyle(theme.colors.ink)
                HStack(spacing: 8) {
                    PanelText(conversation.project ?? SourceStyle.label(conversation.source, id: conversation.id), limit: 1)
                    Spacer(minLength: 0)
                    if let time = conversation.updatedAt { PanelText(TimeText.format(time, timeFormat)).fixedSize() }
                }
                .foregroundStyle(theme.colors.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(conversation.destination == nil)
        .help(conversation.title)
        .overlay(alignment: .bottom) { PanelRule(faint: true) }
    }
}

/// Conversations under a day, week or month heading.
private struct ConversationGroup: Identifiable {
    let title: String
    let isFirst: Bool
    var conversations: [Conversation]
    var id: String { title }
    /// The heading already names the day for the newest two groups.
    var timeFormat: String { ["今天", "昨天"].contains(title) ? "HH:mm" : "M-d" }

    static func split(_ conversations: [Conversation]) -> [ConversationGroup] {
        let calendar = Calendar.current, now = Date()
        let month = DateFormatter()
        month.dateFormat = "yyyy 年 M 月"
        var groups: [ConversationGroup] = []
        for conversation in conversations {
            let title: String
            if let date = TimeText.date(conversation.updatedAt) {
                if calendar.isDateInToday(date) {
                    title = "今天"
                } else if calendar.isDateInYesterday(date) {
                    title = "昨天"
                } else {
                    title = now.timeIntervalSince(date) < 7 * 86_400 ? "过去 7 天" : month.string(from: date)
                }
            } else {
                title = "网页"
            }
            if groups.last?.title == title {
                groups[groups.count - 1].conversations.append(conversation)
            } else {
                groups.append(ConversationGroup(title: title, isFirst: groups.isEmpty, conversations: [conversation]))
            }
        }
        return groups
    }
}
