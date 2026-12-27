import Foundation

struct WorkStepAnchor: Hashable {
    let goal: String
    let step: String
}

/// Optional, local-only assignment register. The collector and the user's corrections keep their original IDs.
struct WorkGoals: Equatable {
    var registered = false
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
                                 completed: nil, total: nil,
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
