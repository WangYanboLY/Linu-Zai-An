import SwiftUI

/// 大目标展开后的明细，嵌在原卡片里。标题、进度和待处理由原卡片显示，这里不重复。
/// 一步一行，短题、经手人、状态各成一列，点开再看交付、完成条件和对话。整组标准和已验收的步骤收在最下面。
struct GoalDetails: View {
    private let group: GoalGroup
    private let returnStep: String?
    private let conversation: (String, String) -> AnyView?

    /// 可以展开的部分。都记着属于哪个大目标，同一个视图换了目标也不会串。
    private enum Part: Hashable {
        case standard(goal: String)
        case step(WorkStepAnchor)
        case accepted(goal: String)
    }

    @State private var opened: Set<Part>
    /// 已经为它展开过的回跳步骤。
    @State private var followed: WorkStepAnchor?

    /// returnStep 是要回到的步骤号，初次出现和变更时自动展开这一步；nil 或本组没有的步骤不起作用。
    /// conversation 按对话编号和步骤号取可跳转的一行，取不到的不显示。
    init(group: GoalGroup, returnStep: String?, conversation: @escaping (String, String) -> AnyView?) {
        self.group = group
        self.returnStep = returnStep
        self.conversation = conversation
        let arrival = Self.arrival(at: returnStep, in: group)
        _opened = State(initialValue: arrival?.parts ?? [])
        _followed = State(initialValue: arrival?.anchor)
    }

    /// 不回跳、也不必区分步骤时的简便写法。
    init(group: GoalGroup, conversation: @escaping (String) -> AnyView?) {
        self.init(group: group, returnStep: nil) { id, _ in conversation(id) }
    }

    var body: some View {
        let rows = group.steps.enumerated().map { index, step in
            Row(
                number: index + 1, step: step, title: Self.withoutFolders(step.title),
                people: step.claimants.joined(separator: "、"), status: Self.withoutFolders(step.status)
            )
        }
        // 每行都拿这几条量短题、经手人、状态的列宽。短题多量一个字，给展开记号留地方；
        // 最后一条是经手人一列至少要留的宽度，三个字的名字带顿号。
        let widest = [rows.map { $0.title + "\u{A0}口" }, rows.map(\.people), rows.map(\.status)].map(Self.longest) + ["口口口口"]
        let accepted = rows.filter(\.step.isAccepted)
        let unfinished = rows.filter { !$0.step.isAccepted }
        let standard = Part.standard(goal: group.taskID)
        let finished = Part.accepted(goal: group.taskID)

        VStack(alignment: .leading, spacing: 0) {
            ForEach(unfinished.filter(\.step.isWaiting) + unfinished.filter { !$0.step.isWaiting }) { stepRow($0, widest) }
            if !group.deliverable.isEmpty || !group.doneWhen.isEmpty {
                fold(standard, spoken: "整组标准") { Text(verbatim: "整组标准") + mark(standard) }
                if shown.contains(standard) {
                    details { facts(group.deliverable, group.doneWhen) }
                }
            }
            if !accepted.isEmpty {
                let title = "已验收 \(accepted.count) 步"
                fold(finished, spoken: title) { Text(title) + mark(finished) }
                if shown.contains(finished) {
                    ForEach(accepted) { stepRow($0, widest) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: arrival) { arrival in
            // 执行的可能是变更前的闭包，回跳的步骤只看传进来的新值。
            if let arrival, arrival.anchor != followed { opened.formUnion(arrival.parts) }
            followed = arrival?.anchor
        }
    }

    // MARK: 展开和收起

    private func toggle(_ part: Part) {
        opened = shown.symmetricDifference([part])
    }

    /// 现在展开着的部分。回跳的步骤刚变时当场并入，宿主马上就能滚到它。
    private var shown: Set<Part> {
        guard let arrival, arrival.anchor != followed else { return opened }
        return opened.union(arrival.parts)
    }

    /// 要回到的步骤，和为看到它须展开的部分：它自己；已验收的，还有末行。
    private struct Arrival: Equatable {
        let anchor: WorkStepAnchor
        let parts: Set<Part>
    }

    private var arrival: Arrival? { Self.arrival(at: returnStep, in: group) }

    private static func arrival(at step: String?, in group: GoalGroup) -> Arrival? {
        guard let step = group.steps.first(where: { $0.stepID == step }) else { return nil }
        let anchor = WorkStepAnchor(goal: group.taskID, step: step.stepID)
        return Arrival(anchor: anchor, parts: step.isAccepted ? [.step(anchor), .accepted(goal: group.taskID)] : [.step(anchor)])
    }

    // MARK: 步骤

    private struct Row: Identifiable {
        /// 在原单里的顺序号，换了位置也不变。
        let number: Int
        let step: GoalStep
        /// 三列里给人看的文字。
        let title, people, status: String
        var id: String { step.id }
    }

    private struct Jump: Identifiable {
        let id: String
        let row: AnyView
    }

    @ViewBuilder private func stepRow(_ row: Row, _ widest: [String]) -> some View {
        let step = row.step
        let anchor = WorkStepAnchor(goal: group.taskID, step: step.stepID)
        let jumps = step.conversationIDs.compactMap { id in
            conversation(id, step.stepID).map { Jump(id: id, row: $0) }
        }

        if step.hasText || !jumps.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if step.deliverable.isEmpty && step.doneWhen.isEmpty && jumps.isEmpty {
                    heading(row, widest)
                        .padding(.vertical, 3)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(spoken(row))
                        .id(anchor)
                } else {
                    fold(.step(anchor), spoken: spoken(row)) { heading(row, widest, mark: mark(.step(anchor))) }
                        .id(anchor)
                    // 对话行自己是按钮，放在步骤的按钮外面。
                    if shown.contains(.step(anchor)) {
                        details {
                            facts(step.deliverable, step.doneWhen)
                            ForEach(jumps) { $0.row }
                        }
                    }
                }
            }
        }
    }

    /// 序号、短题、经手人、状态各占一列，状态靠右。没有认领人的，那一格空着。
    private func heading(_ row: Row, _ widest: [String], mark: Text = Text(verbatim: "")) -> some View {
        StepColumns {
            number(row.number)
            Self.cell(row.title) + mark
            Self.cell(Self.unbroken(row.step.claimants))
            Self.cell(row.status)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
            ForEach(widest.indices, id: \.self) { Text(widest[$0]).hidden() }
        }
    }

    private func spoken(_ row: Row) -> String {
        ["\(row.number)", row.title, row.people, row.status].filter { !$0.isEmpty }.joined(separator: "，")
    }

    /// 空的一格放一个空格，行高才跟着宿主的字体，不会有的行高、有的行矮。
    private static func cell(_ text: String) -> Text { Text(text.isEmpty ? "\u{A0}" : text) }

    /// 名字多了在顿号后面折行，三个字以内的名字不拆成两行。
    private static func unbroken(_ names: [String]) -> String {
        names.map { $0.count > 3 ? $0 : $0.map(String.init).joined(separator: "\u{2060}") }.joined(separator: "、")
    }

    /// 估计最宽的三条，一行一条。只量这几条，步骤再多也不慢；万一估错，只是多折一行，各行照样对齐。
    private static func longest(_ texts: [String]) -> String {
        func estimate(_ text: String) -> Double { text.unicodeScalars.reduce(0) { $0 + ($1.isASCII ? 0.6 : 1) } }
        return texts.sorted { estimate($0) > estimate($1) }.prefix(3).joined(separator: "\n")
    }

    // MARK: 版式

    /// 点一下展开、再点收起的一行。展开的内容放在它外面。
    private func fold<Label: View>(_ part: Part, spoken: String, @ViewBuilder label: () -> Label) -> some View {
        Button { toggle(part) } label: {
            label()
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken)
        .accessibilityValue(shown.contains(part) ? "已展开" : "已收起")
    }

    /// 展开记号，紧跟在最后一个字后面。
    private func mark(_ part: Part) -> Text {
        Text(verbatim: "\u{A0}") + Text(Image(systemName: shown.contains(part) ? "chevron.down" : "chevron.right")).quiet()
    }

    /// 序号一列同宽。没有序号时只留出这一列，让展开的内容与短题左对齐。
    private func number(_ number: Int?) -> some View {
        Text(verbatim: "\(group.steps.count)")
            .monospacedDigit()
            .hidden()
            .overlay(alignment: .trailing) {
                if let number {
                    Text(verbatim: "\(number)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
    }

    private func details<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 6) {
            number(nil)
            VStack(alignment: .leading, spacing: 4, content: content)
        }
        .padding(.bottom, 6)
    }

    /// 有内容才成行，各行内容上下对齐。
    @ViewBuilder private func facts(_ deliverable: String, _ doneWhen: String) -> some View {
        let written = [(name: "交付", text: deliverable), (name: "完成条件", text: doneWhen)].filter { !$0.text.isEmpty }
        if !written.isEmpty {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 4) {
                ForEach(written, id: \.name) { fact in
                    GridRow {
                        Text(fact.name)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Text(Self.withoutFolders(fact.text))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    /// 文字里若写了本机文件的完整路径，只显示最后的文件名。
    static func withoutFolders(_ text: String) -> String {
        let root = #"(?<![A-Za-z0-9_.-])(?:file://)?(?:~|/(?:Users|Volumes|private|tmp|var|home|opt))/"#
        let letter = #"[^\s/、，；,;]"#
        // 文件夹名里只认英文词之间的空格，免得把路径后面的话也算进去。
        let space = #"(?<=[A-Za-z0-9])(?<!\.[A-Za-z0-9]{1,5}) (?=[A-Za-z0-9])"#
        return text.replacingOccurrences(
            of: "\(root)(?:(?:\(letter)|\(space))+/)*(\(letter)+)/?", with: "$1", options: .regularExpression
        )
    }
}

/// 一行四列：序号、短题、经手人、状态。后面跟着几条看不见的文字，只用来量后三列要多宽：
/// 每行量的是同样几条，列宽便都一样，各行上下对齐。
private struct StepColumns: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let cells = frames(in: proposal.width, subviews)
        return CGSize(width: cells.map(\.maxX).max() ?? 0, height: cells.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, cell) in zip(subviews, frames(in: bounds.width, subviews)) {
            subview.place(
                at: CGPoint(x: bounds.minX + cell.minX, y: bounds.minY + cell.minY),
                proposal: ProposedViewSize(width: cell.width, height: nil)
            )
        }
    }

    /// 四格的位置和大小，第一行文字的基线对齐。
    private func frames(in total: CGFloat?, _ subviews: Subviews) -> [CGRect] {
        let number = subviews[0].sizeThatFits(.unspecified).width
        let samples = subviews.dropFirst(4).map { $0.sizeThatFits(.unspecified).width }
        let needs = Array(samples.prefix(3))
        // 各列左边的间隔。全组都没有的一列，连间隔也不留。
        let gaps: [CGFloat] = [0, 6, needs[1] > 0 ? 12 : 0, needs[2] > 0 ? 12 : 0]
        let room = total.map { max(0, $0 - number - gaps.reduce(0, +)) }
        let widths = [number] + shared(room, needs, atLeast: min(needs[1], samples[3]))

        let cells = (0..<4).map { subviews[$0].dimensions(in: ProposedViewSize(width: widths[$0], height: nil)) }
        let baseline = cells.map { $0[VerticalAlignment.firstTextBaseline] }.max() ?? 0
        var frames: [CGRect] = [], x: CGFloat = 0
        for (column, cell) in cells.enumerated() {
            x += gaps[column]
            frames.append(CGRect(x: x, y: baseline - cell[VerticalAlignment.firstTextBaseline], width: widths[column], height: cell.height))
            x += widths[column]
        }
        return frames
    }

    /// 装得下就各给所需，多余的都归短题，状态便靠到右边。装不下时按份额分，用不完份额的列先给足，省下的让给别的列。
    private func shared(_ room: CGFloat?, _ needs: [CGFloat], atLeast name: CGFloat) -> [CGFloat] {
        guard let room else { return needs }
        let shares: [CGFloat] = [9, 4, 6]
        var widths = needs, left = room, tight = [0, 1, 2]
        func share(_ column: Int) -> CGFloat { left * shares[column] / tight.reduce(0) { $0 + shares[$1] } }
        while let column = tight.first(where: { needs[$0] <= share($0) }) {
            left -= needs[column]
            tight.removeAll { $0 == column }
        }
        if tight.contains(1), share(1) < name {
            widths[1] = name
            left -= name
            tight.removeAll { $0 == 1 }
        }
        for column in tight { widths[column] = share(column) }
        widths[0] = room - widths[1] - widths[2]
        return widths
    }
}

private extension GoalStep {
    /// 有没有可以给人看的文字。
    var hasText: Bool { !(title + status + claimants.joined() + deliverable + doneWhen).isEmpty }

    /// 写明已经验收。待验、已交件、已完成都不等于验收，不算。
    var isAccepted: Bool { ["已验", "已验收", "验收通过"].contains(status) }

    /// 状态里写明还在等，如待领、待验、等某处答复。待办只是还没做，不算；写明不用等或已等到的也不算，没写的不猜。
    var isWaiting: Bool {
        let waiting = #"(?<![不免]|无需|无须|不用|不必|不再)(?:等(?![到级])|(?<![等接招])待(?!办))"#
        return status.range(of: waiting, options: .regularExpression) != nil
    }
}

private extension Text {
    /// 展开记号用的次要色，深浅随宿主的前景。macOS 13 上只能用系统的次要色。
    func quiet() -> Text {
        if #available(macOS 14.0, *) { return foregroundStyle(.secondary) }
        return foregroundColor(.secondary)
    }
}
