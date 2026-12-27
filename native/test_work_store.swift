import Foundation

// Synthetic files in a temporary folder only. Run from the project root in zsh.
// swiftc -parse-as-library native/{AnswerInbox,Claude*,Dashboard,DeskArt,DispatchSummary,L*,Manual*,P*,SkinLibrary,TaskStore,ThoughtStore,Work*,test_work_store}.swift -o /tmp/test_work_store && /tmp/test_work_store
@main
@MainActor
struct WorkStoreTests {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-pet-test-\(UUID().uuidString)")
    static let start = Date(timeIntervalSince1970: 1_800_000_000)
    static var writes = 0.0

    static func time(_ seconds: Double) -> String { ISO8601DateFormatter().string(from: start.addingTimeInterval(seconds)) }

    static func event(_ id: String, _ kind: String, at seconds: Double, works: [String] = ["w1"], in conversation: String? = nil) -> [String: Any] {
        ["id": id, "kind": kind, "reason": "合成", "at": time(seconds), "works": works, "conversation": conversation ?? NSNull()]
    }

    static func work(_ id: String, project: String = "甲", state: String = "running", links: [(String, String)] = []) -> [String: Any] {
        ["id": id, "number": NSNull(), "project": project, "title": id, "owner": NSNull(), "state": state, "stage": "进行中",
         "completed": 1, "total": 2, "updated_at": time(0),
         "conversations": links.map { ["id": $0.0, "source": $0.1, "title": $0.0, "url": NSNull(), "evidence": "交办"] as [String: Any] }]
    }

    static func write(_ works: [[String: Any]], _ events: [[String: Any]]) {
        let url = folder.appendingPathComponent("work.json")
        try! JSONSerialization.data(withJSONObject: ["version": 1, "works": works, "events": events]).write(to: url)
        writes += 1
        try! FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(writes)], ofItemAtPath: url.path)
    }

    static func task(_ id: String, source: String = "Codex", status: String, lane: Lane?, needsYou: Bool? = nil) -> AgentTask {
        AgentTask(id: id, source: source, familyId: id, family: id, title: id, topicLabel: nil, status: status, updatedAt: time(0),
                  detail: nil, completed: nil, total: nil, url: nil, answerRevision: nil, lane: lane, reason: nil, needsYou: needsYou)
    }

    static func main() {
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let links = [("codex:a", "Codex"), ("claude-code:b", "Claude Code")]
        let works = [work("w1", links: links), work("w2", project: "乙", links: [links[0]]), work("w3", state: "done")]
        func later(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

        // What was there before the first look is history, but an open request still counts.
        write(works, [event("old", "done", at: -50), event("ask", "question", at: -40, in: "codex:a")])
        var store = WorkStore(directory: folder)
        precondition(store.refresh(now: start).isEmpty)
        precondition(store.pending.map(\.id) == ["ask"])

        // A checkpoint of running work calls once, over polls and restarts.
        let ready = event("ready", "ready", at: 10, in: "codex:a")
        write(works, [event("old", "done", at: -50), ready])
        precondition(store.refresh(now: later(11)).map(\.id) == ["ready"])
        precondition(store.item("w1")?.state == .running && store.pending(for: store.item("w1")!).map(\.id) == ["ready"])
        precondition(store.refresh(now: later(14)).isEmpty)
        store = WorkStore(directory: folder)
        precondition(store.refresh(now: later(20)).isEmpty)
        precondition(store.pending.map(\.id) == ["ready"])

        // Reading is per event; a new checkpoint of the same work calls again, also when it came while the app was shut.
        store.markRead(store.pending)
        precondition(store.pending.isEmpty)
        write(works, [ready, event("ready 2", "ready", at: 30, in: "codex:a")])
        store = WorkStore(directory: folder)
        precondition(store.refresh(now: later(90)).map(\.id) == ["ready 2"])
        precondition(store.pending.map(\.id) == ["ready 2"])
        // Something found late from before the first look stays quiet.
        write(works, [event("late", "done", at: -500)])
        precondition(store.refresh(now: later(91)).isEmpty && store.pending.isEmpty)

        // Many to many, in both directions, and corrected by hand.
        let first = store.item("w1")!, second = store.item("w2")!
        precondition(store.conversations(of: first).map(\.id) == ["codex:a", "claude-code:b"])
        precondition(store.items(of: "codex:a").map(\.id) == ["w1", "w2"])
        store.unlink("codex:a", from: first)
        store.link(WorkLink(id: "claude-desktop:00000000-0000-4000-8000-00000000000A", source: "Claude", title: "聊天", url: nil), to: second)
        store = WorkStore(directory: folder)
        _ = store.refresh(now: later(92))
        precondition(store.items(of: "codex:a").map(\.id) == ["w2"])
        precondition(store.items(of: "web:claude:00000000-0000-4000-8000-00000000000a").map(\.id) == ["w2"])
        store.link(WorkLink(id: "codex:a", source: "Codex", title: "", url: nil), to: first)
        precondition(store.conversations(of: first).count == 2)

        // Two entries that turn out to be one keep the corrections made to either, and either name leads there.
        write(works + [work("o1", links: links), work("o2", project: "乙")], [])
        _ = store.refresh(now: later(93))
        store.unlink("claude-code:b", from: store.item("o1")!)
        store.link(WorkLink(id: "claude-code:c", source: "Claude Code", title: "补", url: nil), to: store.item("o2")!)
        var joined = work("n1", links: links)
        joined["aliases"] = ["o1", "o2"]
        write(works + [joined], [event("e", "ready", at: 94, works: ["o2"], in: "codex:a")])
        precondition(store.refresh(now: later(94)).count == 1)
        precondition(store.item("o1")?.id == "n1" && store.item("o2")?.id == "n1")
        precondition(store.conversations(of: store.item("n1")!).map(\.id) == ["codex:a", "claude-code:c"])
        precondition(store.items(of: store.events[0]).map(\.id) == ["n1"])
        store.link(WorkLink(id: "claude-code:b", source: "Claude Code", title: "", url: nil), to: store.item("n1")!)
        store.unlink("claude-code:c", from: store.item("n1")!)
        precondition(store.conversations(of: store.item("n1")!).map(\.id) == ["codex:a", "claude-code:b"])

        // An event nobody can place stays unassigned, unless the user linked its conversation.
        write(works, [event("x", "ready", at: 95, works: [], in: "codex:zz"),
                      event("y", "approval", at: 95, works: [], in: "web:claude:00000000-0000-4000-8000-00000000000a")])
        precondition(store.refresh(now: later(96)).count == 2)
        precondition(store.items(of: store.events[0]).isEmpty)
        precondition(store.items(of: store.events[1]).map(\.id) == ["w2"])

        // A chat only the app can see waits once, and again after it went on.
        let chat = "claude-project:cmsg_Demo"
        let waiting = task(chat, source: "Claude", status: "waiting", lane: .attention)
        precondition(store.refresh(tasks: [waiting], now: later(100)).count == 1)
        precondition(store.refresh(tasks: [waiting], now: later(103)).isEmpty)
        precondition(store.refresh(tasks: [], now: later(104)).isEmpty)
        precondition(store.refresh(tasks: [waiting], now: later(106)).isEmpty)
        precondition(store.refresh(tasks: [task(chat, source: "Claude", status: "working", lane: .running)], now: later(109)).isEmpty)
        precondition(store.refresh(tasks: [waiting], now: later(112)).count == 1)
        precondition(store.refresh(tasks: [task("claude-project:cmsg_Other", source: "Claude", status: "unknown", lane: nil)], now: later(115)).isEmpty)

        // One request that two conversations repeat is dealt with in either.
        var twice = event("twice", "question", at: 116, in: "codex:a")
        twice["conversations"] = ["codex:a", "claude-code:b"]
        write(works, [twice])
        precondition(store.refresh(now: later(117)).count == 1 && store.pending.map(\.id) == ["twice"])
        store.markRead(conversation: "claude-code:b")
        precondition(store.pending.isEmpty)

        // Ordinary answers and guesses count nowhere; running and waiting can be true at once.
        write(works, [event("q", "question", at: 120, in: "codex:a"), event("d", "done", at: 121, works: ["w3"])])
        _ = store.refresh(now: later(122))
        let resolutions = ManualResolutionStore(fileURL: folder.appendingPathComponent("resolved.json"))
        let tasks = [task("codex:a", status: "working", lane: .running), task("codex:test-answer", status: "idle", lane: .answers),
                     task("codex:guess", status: "idle", lane: .attention), task("codex:real", status: "failed", lane: .attention, needsYou: true)]
        var overview = Overview(tasks: tasks, work: store, inbox: AnswerInbox(), resolutions: resolutions)
        precondition(overview.count(.running) == 1 && overview.count(.answers) == 1 && overview.count(.attention) == 2)
        precondition(Set(overview.recentAnswers.map(\.id)) == ["codex:test-answer", "codex:guess"])

        // 猫头信封与“最近回答”同源。读态写进临时域，不碰真实记录。
        do {
            let suite = "agent-pet-test-" + UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let inbox = AnswerInbox(defaults: defaults)
            let overview = { (items: [AgentTask], inbox: AnswerInbox) -> Overview in
                Overview(tasks: items, work: store, inbox: inbox, resolutions: resolutions)
            }

            let first = overview(tasks, inbox)
            let running = first.count(.running), delivered = first.count(.answers), waiting = first.count(.attention)
            precondition(first.badgeCount(.answers) == 2 && first.recentAnswers.count == 2, "未展开的信封应等于列表行数")
            precondition(first.badgeCount(.running) == running && first.badgeCount(.attention) == waiting, "另外两个图标应沿用任务口径")
            precondition(Lane.answers.badgeTitle == "最近回答" && Lane.running.badgeTitle == Lane.running.title, "只有信封换名称")

            // 上游已去掉 lane 的子项不计入
            let child = task("codex:test-child", status: "done", lane: nil)
            precondition(overview(tasks + [child], inbox).badgeCount(.answers) == 2, "子项不应计入信封")

            inbox.markRead([tasks[1]])
            precondition(overview(tasks, inbox).badgeCount(.answers) == 1, "读一条普通回答后应剩一条")
            inbox.markRead([tasks[2]])
            precondition(overview(tasks, inbox).badgeCount(.answers) == 0, "软 attention 读过后应归零")

            // 运行中和真提问写不进读态；重开后只剩交付，信封仍为 0
            inbox.markRead([tasks[0], tasks[3]])
            let reopened = AnswerInbox(defaults: defaults)
            let last = overview(tasks, reopened)
            precondition(last.badgeCount(.answers) == 0 && last.recentAnswers.isEmpty && delivered > 0, "只剩交付时信封应为 0")
            precondition(last.count(.running) == running && last.count(.answers) == delivered && last.count(.attention) == waiting, "其他计数不应变化")
            precondition(!reopened.isRead(tasks[0]) && !reopened.isRead(tasks[3]), "运行中和真提问不应标成已读")

            let wire = """
            {"id":"codex:still-running","source":"Codex","family_id":"f","family":"f","title":"same",
             "status":"working","lane":"running","updated_at":"\(time(9))",
             "pending_answer":{"revision":"1:11","at":"\(time(2))","evidence":"unread"}}
            """
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            var live = try! decoder.decode(AgentTask.self, from: Data(wire.utf8))
            var paused = task("claude-code-2:s", source: "Claude", status: "waiting", lane: .attention)
            paused.pendingAnswer = PendingAnswer(revision: "r", at: time(1), evidence: "unfocused")
            let primary = task("claude-code:s", source: "Claude", status: "idle", lane: .answers)
            let current = [live, paused, primary]
            let before = overview(current, reopened)
            precondition(before.recentAnswers.map(\.id) == current.map(\.id))
            precondition(before.recentAnswers.map(\.revision) == ["1:11", "r", time(0)])
            precondition(before.recentAnswers[1].destination == nil && before.recentAnswers[1].answerEvidence == "unfocused")
            precondition(before.badgeCount(.answers) == 3 && before.count(.answers) == delivered)
            precondition(before.items(.running).map(\.id) == [live.id] && before.items(.attention).map(\.id) == [paused.id])
            reopened.markRead(Array(before.recentAnswers.prefix(2)))
            let restored = AnswerInbox(defaults: defaults)
            let after = overview(current, restored)
            precondition(after.recentAnswers.map(\.id) == [primary.id] && after.badgeCount(.answers) == 1)
            precondition(after.count(.attention) == before.count(.attention) && after.count(.running) == 1)
            live.pendingAnswer = PendingAnswer(revision: "2:13", at: time(10), evidence: "unread")
            precondition(overview([live], restored).recentAnswers.map(\.revision) == ["2:13"])
            let uuid = UUID().uuidString.lowercased()
            let urlID = "web:claude:" + uuid
            let web = task(urlID, source: "Claude", status: "idle", lane: .answers)
            let ax = task("claude-desktop:" + uuid, source: "Claude", status: "working", lane: .running)
            let merged = TaskStore.combined([web], [ax])
            precondition(merged.count == 1 && merged[0].id == urlID && merged[0].lane == .running)
            precondition(merged[0].recentAnswer?.revision == web.revision)
            let twin = task("claude-desktop:other", source: "Claude", status: "working", lane: .running)
            precondition(TaskStore.combined([web], [twin]).count == 2)
            let states = ClaudeDesktopAX.strongest([("a", "unknown"), ("b", "working"), ("a", "waiting")],
                                                   key: { $0.0 }, status: { $0.1 })
            precondition(states.map { $0.1 } == ["waiting", "working"])
            print("Live lanes: current + previous, marks, reload, new revision, profiles and desktop/web OK")

            // 真提问与已读回答同 id、同版本，也不能被读态盖掉
            let question = task(tasks[1].id, status: tasks[1].status, lane: .attention, needsYou: true)
            precondition(question.revision == tasks[1].revision && reopened.isRead(tasks[1]) && !reopened.isRead(question), "真提问不应被旧读态盖掉")

            // 同 id 的新回答要重新出现
            let next = AgentTask(id: tasks[1].id, source: tasks[1].source, familyId: tasks[1].id, family: tasks[1].id,
                                 title: tasks[1].id, topicLabel: nil, status: tasks[1].status, updatedAt: time(60),
                                 detail: nil, completed: nil, total: nil, url: nil, answerRevision: "next-answer",
                                 lane: .answers, reason: nil, needsYou: nil)
            precondition(overview([tasks[0], next, tasks[2], tasks[3]], reopened).badgeCount(.answers) == 1, "新回答应重新计入")
        }
        overview = Overview(tasks: [tasks[1], tasks[2]], work: WorkStore(directory: folder.appendingPathComponent("none")),
                            inbox: AnswerInbox(), resolutions: resolutions)
        precondition(Lane.allCases.allSatisfy { overview.count($0) == 0 } && overview.taskIcon == .quiet)

        // What waits or runs comes first and by project; finished work moves to history once it was seen.
        var shelf = WorkShelf(work: store, now: later(123))
        precondition(shelf.groups.map(\.project) == ["甲", "乙"] && shelf.history.isEmpty)
        store.markRead(store.pending)
        shelf = WorkShelf(work: store, now: later(123))
        precondition(shelf.history.map(\.id) == ["w3"])

        let mode = try! FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("work-events.json").path)[.posixPermissions] as! Int
        precondition(mode == 0o600)
        print("Work store tests passed")
    }
}
