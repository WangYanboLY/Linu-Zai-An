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
    let highlights: [Line]
    let topics: [TopicGroup]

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
        topics = WorkTopic.sections(shortlist.current)
        highlights = topics.compactMap { $0.lines.first }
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
        var wording: GoalWording? = nil
        var topic: WorkTopic { wording.flatMap { WorkTopic(rawValue: $0.topic) } ?? .of(item) }
        var shortTitle: String {
            wording?.title ?? WorkTopic.caption(item)
        }
        var plainPhase: String {
            if let asked { return asked }
            if let text = wording?.phase, !text.isEmpty { return text }
            if item.stage.contains("改判") || item.stage == "正在核对关键证据" { return "核对关键证据" }
            if item.stage == "待接线和实机验证" { return "待接入和实测" }
            if item.stage.contains("两种架构都待实机验证") { return "待两种架构实测" }
            if item.stage.contains("长对话漏标") && item.stage.contains("误报") { return "排查漏报和误报" }
            if item.stage.contains("等可用测试桌面") { return "等测试环境" }
            if item.id.hasPrefix("goal:"), !item.stage.isEmpty, !item.stage.contains("%"), !item.stage.contains("％") {
                let clauses = item.stage.split(whereSeparator: { "，。；\n".contains($0) }).map(String.init)
                if let action = clauses.last, clauses.count > 1,
                   ["等","待","未","另"].contains(where:action.hasPrefix), action.count <= 12 { return action }
                if let clause = clauses.first, clause.count <= 12 { return clause }
            }
            return phase ?? Self.short(item.stage) ?? state
        }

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
            return plainPhase
        }

        /// For a screen reader, which cannot see the color behind the line.
        var spoken: String {
            [shortTitle, plainPhase, count == nil ? nil : progress].compactMap { $0 }.joined(separator: "，")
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
                .map { Line(item: $0, call: calls[$0.id], wording: work.wording[$0.id]) }.sorted {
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
    var onPlay: () -> Void = {}

    var body: some View {
        let brief = TaskBrief(tasks: store.tasks, work: work, inbox: inbox, resolutions: resolutions)
        let isSelected = entrance.state.selected == .card
        TaskCard(theme: look.panelTheme, brief: brief, isSelected: isSelected, isHovered: entrance.isCardHovered, away: entrance.trick?.hasToy == true)
            .frame(width: PetPlacement.cardSize.width, height: PetPlacement.cardSize.height)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("当前任务 \(brief.taskCount) 个，待看 \(brief.unread)，需要处理 \(brief.attention)")
            .accessibilityValue(isSelected ? "已展开" : "已收起")
            .accessibilityHint(brief.entries.first.map { "\($0.status)，\($0.title)" + ($0.note.map { "，\($0)" } ?? "") } ?? "")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, onPress)
            .accessibilityAction(named: "陪狸奴玩", onPlay)
    }
}

// MARK: Desk object and quick view

struct TaskCard: View {
    let theme: PanelTheme
    let brief: TaskBrief
    let isSelected: Bool
    let isHovered: Bool
    var away = false

    var body: some View {
        DeskToken(theme: theme, count: brief.taskCount, hovering: isHovered, pinned: isSelected)
            .opacity(away ? 0 : 1)
    }
}

/// A reading order only. Neither topic nor folder is evidence that two jobs are the same.
enum WorkTopic: String, CaseIterable, Identifiable {
    case research = "科研", pet = "桌宠", system = "系统", creative = "创作", other = "其他"
    var id: String { rawValue }
    // 百套配色 012 百人一首 · MetBrewer Hokusai1. Keep hue stable between views.
    var pigment: UInt32 {
        switch self {
        case .research: return 0x224B5E
        case .pet: return 0xDF7E66
        case .system: return 0x94B594
        case .creative: return 0xEDC775
        case .other: return 0x6D2F20
        }
    }
    var color: Color { Color(hex: pigment) }
    func paper(_ theme: PanelTheme, _ strength: CGFloat) -> Color {
        PanelTheme.mix(theme.colors.card, theme.id == "otto" ? 0x000000 : pigment,
                       by: strength * (theme.id == "otto" ? 0.35 : 1))
    }
    static func of(_ item: WorkItem) -> Self {
        let number = (item.number ?? item.id).lowercased().split(separator: ":").last.map(String.init) ?? ""
        if number.hasPrefix("tj-pet") { return .pet }
        let text = item.title.lowercased()
        func matches(_ words: [String]) -> Bool { words.contains { text.contains($0) } }
        if number.hasPrefix("pet-") || matches(["桌宠","agent pet","agentpet","奶龙","捉宠"]) { return .pet }
        if number.hasPrefix("paper-") || matches(["研究","科研","论文","定理","推导","证明","理论","实验","数学","模型训练","推理加速","文献","审稿","bci","alignment","rlhf","架构搜索","数据集","收敛","算法"]) { return .research }
        if matches(["创作","写作","插图","海报","排版","封面","读书","拍摄","版式","母版","字体","视频","剪辑","文章","公众号","短片","展览"]) { return .creative }
        if matches(["系统","公开板","后台接活","调度","权限","派办","交接","留言板","内阁","审计","入职","用量","配额","进度表","通知","席位","流程","上下文","协作","名册","同步","备份","自动化","工具链","队列","编译","工作流","aisys"]) { return .system }
        return .other
    }

    static func caption(_ item: WorkItem) -> String {
        var title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.contains("论文") && (title.contains("选题") || title.contains("选出") && title.contains("问题")) { return "论文选题" }
        // A display alias is tied to the actual wording, never to a reusable work number.
        if title.contains("桌宠") && title.contains("运行对话") { return "桌宠对话状态" }
        if title.contains("未知收益函数") && title.contains("决策") { return "未知收益下的决策" }
        if title.contains("桌宠") && title.contains("运行") && title.contains("未读") { return "运行和未读提醒" }
        if title.contains("Windows") && (title.contains("桌宠验证") || title.contains("实机") && title.contains("发布")) { return "Win 版验证" }
        if title.contains("后台接活") && title.contains("不抢前台") { return "后台接单" }
        if title.contains("母版") && title.contains("字体") { return "沿用母版样式" }
        if title.contains("账号") && title.contains("用量") { return "账号用量分配" }
        if title.contains("口述短片") { return title.replacingOccurrences(of:"制作",with:"") }
        if title.contains("公开板") && title.contains("收取") { return "留言板收件" }
        if title.contains("文档") && title.contains("版式") { return "统一文档版式" }
        if title.contains("桌宠") && title.contains("用量") { return "桌宠用量榜" }
        if title.contains("任务") && title.contains("归并") { return "任务归并" }
        for lead in ["请帮我","请你","请把","关于","继续推进","继续完成","请","优化一下"] where title.hasPrefix(lead) && title.count > lead.count + 3 {
            title = String(title.dropFirst(lead.count))
        }
        if let part = title.split(whereSeparator: { "，。；（：|｜\n".contains($0) }).first,
           part.count >= 4 && title.count > 13 { title = String(part) }
        return title.count > 13 ? String(title.prefix(12)) + "…" : title
    }

    static func sections(_ lines: [TaskBrief.Line]) -> [TopicGroup] {
        var index: [WorkTopic: Int] = [:]
        var groups: [TopicGroup] = []
        for line in lines {
            let topic = line.topic
            if let i = index[topic] { groups[i].lines.append(line) }
            else { index[topic] = groups.count; groups.append(TopicGroup(topic: topic, lines: [line])) }
        }
        return groups
    }
}

struct TopicGroup: Identifiable, Equatable {
    let topic: WorkTopic
    var lines: [TaskBrief.Line]
    var id: String { topic.id }
}

struct TopicMark: View {
    @Environment(\.panelTheme) var theme
    let topic: WorkTopic
    var body: some View {
        DeskHeading(title: topic.rawValue)
            .environment(\.deskReading, false)
            .fixedSize()
            .frame(width: 50, height: 28)
            .foregroundStyle(theme.colors.ink)
            .background {
                let fill = topic.paper(theme, topic == .research || topic == .other ? 0.27 : 0.62)
                if theme.style == .pixel { PixelBox().fill(fill) }
                else { PanelBox(theme.style, .control, themeID: theme.id).fill(fill) }
            }
    }
}

/// The title and phase occupy the same columns on the desk and inside the panel.
private struct TopicLine: View {
    @Environment(\.panelTheme) var theme
    let line: TaskBrief.Line
    private var number: some View {
        Text(line.progress).font(.system(size: 14, weight: .semibold)).monospacedDigit().fixedSize()
    }
    private var phase: some View {
        PanelText(line.plainPhase, limit: 2).foregroundStyle(theme.colors.ink.opacity(0.79))
    }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                PanelText(line.shortTitle, bold: true, limit: 1).fixedSize()
                Spacer(minLength: 0)
                phase.fixedSize()
                if line.count != nil { number }
            }
            HStack(spacing: 7) {
                VStack(alignment: .leading, spacing: 3) {
                    PanelText(line.shortTitle, bold: true, limit: 2)
                    phase
                }
                Spacer(minLength: 0)
                if line.count != nil { number }
            }
        }
        .foregroundStyle(theme.colors.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct TopicDeck: View {
    @Environment(\.panelTheme) private var theme
    let group: TopicGroup
    let expanded: Bool
    let toggle: () -> Void
    var body: some View {
        if let first = group.lines.first {
            let layers = expanded ? 0 : min(group.lines.count - 1, 2)
            let amount = expanded ? 0 : CGFloat(first.item.fraction ?? 0)
            Button(action: toggle) {
                HStack(spacing: 9) {
                    TopicMark(topic: group.topic)
                    if expanded {
                        PanelText("\(group.lines.count)").foregroundStyle(theme.colors.muted)
                        Spacer()
                    } else { TopicLine(line: first) }
                    PanelIcon(.down).rotationEffect(.degrees(expanded ? 180 : 0)).frame(width: 14, height: 14)
                        .foregroundStyle(theme.colors.muted)
                }
                .padding(.leading, 9).padding(.trailing, 12).padding(.vertical, expanded ? 6 : 9)
                .frame(maxWidth: .infinity, minHeight: expanded ? 40 : 50)
                .panelFrame(group.topic.paper(theme, 0.055 + 0.18 * amount), lifted: layers == 0, depth: 2)
                .background {
                    ForEach((1...2).reversed().filter { $0 <= layers }, id: \.self) { i in
                        Color.clear.panelFrame(group.topic.paper(theme, 0.20 + 0.10 * CGFloat(i)), lifted: i == layers, depth: 2)
                            .padding(.horizontal, 6 * CGFloat(i)).offset(y: 6 * CGFloat(i))
                    }
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .padding(.bottom, CGFloat(layers) * 6 + 2)
                .help(first.item.title)
                .accessibilityLabel(group.topic.rawValue + "，" + first.spoken)
                .accessibilityValue(expanded ? "已展开" : "已折叠")
        }
    }
}

struct TaskPreview: View {
    @StateObject private var summary = DispatchSummary.shared
    let theme: PanelTheme
    let brief: TaskBrief

    var expanded = Set<String>()
    var toggle: (String) -> Void = { _ in }
    var select: (String) -> Void = { _ in }

    private var content: some View {
        VStack(alignment: .leading, spacing: 9) {
            if brief.topics.isEmpty {
                HStack(spacing: 9) {
                    DeskSymbol(kind: .checklist, selected: false)
                    PanelText("没有在办的任务")
                }.padding(.vertical, 8)
            }
            ForEach(brief.topics) { original in
                let section = TopicGroup(topic: original.topic, lines: original.lines.map { $0.displaying(summary.detail($0.item.number)) })
                let open = expanded.contains(section.id)
                TopicDeck(group: section, expanded: open) { toggle(section.id) }
                if open {
                    ForEach(section.lines) { line in
                        Button { select(line.id) } label: {
                            Row(line: line)
                        }.buttonStyle(.plain).help(line.item.title)
                    }
                }
            }
        }.padding(.vertical, 4)
    }

    var body: some View {
        InkLeaf(theme: theme) {
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                ScrollView { content }.frame(height: 392)
            }.frame(maxHeight: 392)
        }
        .frame(width: 346)
        .onAppear { summary.refresh() }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The name of a task and one place for its progress, drawn the same here and on the page.
    struct Row: View {
        @Environment(\.panelTheme) private var theme
        let line: TaskBrief.Line

        var body: some View {
            TopicLine(line: line)
                .padding(.horizontal, 11).padding(.vertical, 9)
                .panelFrame(line.topic.paper(theme, 0.045 + 0.19 * CGFloat(line.item.fraction ?? 0)))
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.spoken)
        }
    }
}
