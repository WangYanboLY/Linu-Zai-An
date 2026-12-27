import Foundation

// 把任务单快照和已核实的变更合成桌面显示的任务层级。
// 只在内存里投影：不写磁盘，不发通知，也不改动传入的数据。

/// 一份任务单快照。
struct GoalSheet: Decodable, Equatable {
    var goals: [GoalGroup] = []

    /// 不是任务单、读不懂时返回 nil。单个坏条目只丢它自己。
    static func decode(_ data: Data) -> GoalSheet? {
        try? JSONDecoder().decode(GoalSheet.self, from: data)
    }

    /// 合成当前的任务层级。没有变更时也照样去重和校验。
    func project(_ changes: [GoalChange]) -> [GoalGroup] {
        let proven = Dictionary(grouping: changes.provenInOrder()) { [$0.taskID, $0.stepID] }
        return goals.mergingSameID { $0.merge($1) }.map { goal in
            var group = goal.checked()
            for index in group.steps.indices {
                group.steps[index].apply(proven[[group.taskID, group.steps[index].stepID]] ?? [])
            }
            if group.status.isEmpty { group.status = group.cautiousStatus }
            return group
        }
    }
}

/// 一个大目标，和明确登记在它名下的步骤。
struct GoalGroup: Decodable, Equatable, Identifiable {
    var taskID = ""
    var title = ""
    var status = ""
    var deliverable = ""
    var doneWhen = ""
    var steps: [GoalStep] = []

    var id: String { taskID }

    /// 本组登记的任务号和步骤号。
    var memberIDs: [String] { ([taskID] + steps.map(\.stepID)).withoutRepeats() }

    /// 本组各步已证的对话。
    var conversationIDs: [String] { steps.flatMap(\.conversationIDs).withoutRepeats() }

    /// 从成员号查大任务号。同一个号出现在不止一个大任务里，说不清归谁，就不收。
    static func ownerMap(_ groups: [GoalGroup]) -> [String: String] {
        var owners: [String: Set<String>] = [:]
        for group in groups where !group.taskID.isEmpty {
            for member in group.memberIDs {
                owners[member, default: []].insert(group.taskID)
            }
        }
        return owners.compactMapValues { $0.count == 1 ? $0.first : nil }
    }
}

/// 大目标下的一步。同一步可以有多人认领、多个对话。
struct GoalStep: Decodable, Equatable, Identifiable {
    var taskID = ""
    var stepID = ""
    var title = ""
    var status = ""
    var claimants: [String] = []
    var conversationIDs: [String] = []
    var evidence: [String] = []
    var deliverable = ""
    var doneWhen = ""

    /// 投影之后在组内唯一。
    var id: String { stepID }
}

/// 对某一步的一次认领（claim）或交件（deliver）。
struct GoalChange: Decodable, Equatable {
    var taskID = ""
    var stepID = ""
    var kind = ""
    var actor = ""
    var conversationID = ""
    var at = ""
    var evidence = ""
    var verified = false
    var deliverable = ""

    /// 读 JSON 数组。读不出的条目略过，整体不是数组时返回空数组。
    static func decode(_ data: Data) -> [GoalChange] {
        (try? JSONDecoder().decode([GoalEntry<GoalChange>].self, from: data))?.compactMap(\.value) ?? []
    }
}

// MARK: - 状态

/// 状态说到哪一步，只用来比较先后；显示的始终是原单的文字。
private enum GoalStage: Int, Comparable {
    case open, working, delivered, accepted

    init(_ status: String) {
        switch status {
        case "", "待领", "待认领", "派出", "已派出": self = .open
        case "待验", "待验收", "验收中", "已交", "已交件", "已交付": self = .delivered
        case "已验", "已验收", "验收通过", "完成", "已完成", "办结", "已办结", "结案", "已结案", "归档", "已归档":
            self = .accepted
        default: self = .working  // 在办，以及没见过的说法
        }
    }

    static func < (left: GoalStage, right: GoalStage) -> Bool { left.rawValue < right.rawValue }

    /// 同号两条记录的状态不一致时，取进展较少的。
    static func lessAdvanced(_ first: String, _ second: String) -> String {
        if first.isEmpty || second.isEmpty { return first.filled(by: second) }
        return GoalStage(second) < GoalStage(first) ? second : first
    }
}

private extension GoalGroup {
    /// 原单没写总阶段时，按各步作保守显示。步骤全验过，也不等于大目标已验。
    var cautiousStatus: String {
        let stages = steps.map { GoalStage($0.status) }
        guard let lowest = stages.min(), let highest = stages.max() else { return "" }
        if highest < .accepted, steps.allSatisfy({ $0.status == steps[0].status }) { return steps[0].status }
        if lowest >= .delivered { return "待验" }
        return highest == .open ? "待领" : "在办"
    }
}

// MARK: - 去重和校验

private extension String {
    func filled(by other: String) -> String { isEmpty ? other : self }
}

private extension Array where Element == String {
    /// 去掉空项和重复，先后不变。
    func withoutRepeats() -> [String] {
        var seen: Set<String> = [""]
        return filter { seen.insert($0).inserted }
    }
}

private extension Array where Element: Identifiable, Element.ID == String {
    /// 同号的并成一条，位置照第一次出现。没有编号的无从归属，不收。
    func mergingSameID(_ merge: (inout Element, Element) -> Void) -> [Element] {
        var result: [Element] = []
        var places: [String: Int] = [:]
        for item in self where !item.id.isEmpty {
            if let place = places[item.id] {
                merge(&result[place], item)
            } else {
                places[item.id] = result.count
                result.append(item)
            }
        }
        return result
    }
}

// 同号记录合并时，文字以先登记的为准，缺了才用后一条；人、对话和证据都保留。
private extension GoalGroup {
    mutating func merge(_ other: GoalGroup) {
        title = title.filled(by: other.title)
        status = GoalStage.lessAdvanced(status, other.status)
        deliverable = deliverable.filled(by: other.deliverable)
        doneWhen = doneWhen.filled(by: other.doneWhen)
        steps += other.steps
    }

    /// 写明属于别的大任务的步骤不收，其余同号合并。
    func checked() -> GoalGroup {
        var group = self
        group.steps = steps.filter { $0.taskID.isEmpty || $0.taskID == taskID }
            .mergingSameID { $0.merge($1) }
            .map { $0.checked(in: taskID) }
        return group
    }
}

private extension GoalStep {
    mutating func merge(_ other: GoalStep) {
        title = title.filled(by: other.title)
        status = GoalStage.lessAdvanced(status, other.status)
        claimants += other.claimants
        conversationIDs += other.conversationIDs
        evidence += other.evidence
        deliverable = deliverable.filled(by: other.deliverable)
        doneWhen = doneWhen.filled(by: other.doneWhen)
    }

    /// 在办或派出却没有人认领的，仍是待领；待领或派出却已有人认领的，就是在办。
    func checked(in taskID: String) -> GoalStep {
        var step = self
        step.taskID = taskID
        step.claimants = claimants.withoutRepeats()
        step.conversationIDs = conversationIDs.withoutRepeats()
        step.evidence = evidence.withoutRepeats()
        if status == "在办" || (!status.isEmpty && GoalStage(status) == .open) {
            step.status = step.claimants.isEmpty ? "待领" : "在办"
        }
        return step
    }
}

// MARK: - 变更

private extension Array where Element == GoalChange {
    /// 已核实的认领和交件，按发生先后排列；同时发生的，认领在交件之前。
    /// 点名、转述之类不收；没有当事人、证据或可读时间的，核不清也排不了先后，也不收。
    func provenInOrder() -> [GoalChange] {
        let whole = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)
        var timed: [(when: Date, rank: Int, place: Int, change: GoalChange)] = []
        for (place, change) in enumerated()
        where change.verified && !change.actor.isEmpty && !change.evidence.isEmpty {
            guard let rank = ["claim", "deliver"].firstIndex(of: change.kind),
                  let when = whole.date(from: change.at) ?? fractional.date(from: change.at)
            else { continue }
            timed.append((when, rank, place, change))
        }
        return timed.sorted { ($0.when, $0.rank, $0.place) < ($1.when, $1.rank, $1.place) }.map { $0.change }
    }
}

private extension GoalStep {
    /// 依次记下本步的认领和交件。状态只往前走，已验的不再动。
    mutating func apply(_ changes: [GoalChange]) {
        guard GoalStage(status) < .accepted else { return }
        let recorded = Set(evidence)  // 快照里已有的证据
        for (place, change) in changes.enumerated() {
            let stage = GoalStage(status)
            if change.kind == "claim" {
                if stage == .open || (stage == .working && !claimants.contains(change.actor)) { status = "在办" }
                claimants = (claimants + [change.actor]).withoutRepeats()
            } else {
                // 只收认领人自己交的。快照已记下这次交件，或本人在这之后的变更，
                // 就以快照的状态为准，免得退回的又变成待验。
                let settled = changes[place...].contains { $0.actor == change.actor && recorded.contains($0.evidence) }
                guard claimants.contains(change.actor), !settled else { continue }
                if stage < .delivered { status = "待验" }
                deliverable = change.deliverable.filled(by: deliverable)
            }
            conversationIDs = (conversationIDs + [change.conversationID]).withoutRepeats()
            evidence = (evidence + [change.evidence]).withoutRepeats()
        }
    }
}

// MARK: - 解析

/// 数组里的一条；读不出时为空，不连累其余。
private struct GoalEntry<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) {
        value = try? Value(from: decoder)
    }
}

// 缺项、null 或类型不对，都当没有写。首尾空白不算内容。
private extension KeyedDecodingContainer {
    func writtenText(_ key: Key) -> String {
        ((try? decode(String.self, forKey: key)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func writtenTexts(_ key: Key) -> [String] {
        readable(String.self, key).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    func readable<Value: Decodable>(_ type: Value.Type, _ key: Key) -> [Value] {
        (try? decode([GoalEntry<Value>].self, forKey: key))?.compactMap(\.value) ?? []
    }
}

extension GoalSheet {
    private enum Field: String, CodingKey {
        case goals
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        let entries = try fields.decodeIfPresent([GoalEntry<GoalGroup>].self, forKey: .goals) ?? []
        self.init(goals: entries.compactMap(\.value))
    }
}

extension GoalGroup {
    private enum Field: String, CodingKey {
        case taskID = "task_id", title, status, deliverable, doneWhen = "done_when", steps
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        self.init(
            taskID: fields.writtenText(.taskID),
            title: fields.writtenText(.title),
            status: fields.writtenText(.status),
            deliverable: fields.writtenText(.deliverable),
            doneWhen: fields.writtenText(.doneWhen),
            steps: fields.readable(GoalStep.self, .steps)
        )
    }
}

extension GoalStep {
    private enum Field: String, CodingKey {
        case taskID = "task_id", stepID = "step_id", title, status, claimants
        case conversationIDs = "conversation_ids", evidence, deliverable, doneWhen = "done_when"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        self.init(
            taskID: fields.writtenText(.taskID),
            stepID: fields.writtenText(.stepID),
            title: fields.writtenText(.title),
            status: fields.writtenText(.status),
            claimants: fields.writtenTexts(.claimants),
            conversationIDs: fields.writtenTexts(.conversationIDs),
            evidence: fields.writtenTexts(.evidence),
            deliverable: fields.writtenText(.deliverable),
            doneWhen: fields.writtenText(.doneWhen)
        )
    }
}

extension GoalChange {
    private enum Field: String, CodingKey {
        case taskID = "task_id", stepID = "step_id", kind, actor
        case conversationID = "conversation_id", at, evidence, verified, deliverable
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        self.init(
            taskID: fields.writtenText(.taskID),
            stepID: fields.writtenText(.stepID),
            kind: fields.writtenText(.kind),
            actor: fields.writtenText(.actor),
            conversationID: fields.writtenText(.conversationID),
            at: fields.writtenText(.at),
            evidence: fields.writtenText(.evidence),
            verified: (try? fields.decode(Bool.self, forKey: .verified)) ?? false,
            deliverable: fields.writtenText(.deliverable)
        )
    }
}
