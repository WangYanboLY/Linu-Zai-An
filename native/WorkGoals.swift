import Foundation

struct GoalWording: Codable, Equatable {
    let topic: String
    let title: String
    let phase: String
}
struct PublicGoal: Codable, Equatable {
    let title: String
    let phase: String
}
struct VerifiedCount: Equatable {
    let done: Int
    let total: Int
}

struct WorkStepAnchor: Hashable {
    let goal: String
    let step: String
}

/// Optional, local-only assignment register. The collector and the user's corrections keep their original IDs.
struct WorkGoals: Equatable {
    var registered = false
    var summaries: [String: PublicGoal] = [:]
    var counts: [String: VerifiedCount] = [:]
    var groups: [String: GoalGroup] = [:]
    var owners: [String: String] = [:]
    var phases: [String: String] = [:]
    var waits: [WorkStepAnchor: String] = [:]
    var closed: Set<String> = []
    var codex: Set<String> = []
    var asOf: String?

    static func row(_ task: String) -> String { "goal:" + task }

    /// Show an explicit wait in the status column, without changing the registered status or claimant.
    func details(_ id: String) -> GoalGroup? {
        guard var group = groups[id] else { return nil }
        for index in group.steps.indices {
            let key = WorkStepAnchor(goal: group.taskID, step: group.steps[index].stepID)
            if let wait = waits[key] { group.steps[index].status = wait }
        }
        return group
    }

    func displayID(_ key: String) -> String {
        if groups[key] != nil { return key }
        let number = key.hasPrefix("dispatch:") ? String(key.dropFirst(9)) : key
        return owners[number] ?? key
    }

    func link(_ id: String) -> WorkLink? {
        guard codex.contains(id), UUID(uuidString: id) != nil else { return nil }
        return WorkLink(id: "codex:" + id.lowercased(), source: "Codex", title: "", url: nil)
    }

    /// A conversation card has no return address. Only a unique verified step can supply one.
    func step(in key: String, conversation: String) -> String? {
        guard let group = groups[key] else { return nil }
        let target = WorkLink.canonical(conversation)
        let matches = group.steps.filter { step in
            step.conversationIDs.contains { WorkLink.canonical(link($0)?.id ?? $0) == target }
        }
        return matches.count == 1 ? matches.first?.stepID : nil
    }

    /// Apply old additions/removals per source before gathering navigation links. A step isn't an alias.
    func rows(_ originals: [WorkItem], links: (WorkItem) -> [WorkLink]) -> [WorkItem] {
        guard !groups.isEmpty else { return originals }
        let members = Dictionary(grouping: originals) { displayID($0.id) }
        var rows = originals.filter { groups[displayID($0.id)] == nil }
        let live = Dictionary(originals.flatMap(links).map { (WorkLink.canonical($0.id), $0) },
                              uniquingKeysWith: { a, _ in a })
        for (key, goal) in groups {
            let parts = members[key] ?? []
            var found = Set<String>()
            let verified = goal.conversationIDs.compactMap { id -> WorkLink? in
                let known = link(id)
                return live[WorkLink.canonical(known?.id ?? id)] ?? known
            }
            let conversations = (parts.flatMap(links) + verified).filter { found.insert(WorkLink.canonical($0.id)).inserted }
            rows.append(WorkItem(id: key, number: goal.taskID, project: nil, title: goal.title, owner: nil,
                                 state: closed.contains(key) ? .done : .open, stage: phases[key] ?? goal.status,
                                 completed: counts[key]?.done, total: counts[key]?.total,
                                 updatedAt: parts.compactMap(\.updatedAt).max() ?? asOf, conversations: conversations))
        }
        return rows
    }
}

/// Read the explicit register and the receipts it names. No folder scan, chat access or writes.
final class GoalRegister {
    typealias Object = [String: Any]
    let root: URL
    private let initial: URL?
    private var stamps = [URL: DispatchFile.Stamp]()
    private var latest: Date?
    private var version: Int?
    private struct Term: Equatable {
        let status: String
        let people: Set<String>
        let after: Date
    }
    private var terms = [String: [String: Term]]()
    private var value = WorkGoals()

    init(root: URL, initial: URL? = nil) {
        self.root = root.standardizedFileURL
        self.initial = initial
    }

    // ISO8601DateFormatter can silently roll February 30 into March.
    // Only a valid local receipt can advance a step or set its cutoff.
    /// The public digest is an explicit allowlist. Local titles and evidence stay local.
    static func publicInput(_ goal: Object) -> PublicGoal? {
        guard let digest = goal["public_summary"] as? Object,
              let title = digest["title"] as? String, let phase = digest["phase"] as? String,
              !title.isEmpty, title.count <= 80, !phase.isEmpty, phase.count <= 64 else { return nil }
        return PublicGoal(title: title, phase: phase)
    }

    /// Count distinct milestones of this goal. A null progress intentionally suppresses the bar.
    static func verified(_ goal: Object) -> VerifiedCount? {
        guard let task = goal["task_id"] as? String, !task.isEmpty,
              let marks = goal["milestones"] as? [Object], !marks.isEmpty,
              let steps = goal["steps"] as? [Object] else { return nil }
        let source = goal["progress"] as? Object
        if goal.keys.contains("progress") && source == nil { return nil }
        var indexed = [String: Object]()
        for step in steps {
            guard let id = step["step_id"] as? String, !id.isEmpty,
                  step["task_id"] as? String == task, (step["goal_id"] as? String ?? task) == task, indexed[id] == nil else { return nil }
            indexed[id] = step
        }
        func needsReview(_ item: Object) -> Bool {
            if item["requires_acceptance"] as? Bool == true { return true }
            if item["required_action"] as? String == "accepted" { return true }
            let reviewer = (item["reviewer"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            return !reviewer.isEmpty || (item["done_when"] as? String ?? "").contains("验收")
        }
        func passed(_ step: Object, review: Bool) -> Bool {
            let status = step["status"] as? String ?? ""
            guard !["暂停", "已撤回", "已退回", "退修", "withdrawn"].contains(status) else { return false }
            let rows = step["board_evidence"] as? [Object] ?? []
            if rows.isEmpty {
                if ["已验收", "accepted"].contains(status) { return true }
                return !review && ["已完成", "已交付", "completed"].contains(status)
            }
            var accepted = Set<String>(), live = Set<String>(), void = Set<String>()
            var last: String?
            for row in rows {
                guard let post = row["post_id"] as? String, !post.isEmpty,
                      let author = row["author"] as? String, !author.isEmpty,
                      let ref = row["ref"] as? String, !ref.isEmpty,
                      let action = row["action"] as? String else { return false }
                if action == "withdrawn" {
                    guard let target = row["target_post_id"] as? String, !target.isEmpty else { return false }
                    void.insert(target)
                } else if action == "accepted" || action == "completed" {
                    live.insert(post)
                    last = post
                    if action == "accepted" { accepted.insert(post) }
                }
            }
            guard let last, !void.contains(last) else { return false }
            if ["已验收", "accepted"].contains(status) { return true }
            return !(review ? accepted : live).subtracting(void).isEmpty
        }
        var taken = Set<String>()
        var unique = [String: (Set<String>, String, Bool)]()
        for mark in marks {
            guard let id = mark["milestone_id"] as? String, !id.isEmpty,
                  let condition = mark["done_when"] as? String, !condition.isEmpty,
                  let members = mark["step_ids"] as? [String], !members.isEmpty,
                  members.allSatisfy({ indexed[$0] != nil }),
                  (mark["task_id"] as? String ?? task) == task,
                  (mark["goal_id"] as? String ?? task) == task else { return nil }
            let value = (Set(members), condition, needsReview(mark) || needsReview(goal))
            if let old = unique[id] {
                guard old == value else { return nil }
                continue
            }
            guard taken.isDisjoint(with: members) else { return nil }
            taken.formUnion(members)
            unique[id] = value
        }
        let done = unique.values.filter { ids, _, review in
            ids.allSatisfy { id in
                guard let step = indexed[id] else { return false }
                return passed(step, review: review || needsReview(step))
            }
        }.count
        if let source {
            guard let n = source["completed"] as? Int, let total = source["total"] as? Int,
                  total == unique.count, (0...total).contains(n) else { return nil }
            return VerifiedCount(done: min(n, done), total: total)
        }
        return VerifiedCount(done: done, total: unique.count)
    }

    private func receiptTime(_ text: String?) -> Date? {
        guard let text, let time = TimeText.date(text) else { return nil }
        let strict = DateFormatter()
        strict.locale = Locale(identifier: "en_US_POSIX")
        strict.isLenient = false
        strict.dateFormat = text.contains(".") ? "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX" : "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        return strict.date(from: text) == nil ? nil : time
    }

    private func file(_ path: String) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        let url = root.appendingPathComponent(path)
        guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.path else { return nil }
        return url
    }

    func read(now: Date) -> WorkGoals {
        if !stamps.isEmpty, stamps.allSatisfy({ DispatchFile.stamp($0.key) == $0.value }) { return value }
        var next = [URL: DispatchFile.Stamp]()
        func bytes(_ url: URL) -> Data? {
            guard let (data, stamp) = DispatchFile.read(url) else { return nil }
            next[url] = stamp
            return data
        }
        guard let base = initial ?? file("调度/任务归属.json"), let data = bytes(base) else {
            stamps = [:]
            value = WorkGoals()
            return value
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? Object,
              let active = json["goals"] as? [Object] else { return value }
        let asOf = json["as_of"] as? String
        let current = TimeText.date(asOf)
        if asOf != nil && current == nil { return value }
        let revision = json["source_version"] as? Int
        if let latest, (current ?? .distantPast) < latest { return value }
        if let version, (revision ?? -1) < version { return value }
        let ids = Set(active.compactMap { $0["task_id"] as? String })
        let past = (json["closed_goals"] as? [Object] ?? []).filter { !ids.contains($0["task_id"] as? String ?? "") }
        let rows = active + past
        guard let input = try? JSONSerialization.data(withJSONObject: ["goals": rows]),
              let sheet = GoalSheet.decode(input) else { return value }
        var result = WorkGoals()
        result.registered = true
        result.asOf = asOf
        for row in json["claim_bindings"] as? [Object] ?? [] where row["source"] as? String == "Codex" {
            if let id = row["conversation_id"] as? String { result.codex.insert(id) }
        }
        var changes: [Object] = []
        var missing = false
        for goal in active {
            guard let log = goal["claim_log"] as? String, log.hasSuffix(".txt"), let url = file(log),
                  let task = goal["task_id"] as? String else { continue }
            guard let raw = bytes(url), let text = String(data: raw, encoding: .utf8) else { missing = true; continue }
            var steps = [String: Term]()
            for row in goal["steps"] as? [Object] ?? [] {
                guard row["task_id"] as? String == task, let step = row["step_id"] as? String else { continue }
                let status = row["status"] as? String ?? ""
                let people = Set(row["claimants"] as? [String] ?? [])
                let old = terms[task]?[step]
                // Updating an unrelated goal never advances this step's clock.
                var after = old?.after ?? .distantPast
                if let raw = row["claim_after"] {
                    guard let date = receiptTime(raw as? String) else { continue }
                    after = max(after, date)
                } else if let old, old.status != status || old.people != people {
                    if old.status != "待领" && old.status != "在办" || !old.people.isSubset(of: people) {
                        after = max(after, current ?? now)
                    }
                }
                steps[step] = Term(status: status, people: people, after: after)
            }
            terms[task] = steps
            var claims = [String: [String: Date]]()
            for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let claim = line.hasPrefix("本人认领 ")
                guard claim || line.hasPrefix("本人交件 "),
                      var row = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: String],
                      Set(row.keys).isSubset(of: ["task_id","step_id","actor","conversation_id","at","deliverable","done_when"]),
                      row["task_id"] == task, let step = row["step_id"], let term = steps[step],
                      ["待领","在办"].contains(term.status),
                      let actor = row["actor"], !actor.isEmpty, term.people.isEmpty || term.people.contains(actor),
                      let id = row["conversation_id"], UUID(uuidString: id)?.uuidString.lowercased() == id,
                      let at = receiptTime(row["at"]), at <= now, at > term.after,
                      let artifact = row["deliverable"], !artifact.trimmingCharacters(in: .whitespaces).isEmpty,
                      let receipt = file("记录/报到/" + id + ".txt") else { continue }
                guard let report = bytes(receipt) else { missing = true; continue }
                let expected = ["actor": actor,"conversation_id": id,"task_id": task,"step_id": step]
                guard let words = String(data: report, encoding: .utf8),
                      words.split(separator: "\n").contains(where: { text in
                          guard text.hasPrefix("本人身份 "),
                                let fields = try? JSONSerialization.jsonObject(with: Data(text.dropFirst(5).utf8)) as? [String: String]
                          else { return false }
                          return expected == fields
                      }) else { continue }
                let person = id + "/" + actor
                if claim {
                    guard !(row["done_when"] ?? "").isEmpty else { continue }
                    claims[step, default: [:]][person] = min(at, claims[step]?[person] ?? .distantFuture)
                } else if (claims[step]?[person] ?? .distantFuture) >= at { continue }
                row["kind"] = claim ? "claim" : "deliver"
                row["evidence"] = "line-" + String(n + 1)
                result.codex.insert(id)
                var verified: Object = row
                verified["verified"] = true
                changes.append(verified)
            }
        }
        guard let updates = try? JSONSerialization.data(withJSONObject: changes) else { return value }
        let projected = sheet.project(GoalChange.decode(updates))
        var refs = [String: Set<String>]()
        for (number, task) in GoalGroup.ownerMap(projected) { refs[number, default: []].insert(task) }
        for group in projected {
            let key = WorkGoals.row(group.taskID)
            result.groups[key] = group
            if !ids.contains(group.taskID) || ["已验收","已验","已完成","已撤销","撤销","已取消","已终止"].contains(group.status) {
                result.closed.insert(key)
            }
        }
        for goal in rows {
            guard let task = goal["task_id"] as? String, let group = result.groups[WorkGoals.row(task)] else { continue }
            let goalKey = WorkGoals.row(task)
            if ids.contains(task), !result.closed.contains(goalKey) {
                result.summaries[goalKey] = Self.publicInput(goal)
            }
            result.counts[goalKey] = Self.verified(goal)
            let fields = ["short_phase","phase","blocked_by"]
            result.phases[WorkGoals.row(task)] = fields.compactMap { goal[$0] as? String }.first { !$0.isEmpty }
            for step in goal["steps"] as? [Object] ?? [] {
                guard step["task_id"] as? String == task, let key = step["step_id"] as? String,
                      let current = group.steps.first(where: { $0.stepID == key }) else { continue }
                // A fresh receipt can supersede the phase in the register. Do not reuse its old wait.
                if ["待验", "在办"].contains(current.status), step["status"] as? String == current.status,
                   let text = (step["short_phase"] ?? step["phase"]) as? String,
                   let last = text.split(whereSeparator: { "，。；\n".contains($0) }).last {
                    let label = last.trimmingCharacters(in: .whitespaces)
                    if (label.hasPrefix("待") || label.hasPrefix("等")), (3...8).contains(label.count),
                       label != "待认领", !label.contains("/") {
                        result.waits[WorkStepAnchor(goal: task, step: key)] = label
                    }
                }
                guard let number = step["source_task_id"] as? String, !number.isEmpty else { continue }
                refs[number, default: []].insert(task)
            }
        }
        for (number, tasks) in refs {
            // A source can reappear after an earlier goal was accepted. Never choose between active peers.
            let live = tasks.intersection(ids)
            let owners = live.isEmpty ? tasks : live
            if owners.count == 1, let id = owners.first { result.owners[number] = WorkGoals.row(id) }
        }
        latest = current
        version = revision
        stamps = missing ? [:] : next
        value = result
        return result
    }
}
