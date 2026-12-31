import AppKit
import SwiftUI

/// Dated public headings only. Never include the body, attachments, or links embedded in the page.
struct MorningBrief: Equatable {
    let text: String
    let page: URL
    let day: String

    static func stamp(_ now: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: now)
        return String(format:"%04d%02d%02d", c.year!, c.month!, c.day!)
    }

    static func find(root: URL, now: Date) -> MorningBrief? {
        let day = stamp(now), md = String(day.suffix(4)), year = String(day.prefix(4))
        let m = Int(md.prefix(2))!, d = Int(md.suffix(2))!
        func han(_ n: Int) -> String {
            let units = ["","一","二","三","四","五","六","七","八","九"]
            return (n >= 20 ? units[n/10] : "") + (n >= 10 ? "十" : "") + units[n%10]
        }
        let numeric = "0?\(m)月0?\(d)日"
        let dated = "(?<![0-9一二三四五六七八九十])(?:\(numeric)|\(han(m))月\(han(d))日|\(year)[-/.]0?\(m)[-/.]0?\(d)(?![0-9]))"
        let fm = FileManager.default
        for path in ["早朝/\(md)/汇报/早朝.html", "早朝.html"] {
            let file = root.appendingPathComponent(path)
            guard file.resolvingSymlinksInPath() == file.standardizedFileURL,
                  let attrs = try? fm.attributesOfItem(atPath:file.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let size = attrs[.size] as? Int, size < 4_194_304,
                  let modified = attrs[.modificationDate] as? Date, stamp(modified).hasPrefix(year),
                  let html = try? String(contentsOf: file, encoding: .utf8) else { continue }
            func heading(_ tag: String) -> String? {
                let pattern = "(?is)<\(tag)\\b[^>]*>[^<]{1,160}</\(tag)>"
                guard let match = html.range(of: pattern, options: .regularExpression) else { return nil }
                return String(html[match]).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            }
            guard let title = heading("title")?.filter({ !$0.isWhitespace }), title.contains("早朝"),
                  !["测试","预览","草稿","样稿","预演"].contains(where: title.contains),
                  title.range(of: dated, options: .regularExpression) != nil,
                  title.range(of: "[0-9]{4}", options: .regularExpression) == nil || title.contains(year) else { continue }
            if let top = html.range(of: #"(?is)<(?:div|p)\b[^>]*class="top"[^>]*>.{0,180}?</(?:div|p)>"#, options:.regularExpression) {
                let dateLine = String(html[top]).filter { !$0.isWhitespace }
                guard dateLine.range(of:dated, options:.regularExpression) != nil,
                      dateLine.range(of:"[0-9]{4}", options:.regularExpression) == nil || dateLine.contains(year) else { continue }
            }
            let h = [heading("h1"),heading("h2")].compactMap { $0 }.first {
                (2...42).contains($0.count) && !$0.contains("早朝") && !$0.contains("&") && !$0.contains("草稿")
            }
            guard let h else { continue }
            return .init(text: String(h.prefix(22)) + (h.count > 22 ? "…" : ""), page:file, day:day)
        }
        return nil
    }
}

enum DashboardPage: String, CaseIterable, Identifiable {
    case conversations = "对话"
    case work = "任务"
    case library = "全部"
    case tokens = "用量"

    var id: String { rawValue }
}

/// Lets the pet and notifications bring a particular page or work item forward.
@MainActor
final class DashboardRoute: ObservableObject {
    @Published private(set) var version = 0
    private(set) var page: DashboardPage = .conversations
    private(set) var work: String?
    private var pendingAttention = false
    @Published var morning: MorningBrief?
    private var request: Task<Void, Never>?
    func dismissMorning() {
        request?.cancel()
        request = nil
        morning = nil
    }

    func interacted(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("AISys-Local"),
                    defaults: UserDefaults = .standard, now: Date = Date()) {
        let today = MorningBrief.stamp(now)
        if morning?.day != today { morning = nil }
        guard request == nil, defaults.string(forKey: "linu.morning.day") != today else { return }
        request = Task { [weak self] in
            let value = await Task.detached(priority: .utility) { MorningBrief.find(root: root, now: now) }.value
            guard let self, !Task.isCancelled else { return }
            self.request = nil
            guard let value, defaults.string(forKey: "linu.morning.day") != value.day else { return }
            self.morning = value
        }
    }

    func markPresented(_ brief: MorningBrief, defaults: UserDefaults = .standard) {
        guard morning == brief else { return }
        defaults.set(brief.day, forKey:"linu.morning.day")
    }

    @Published private(set) var surprise: CatScene?
    var onSurprise: ((CatIdea) -> Bool)?
    private var beats: [(beat: CatBeat, at: Date)] = []
    private var offered: [String] = []
    private var lastVisit = Date.distantPast
    private var modelVisit = Date.distantPast
    private var fetching = false
    private(set) var visiting = false
    func remember(_ beat: CatBeat, at now: Date = Date()) {
        beats.removeAll { $0.beat == beat || now.timeIntervalSince($0.at) > 2700 }
        beats.insert((beat, now), at: 0)
        beats = Array(beats.prefix(3))
    }
    func leave() { visiting = false }

    func returnedFromNumbers() {
        if let scene = CatBeat.numbers.scenes.shuffled().first(where: { !offered.contains($0.opening.question) }) {
            offer(scene)
        }
    }

    private func offer(_ scene: CatScene) {
        guard !offered.contains(scene.opening.question) else { return }
        offered = Array((offered + [scene.opening.question]).suffix(10))
        surprise = scene
    }

    // No timer, hover or task refresh can reach this path.
    func visit(_ entry: PetEntry, tasks: [AgentTask], work: WorkStore, soul: SoulStore, now: Date = Date()) {
        visiting = true
        let recent = beats.filter { (0...2700).contains(now.timeIntervalSince($0.at)) }
        let fresh = recent.contains { $0.at > lastVisit }
        guard fresh || now.timeIntervalSince(lastVisit) > 55 else { return }
        lastVisit = now
        var signals = recent.map(\.beat)
        if entry == .card { signals.append(.tasks) }
        if soul.allowsEditing {
            signals += CatBeat.recent(tasks, now: now) { id in
                let items = work.items(of: id)
                guard items.count == 1, let item = items.first, item.state != .stopped else { return nil }
                return work.goals.summaries[item.id]
            }
            let hidden = Set(tasks.filter { !$0.forReader }.map { WorkLink.canonical($0.id) })
            if work.pending.contains(where: { event in
                guard event.isResult, !event.onlyInternal(hidden), let at = TimeText.date(event.at),
                      (0...2700).contains(now.timeIntervalSince(at)) else { return false }
                return work.items(of: event).contains { work.goals.summaries[$0.id] != nil }
            }) {
                signals.append(.progress)
            }
        }
        signals.append(.time(now))
        // Prefer a specific recent activity. Keep the shuffled deck in the mix.
        if fresh || now.timeIntervalSince(modelVisit) > 180 {
            let choices = signals.flatMap { $0.scenes.shuffled() }
            if let local = choices.first(where: { !offered.contains($0.opening.question) }) { offer(local) }
        }
        guard soul.allowsScenes, !fetching else { return }
        fetching = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.fetching = false }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard self.visiting, self.lastVisit == now, !Task.isCancelled,
                  let scene = await soul.makeScene(signals, now: now) else { return }
            self.modelVisit = now
            self.offer(scene)
        }
    }

    var onPlay: ((PetTrick.Kind?,String) -> Bool)?
    func react(to text: String) -> Bool { onPlay?(PetTrick.reaction(to:text),text) == true }

    func takeAttention() -> Bool {
        defer { pendingAttention = false }
        return pendingAttention
    }

    /// Results belong to work, everything else to conversations.
    func show(_ lane: Lane) { go(lane == .answers ? .work : .conversations, nil, attention: lane == .attention) }
    func show(work id: String) { go(.work, id) }
    private(set) var filter: AssistantPhase?
    func showAssistant(_ phase: AssistantPhase? = nil) { go(.work, nil, phase: phase) }

    private func go(_ page: DashboardPage, _ work: String?, attention: Bool = false, phase: AssistantPhase? = nil) {
        filter = phase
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
    @ObservedObject var library: ConversationLibrary
    @ObservedObject var route: DashboardRoute
    @ObservedObject var look: PetLook
    let onClose: () -> Void
    let onQuit: () -> Void

    @State private var previousPage: DashboardPage = .conversations
    @State private var page: DashboardPage = .conversations
    @State private var focus: String?
    @State private var returnStep: String?
    @State private var visit: ConversationVisit?
    @State private var category: SourceCategory = .gpt
    @State private var query = ""
    @State private var prompt = ""
    @State private var ideas = CatSuggestions()
    @FocusState private var editingPrompt: Bool
    @State private var assistantFilter: AssistantPhase?
    @State private var tokenWindow = "1h"
    @State private var tokenSource = ""
    @State private var resetID = "reset"
    @State private var feedback = ""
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
                if page != .tokens {
                    pageBar(overview)
                    if let brief = route.morning { morningLine(brief).id(brief.day) }
                }
                if page == .library { sourceTabs }
                Group {
                    switch page {
                    case .conversations: conversationList(overview)
                    case .work:
                        WorkPage(work: work, library: library, tasks: store.tasks, focus: $focus,
                                 onOpen: open, onLocate: locate, returnStep: returnStep, source: source, onFinish: finish,
                                 isHandled: { $0.conversation.map(resolutions.isResolved) ?? false },
                                 empty: AnyView(empty(overview.count(.attention) > 0
                                     ? "\(overview.count(.attention)) 个对话需要处理" : "还没有任务")),
                                 phase: $assistantFilter, routeVersion: route.version)
                    case .library: everyConversation
                    case .tokens:
                        TokenTrackerView(selectedWindow: $tokenWindow, sourceID: $tokenSource, resetID: $resetID,
                                         palette: TokenPalette(ink: colors.ink, muted: colors.muted,
                                             accent: theme.mark, wash: colors.desk.opacity(0.50), card: colors.card,
                                             radius: theme.style == .pixel ? 2 : 9))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(colors.paper)
                .environment(\.deskReading, true)
                .overlay(alignment: .top) { PanelRule() }
                .overlay(alignment: .bottom) { PanelRule() }
                .zIndex(-1)
                if page != .tokens { composer }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .overlay { if let burst { burst.id(burst.id) } }
        .onAppear {
            library.reload()
            refreshDirectory()
            follow()
        }
        .onChange(of: route.version) { _ in follow() }
        .onChange(of: route.surprise?.id) { _ in
            if let gift = route.surprise { ideas.offer(gift, editing: editingPrompt || !prompt.isEmpty) }
        }
        .onChange(of: editingPrompt) { editing in
            if !editing && prompt.isEmpty { ideas.resumeEmptyField() }
        }
        .onChange(of: page) { value in
            if value == .tokens { route.remember(.numbers) }
        }
        .onChange(of: work.wording) { _ in refreshDirectory() }
        .onChange(of: work.items) { _ in refreshDirectory() }
        .onReceive(library.$conversations) { _ in DispatchQueue.main.async { refreshDirectory() } }
        .onChange(of: store.generatedAt) { _ in library.reload() }
    }

    // MARK: Header

    private func morningLine(_ brief: MorningBrief) -> some View {
        HStack(spacing: 8) {
            Button {
                if brief.day == MorningBrief.stamp(Date()), open(brief.page) { route.dismissMorning() }
            } label: {
                HStack(spacing: 8) {
                    Text("今日早朝 ·").fontWeight(.semibold)
                    Text(brief.text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right").foregroundStyle(colors.muted)
                }.contentShape(Rectangle())
            }.help(brief.text)
            Button { route.dismissMorning() } label: {
                Image(systemName: "xmark").frame(width: 24, height: 28)
            }.accessibilityLabel("收起早朝")
        }
        .buttonStyle(.plain).foregroundStyle(colors.ink).font(.system(size: 14))
        .padding(.horizontal, 18).padding(.vertical, 4).background(colors.paper)
        .onAppear { route.markPresented(brief) }
    }

    private var titleBar: some View {
        HStack(spacing: 8) {
            Button {
                visit = nil
                route.interacted()
                if page == .tokens {
                    page = previousPage
                    route.returnedFromNumbers()
                }
                else { previousPage = page; tokenWindow = "1h"; page = .tokens }
            } label: {
                if page == .tokens {
                    HStack(spacing: 5) {
                        Image(systemName:"chevron.left").font(.system(size:12,weight:.semibold))
                        Text("返回").font(.system(size:13.5,weight:.medium))
                    }.frame(width:61,height:26)
                } else {
                    DeskSymbol(kind: .chart, selected: true).frame(width: 26, height: 26)
                }
            }
            .help(page == .tokens ? "返回" : "用量统计")
            .accessibilityLabel(page == .tokens ? "返回" : "用量统计")
            if page != .tokens {
                Button { PetSoulWindow.openSettings() } label: {
                    Image(systemName:"gearshape").font(.system(size: 14,weight:.medium)).frame(width:26,height:26)
                }.help("模型与偏好").accessibilityLabel("模型与偏好")
            }
            Spacer(minLength: 0)
            Button {
                if page == .tokens { TokenTrackerStore.shared.refresh() }
                else {
                    store.reload()
                    if page == .work { DispatchSummary.shared.refresh() }
                    if page == .library { library.reload() }
                }
            } label: { PanelIcon(.refresh).frame(width: 26, height: 26) }
                .help("立即刷新").accessibilityLabel("立即刷新")
            Button(action: onClose) { PanelIcon(.close).frame(width: 26, height: 26) }
                .help("关闭面板")
            Button(action: onQuit) { PanelIcon(.power).frame(width: 26, height: 26) }
                .help("退出 狸奴")
        }
        .buttonStyle(PanelButtonStyle())
        .padding(.leading, 12).padding(.trailing, 14)
        .padding(.top, theme.titleInset)
        .frame(height: 46)
        .background(PanelTitleBar())
        .overlay(alignment: .bottom) { PanelRule() }
    }

    private func pageBar(_ overview: Overview) -> some View {
        HStack(alignment: .bottom, spacing: 5) {
            ForEach([DashboardPage.conversations, .work, .library]) { option in
                let selected = page == option
                Button {
                    visit = nil
                    route.interacted()
                    if option == .work { assistantFilter = nil }
                    page = option
                } label: {
                    HStack(spacing: 7) {
                        if option == .library { PanelIcon(.search) }
                        else { DeskSymbol(kind: option == .conversations ? .conversation : .checklist, selected: selected) }
                        DeskHeading(title: option.rawValue)
                        if option == .conversations, overview.count(.attention) > 0 {
                            CountChip(count: overview.count(.attention), lane: .attention)
                        }
                    }
                    .foregroundStyle(selected ? colors.ink : colors.muted)
                    .frame(maxWidth: .infinity)
                    .frame(height: selected ? 39 : 35)
                    .background(alignment: .top) { TabBackground(selected: selected) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, selected ? -2 : 0)
                .accessibilityLabel(option.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 46, alignment: .bottom)
    }

    private var sourceTabs: some View {
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(SourceCategory.allCases) { option in
                let selected = category == option
                Button { category = option } label: {
                    HStack(spacing: 8) {
                        PanelText(option.title, bold: true)
                        CountChip(count: filtered(option).count)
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
            VStack(alignment: .leading, spacing: 9) {
                // A conversation that neither runs nor waits has no card below.
                if let visit, !listed.contains(visit.id) {
                    LocatedCard(link: visit.link, works: work.items(of: visit.link.id), onWork: { showWork($0, from: visit.link.id) },
                                onOpen: destination(of: visit.link) == nil ? nil : { open(visit.link) })
                        .overlay { VisitMark() }
                        .id(visit.id)
                }
                if store.isStale { notice("连接中断，显示上次状态") }
                if !store.message.isEmpty { notice(store.message) }
                if resolutions.storageError != nil { notice("已处理记录暂时无法保存；请检查本机存储。") }
                if let error = work.storageError { notice(error) }
                if overview.count(.attention) > 0 {
                    disclosure(Lane.attention.title, count: overview.count(.attention), isOpen: $showRequests, lane: .attention)
                        .id(Lane.attention)
                    if showRequests {
                        ForEach(overview.requests) { event in
                            let link = conversation(of: event), works = work.items(of: event)
                            let current = store.tasks.first { WorkLink.canonical($0.id) == link.map { WorkLink.canonical($0.id) } }
                            conversationRow(task: current, link: link, lane: .attention, question: event.reason,
                                            works: works, onOpen: source(event), onTick: { finish(event) })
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
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 12).padding(.trailing, 14).padding(.vertical, 14)
        }
        .scrollIndicators(.never)
    }

    private func card(_ task: AgentTask, _ lane: Lane, secondary: Bool = false) -> some View {
        let key = WorkLink.canonical(task.id)
        return conversationRow(task: task, link: nil, lane: lane, question: lane == .attention ? task.reason : nil,
                               works: work.items(of: task.id), onOpen: task.destination == nil ? nil : { open(task) },
                               onTick: { tick(task) })
            .overlay { if !secondary && visit?.id == key { VisitMark() } }
            .id(secondary ? "answer:" + key : key)
    }

    private func conversationRow(task: AgentTask?, link: WorkLink?, lane: Lane, question: String?,
                                 works: [WorkItem], onOpen: (() -> Void)?, onTick: @escaping () -> Void) -> some View {
        let id = task?.id ?? link?.id
        let known = id.flatMap { id in library.conversations.first { WorkLink.canonical($0.id) == WorkLink.canonical(id) } }
        let person = task?.seat ?? known?.seat
        let subject = task?.displayTitle ?? link?.title ?? ""
        let rows = works.filter { !work.goals.registered || work.goals.groups[$0.id] != nil }
            .sorted { left, right in
                func rank(_ item: WorkItem) -> Int {
                    switch item.state { case .running: return 0; case .open: return 1; case .done: return 2; case .stopped: return 3 }
                }
                return rank(left) < rank(right)
            }
        let lines = rows.map { TaskBrief.Line(item: $0, wording: work.wording[$0.id]) }
        let steps = rows.compactMap { item -> String? in
            guard let id, let group = work.goals.groups[item.id], item.state == .open || item.state == .running,
                  let key = work.goals.step(in: item.id, conversation: id),
                  let step = group.steps.first(where: { $0.stepID == key }),
                  ["在办","执行中","处理中","进行中","待验","待验收","修改中","running","working"].contains(step.status)
            else { return nil }
            return step.title
        }
        let owner = person ?? task.map { SourceStyle.label($0.source, id: $0.id) } ?? link.map { SourceStyle.label($0.source, id: $0.id) }
        let active = lines.filter { !$0.isOver }
        let current = active.count == 1 ? active.first : nil
        var action = ConversationLabel.action(person: person, question: question, topic: task?.topicLabel,
                        step: lane != .answers && steps.count == 1 ? steps.first : nil,
                        current: lane == .answers ? nil : current?.shortTitle, fallback: subject)
        if let current, action == current.item.title, lane == .running,
           let phrase = work.wording[current.id]?.phase, !phrase.isEmpty { action = phrase }
        return ConversationCard(person: owner, action: action, task: task, lane: lane, lines: lines,
                                hint: [question, subject].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"),
                                onWork: { showWork($0, from: id) }, onOpen: onOpen, onTick: onTick)
    }

    @ViewBuilder
    private func recentSection(_ answers: [AgentTask], alongside current: Set<String>) -> some View {
        if !answers.isEmpty {
            HStack(spacing: 6) {
                disclosure(Lane.answers.badgeTitle, count: answers.count, isOpen: $showRecent, lane: .answers)
                if showRecent && answers.count > 3 {
                    Button { inbox.markRead(answers) } label: {
                        PanelText("全部已读").foregroundStyle(colors.muted).fixedSize().frame(height: 24)
                    }.buttonStyle(.plain)
                }
            }
            if showRecent {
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

    @State private var associations: [String: [String]] = [:]

    private func refreshDirectory() {
        var titles: [String: [String]] = [:]
        let items = work.items.filter { !work.goals.registered || work.goals.groups[$0.id] != nil }
        for item in items.sorted(by: { ($0.state == .done ? 1 : 0) < ($1.state == .done ? 1 : 0) }) {
            let title = TaskBrief.Line(item: item, wording: work.wording[item.id]).shortTitle
            for link in work.conversations(of: item) {
                let id = WorkLink.canonical(link.id)
                if titles[id]?.contains(title) != true { titles[id, default: []].append(title) }
            }
        }
        associations = titles
    }

    private func filtered(_ group: SourceCategory) -> [Conversation] {
        let words = query.split(separator: " ")
        return library.conversations.filter { c in
            guard group.includes(c.source), c.forReader else { return false }
            let fields = [c.title, c.seat ?? ""] + (associations[WorkLink.canonical(c.id)] ?? [])
            return words.allSatisfy { word in fields.contains { $0.localizedCaseInsensitiveContains(word) } }
        }
    }

    private var everyConversation: some View {
        let found = filtered(category)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                PanelIcon(.search).foregroundStyle(colors.muted)
                field("搜索对话或任务", text: $query)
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
                            ConversationLine(conversation: conversation, tasks: associations[WorkLink.canonical(conversation.id)] ?? [], timeFormat: group.timeFormat) {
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

    // MARK: Single composer

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField("", text: text, prompt: Text(prompt).foregroundColor(colors.muted), axis: .vertical)
            .font(.system(size: 13.5))
            .foregroundColor(colors.ink)
            .tint(colors.ink)
            .textFieldStyle(.plain)
            .accessibilityLabel(prompt)
    }

    private var composer: some View {
        let empty = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            if !feedback.isEmpty {
                Text(feedback).font(.system(size: 14)).foregroundStyle(colors.ink).lineLimit(2)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("", text: $prompt, prompt: Text(ideas.current.question)
                        .foregroundColor(Color.gray.opacity(0.72)), axis: .vertical)
                    .font(.system(size: 13.5)).foregroundColor(colors.ink).tint(colors.ink)
                    .textFieldStyle(.plain)
                    .focused($editingPrompt)
                    .accessibilityLabel("和狸奴说点什么…")
                    .accessibilityHint("按 Tab 补全，回车发送")
                    .help("Tab 补全，回车发送")
                    .background(CatInputBridge(hint: ideas.current.question, draft: prompt, submit: submit))
                    .onReceive(store.$tasks) { _ in
                        guard route.visiting, prompt.isEmpty, !editingPrompt, Date() >= ideas.next else { return }
                        ideas.advance()
                    }
                    .lineLimit(1...3)
                    .padding(.horizontal, 12).padding(.vertical, 7).frame(minHeight:36)
                    .panelFrame(colors.card)
                    .onChange(of: prompt) { _ in feedback = "" }
                Button(action: submit) {
                    PanelIcon(.up).frame(width:36, height:36)
                }
                .buttonStyle(PanelButtonStyle(fill: empty ? colors.card : theme.mark, ink: empty ? colors.ink : .white))
                .disabled(empty)
                .keyboardShortcut(.return, modifiers: .command)
                .help("发送 ⌘↩").accessibilityLabel("发送给狸奴")
            }
        }
        .padding(theme.style == .pencil || theme.id == "nai" || theme.id == "otto"
                 ? EdgeInsets(top: 11, leading: 20, bottom: 16, trailing: 22)
                 : EdgeInsets(top: 11, leading: 12, bottom: 11, trailing: 14))
    }

    // Commands stay local. Only a direct, non-command message can opt into a model reply.
    private func submit() {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        route.interacted()
        feedback = ""
        guard text.count <= 2000 else { feedback = "消息最多 2000 字"; return }
        guard !PetNotebook.looksLikeKey(text) else {
            feedback = "像是密钥，没发送也没记下。请在偏好里保存。"; return
        }
        // A prepared scene is inert. It never enters the command parser or a second API call.
        if let idea = ideas.scene?.opening, idea.question == text {
            guard route.onSurprise?(idea) == true else { return }
        } else if !sendOrdinary(text) { return }
        prompt = ""
        ideas.sent(text)
        recordSent(text)
    }

    private func sendOrdinary(_ text: String) -> Bool {
        switch AssistantCommand.run(text) {
        case .show(let phase): route.showAssistant(phase)
        case .tokens(let window):
            TokenTrackerStore.shared.showContacts = false
            previousPage = page
            tokenWindow = window; visit = nil; page = .tokens
        case .added: route.showAssistant(.personal)
        case .unsupported:
            guard !text.hasPrefix("添加待办"), !text.hasPrefix("提醒我 "), !text.hasPrefix("记待办") else {
                feedback = AssistantLocal.shared.error ?? "请检查日期或待办内容"; return false
            }
            guard route.react(to: text) else {
                feedback = "狸奴在休息，动效已暂停"; return false
            }
        }
        return true
    }

    private func recordSent(_ text: String) {
        Task {
            if await PetNotebook.shared.record(text) == nil {
                feedback = "本机记录未能写入"
            }
        }
    }

    // MARK: Actions

    private func follow() {
        visit = nil
        page = route.page
        returnStep = nil
        focus = route.work
        assistantFilter = route.filter
        if route.takeAttention() {
            showRequests = true
            attentionVisit += 1
        }
    }

    private func showWork(_ id: String, from conversation: String? = nil, returningTo step: String? = nil) {
        returnStep = step ?? conversation.flatMap { work.goals.step(in: id, conversation: $0) }
        visit = nil
        assistantFilter = nil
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

enum ConversationLabel {
    static func action(person: String?, question: String?, topic: String?, step: String?,
                       current: String?, fallback: String) -> String {
        let generic = ["正在等待处理","在等你","需要处理","等待处理","未读回答","新回答","未命名对话","正在执行"]
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"·｜|:：—-，。？"))
        for raw in [question, step, topic, current, fallback].compactMap({ $0 }) {
            var text = raw.trimmingCharacters(in: trim)
            for part in [person ?? "", "请帮我","请确认","请你","请把","我需要你","正在","继续推进","进一步","帮我","关于"] where !part.isEmpty && text.hasPrefix(part) && text.count > part.count + 1 {
                text = String(text.dropFirst(part.count)).trimmingCharacters(in: trim)
            }
            guard !text.isEmpty, text != person, !generic.contains(text), !text.hasPrefix("/"),
                  !text.contains("://") else { continue }
            if text.contains("论文") && (text.contains("选题") || text.contains("选出") && text.contains("问题")) { return "论文选题" }
            if text.contains("桌宠") && text.contains("设定图") { return "桌宠设定图" }
            if text.contains("桌宠") && text.contains("用量") { return "桌宠用量榜" }
            if text.contains("未读") && text.contains("运行") { return "运行与未读" }
            if text.count <= 11 { return text }
            let pieces = text.split(whereSeparator: { "，、。｜|；：:（(\n".contains($0) })
            if let head = pieces.first, head.count >= 3 && head.count <= 11 { return String(head) }
            if raw == step && (topic?.count ?? 99) <= 10 { continue }
            return String(text.prefix(10)).trimmingCharacters(in: trim) + "…"
        }
        return question == nil ? "对话" : "待确认"
    }

    static func duration(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0, seconds < 315_360_000 else { return nil }
        let minutes = Int(seconds) / 60
        if minutes < 1 { return "\(max(1,Int(seconds))) 秒" }
        if minutes < 60 { return "\(minutes) 分钟" }
        let rest = minutes % 60
        return "\(minutes / 60) 小时" + (rest == 0 ? "" : " \(rest) 分")
    }
}

private struct ConversationCard: View {
    @Environment(\.panelTheme) private var theme
    let person: String?
    let action: String
    let task: AgentTask?
    let lane: Lane
    let lines: [TaskBrief.Line]
    let hint: String
    let onWork: (String) -> Void
    let onOpen: (() -> Void)?
    let onTick: () -> Void
    @State private var expanded = false

    @ViewBuilder private var elapsed: some View {
        if lane == .running, let start = TimeText.date(task?.startedAt) {
            TimelineView(.periodic(from: .now, by: 1)) { clock in
                if let text = ConversationLabel.duration(clock.date.timeIntervalSince(start)) {
                    Text(text).accessibilityLabel("已运行 \(text)")
                }
            }
        } else if let ms = task?.durationMs, ms > 0, let text = ConversationLabel.duration(Double(ms) / 1000) {
            Text(text).accessibilityLabel("用时 \(text)")
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            PanelCheckbox(isOn: false, label: lane == .answers ? "标为已读" : "标为已处理", action: onTick)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Button { onOpen?() } label: {
                    HStack(spacing: 8) {
                        if let person, !person.isEmpty, person != action {
                            Text(person).font(.system(size: 15, weight: .semibold))
                                .lineLimit(1).layoutPriority(1)
                            Rectangle().fill(theme.colors.muted.opacity(0.43)).frame(width: 1, height: 14)
                        }
                        Text(action).font(.system(size: 14, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 0)
                        elapsed.font(.system(size: 13, weight: .medium)).monospacedDigit()
                            .foregroundStyle(theme.colors.muted).fixedSize()
                    }
                    .foregroundStyle(theme.colors.ink)
                    .frame(maxWidth: .infinity, minHeight: 21, alignment: .leading)
                    .contentShape(Rectangle())
                }.buttonStyle(DeskLinkStyle()).disabled(onOpen == nil).help(hint)
                if let first = lines.first {
                    HStack(spacing: 5) {
                        taskLink(first)
                        if lines.count > 1 {
                            Button { expanded.toggle() } label: {
                                HStack(spacing: 4) {
                                    Text("+\(lines.count-1)").monospacedDigit()
                                    PanelIcon(.down).rotationEffect(.degrees(expanded ? 180 : 0)).frame(width: 14, height: 12)
                                }.padding(.horizontal, 4).frame(height: 20).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel(expanded ? "收起其他任务" : "展开其他任务")
                        }
                    }
                    if expanded { ForEach(lines.dropFirst()) { taskLink($0) } }
                }
            }
        }
        .font(.system(size: 13)).foregroundStyle(theme.colors.muted)
        .padding(.horizontal, 11).padding(.vertical, 9)
        .panelFrame(theme.colors.card, lifted: true, depth: 2)
    }

    private func taskLink(_ line: TaskBrief.Line) -> some View {
        Button { onWork(line.id) } label: {
            Text(line.item.title).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                .contentShape(Rectangle())
        }.buttonStyle(DeskLinkStyle()).help(line.item.title)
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
    let tasks: [String]
    let timeFormat: String
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 9) {
                    if let name = conversation.seat, !conversation.title.contains(name) {
                        Text(name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(theme.colors.ink).fixedSize()
                    }
                    Text(conversation.title).font(.system(size: 13.5, weight: .medium)).lineLimit(1).foregroundStyle(theme.colors.ink)
                    Spacer(minLength: 0)
                    if let time = conversation.updatedAt {
                        PanelText(TimeText.format(time, timeFormat)).fixedSize().foregroundStyle(theme.colors.muted)
                    }
                }
                if let first = tasks.first, first != conversation.title || tasks.count > 1 {
                    Text(tasks.joined(separator: " · ")).font(.system(size: 13)).lineLimit(1).foregroundStyle(theme.colors.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(conversation.destination == nil)
        .help(([conversation.title] + tasks).joined(separator: "\n"))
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

/// The panel forwards unmodified keys only to the editor over this particular field.
/// Keep native editing, undo, pasting, IME candidate selection and focus traversal.
@MainActor protocol CatInputHost: AnyObject {
    var catInput: CatInputAnchor? { get set }
}

final class CatInputAnchor: NSView {
    var hint = ""
    var draft = ""
    var submit: (() -> Void)?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        (window as? CatInputHost)?.catInput = self
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let host = window as? CatInputHost, host.catInput === self { host.catInput = nil }
        super.viewWillMove(toWindow: newWindow)
    }
    func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, [48, 36, 76].contains(event.keyCode),
              event.modifierFlags.intersection([.option,.command,.shift,.control]).isEmpty,
              let window, window.isVisible, !isHiddenOrHasHiddenAncestor,
              let editor = window.firstResponder as? NSTextView, editor.isEditable,
              !editor.hasMarkedText(), editor.string == draft,
              convert(bounds, to: nil).intersects(editor.convert(editor.visibleRect, to: nil)) else { return false }
        if event.keyCode == 48 {
            guard draft.isEmpty, !hint.isEmpty, !event.isARepeat else { return false }
            editor.insertText(hint, replacementRange: editor.selectedRange())
        } else {
            guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !event.isARepeat else { return false }
            submit?()
        }
        return true
    }
}

private struct CatInputBridge: NSViewRepresentable {
    let hint: String
    let draft: String
    let submit: () -> Void
    func makeNSView(context: Context) -> CatInputAnchor { CatInputAnchor() }
    func updateNSView(_ view: CatInputAnchor, context: Context) {
        view.hint = hint
        view.draft = draft
        view.submit = submit
    }
}
