import AppKit
import SwiftUI
import Vision

// Synthetic data in a temporary folder and windows that are never shown. The part that draws the work page only runs with
// CFFIXED_USER_HOME set to an empty folder, so nothing of the user's is read. An argument names a folder for the pictures.
// swiftc -parse-as-library native/{AnswerInbox,Claude*,Dashboard,DeskArt,Dispatch*,L*,Manual*,P*,SkinLibrary,TaskStore,ThoughtStore,Work*,test_work_navigation}.swift -o /tmp/test_work_navigation && /tmp/test_work_navigation
@main
@MainActor
struct WorkNavigationTests {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-pet-test-\(UUID().uuidString)")
    static let start = TimeText.date("2027-01-15T08:00:00Z")!
    static var writes = 0.0

    static func main() {
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        shared()
        glance()
        registered()
        lines()
        progress()
        overflow()
        shelf()
        try! registeredGoals()
        links()
        suggestions()
        pictures()
        page()
        print("Work navigation tests passed")
    }

    static func work(_ id: String, _ title: String, _ state: String = "running", of total: Int? = nil, day: Int = 14,
                     in chats: [String] = [], aliases: [String] = [], stage: String = "核对版式") -> [String: Any] {
        ["id": id, "number": NSNull(), "project": "合成", "title": title, "owner": NSNull(), "state": state, "stage": stage,
         "completed": total == nil ? NSNull() : 2 as Any, "total": total ?? NSNull() as Any, "aliases": aliases,
         "updated_at": String(format: "2027-01-%02dT08:00:00Z", day),
         "conversations": chats.map { ["id": $0, "source": "Codex", "title": "对话 " + $0.suffix(1), "url": NSNull()] as [String: Any] }]
    }
    static func event(_ id: String, _ kind: String, _ reason: String, minute: Int, _ works: [String], in chat: String?) -> [String: Any] {
        ["id": id, "kind": kind, "reason": reason, "at": String(format: "2027-01-15T08:%02d:00Z", minute), "works": works,
         "conversation": chat ?? NSNull()]
    }
    static func task(_ id: String, _ status: String, _ lane: Lane?, reason: String? = nil) -> AgentTask {
        AgentTask(id: id, source: "Codex", familyId: id, family: id, title: "对话 " + id.suffix(1), topicLabel: nil, status: status,
                  updatedAt: "2027-01-15T08:00:00Z", detail: nil, completed: nil, total: nil, url: nil, answerRevision: nil,
                  lane: lane, reason: reason, needsYou: nil)
    }
    /// A store that has just been told about these events.
    static func store(_ name: String, _ works: [[String: Any]], _ events: [[String: Any]], tasks: [AgentTask] = []) -> WorkStore {
        let directory = folder.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func write(_ works: [[String: Any]], _ events: [[String: Any]]) {
            let url = directory.appendingPathComponent("work.json")
            try! JSONSerialization.data(withJSONObject: ["works": works, "events": events]).write(to: url)
            writes += 1
            try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: writes)], ofItemAtPath: url.path)
        }
        let store = WorkStore(directory: directory)
        write([], [])
        _ = store.refresh(now: start)
        write(works, events)
        precondition(store.refresh(tasks: tasks, now: start.addingTimeInterval(3600)).count == events.count)
        return store
    }
    static func resolutions(_ name: String) -> ManualResolutionStore {
        ManualResolutionStore(fileURL: folder.appendingPathComponent(name + "-resolved.json"))
    }

    /// Two pieces of work ask in the same conversation, and one of them also has a result there.
    static func shared() {
        let chat = "codex:s", tasks = [task(chat, "waiting", .attention, reason: "选底色")]
        let store = store("shared", [work("a", "画封面", in: [chat]), work("b", "排目录", in: [chat])],
                          [event("qa", "question", "选底色：米白还是浅灰", minute: 1, ["a"], in: chat),
                           event("qb", "decision", "目录要不要列附录", minute: 2, ["b"], in: chat),
                           event("rb", "ready", "目录初稿可看", minute: 3, ["b"], in: chat)], tasks: tasks)
        let resolutions = resolutions("shared")
        func overview() -> Overview { Overview(tasks: tasks, work: store, inbox: AnswerInbox(), resolutions: resolutions) }
        func brief() -> TaskBrief { TaskBrief(tasks: tasks, work: store, inbox: AnswerInbox(), resolutions: resolutions) }
        // Each request has a row and a tick of its own.
        precondition(overview().requests.map(\.id) == ["qb", "qa"] && overview().items(.attention).isEmpty)
        precondition(overview().count(.attention) == 2 && overview().count(.answers) == 1)
        precondition(Set(brief().entries.map(\.note)) == ["选底色：米白还是浅灰", "目录要不要列附录"])
        let a = store.events.first { $0.id == "qa" }!, b = store.events.first { $0.id == "qb" }!
        precondition(!store.isLastRequest(a, in: chat))
        store.markRead([a])
        precondition(store.pending.map(\.id) == ["rb", "qb"] && store.isLastRequest(b, in: chat))
        // The conversation is still listed by the request that is left, not by the words of the one that is done.
        precondition(overview().requests.map(\.id) == ["qb"] && overview().items(.attention).isEmpty && overview().count(.attention) == 1)
        precondition(brief().entries.first { $0.id == "b" }?.status == "待决定" && brief().entries.first { $0.id == "a" }?.lane == .running)
        // Ticking the conversation answers what it asked and leaves the unseen result.
        store.markRead(conversation: chat)
        precondition(store.pending.map(\.id) == ["rb"] && overview().count(.answers) == 1)
        precondition(brief().entries.first { $0.id == "b" }?.status == "待看")
    }

    static func glance() {
        let resolutions = resolutions("glance"), inbox = AnswerInbox()
        // A request without work is shown in its own words, with the conversation below, never as "no tasks".
        let lost = task("codex:x", "waiting", .attention, reason: "要不要继续")
        var brief = TaskBrief(tasks: [lost], work: store("lost", [], []), inbox: inbox, resolutions: resolutions)
        precondition(brief.entries.map(\.title) == ["要不要继续"] && brief.entries[0].status == "待决定")
        precondition(brief.entries[0].chats.map(\.title) == ["对话 x"] && brief.attention == 1)
        // The same when the event is known and the work is not.
        brief = TaskBrief(tasks: [lost], work: store("lost event", [work("w", "别的事", in: ["codex:x"])],
                                                    [event("q", "question", "用哪一版", minute: 1, [], in: "codex:x")]),
                          inbox: inbox, resolutions: resolutions)
        precondition(brief.entries.map(\.title) == ["用哪一版", "别的事"] && brief.entries.map(\.lane) == [.attention, .running])
        // The three states, how many, and what is left out.
        brief = TaskBrief(tasks: [], work: store("many", (1...6).map { work("w\($0)", "事项\($0)", day: $0, in: ["codex:\($0)"]) },
                                               [event("r", "done", "成稿可看", minute: 9, ["w1"], in: nil),
                                                event("q1", "question", "旧问题", minute: 1, ["w2"], in: "codex:2"),
                                                event("q2", "question", "新问题", minute: 2, ["w2"], in: "codex:2")]),
                          inbox: inbox, resolutions: resolutions)
        precondition(brief.entries.map(\.id) == ["w2", "w1", "w6", "w5"] && brief.hidden == 2)
        precondition(brief.entries.map(\.status) == ["待决定 2", "待看", "进行中", "进行中"])
        precondition(brief.entries.map(\.summary) == ["新问题", "成稿可看", "核对版式", "核对版式"])
    }

    /// The dispatch list says "open" of work in hand, of what nobody has taken and of what is paused. Only the stage tells them apart.
    static func registered() {
        let store = store("registered", (1...4).map { work("dispatch:\($0)", "在办\($0)", "open", stage: "在办") } + [
            work("dispatch:5", "在办5", "open", of: 5, stage: "在办"), work("dispatch:6", "待领", "open", stage: "待领"),
            work("dispatch:7", "暂停甲", "open", stage: "暂停"), work("dispatch:8", "暂停乙", "open", of: 5, stage: "暂停"),
            work("dispatch:9", "验收甲", "done", stage: "已验收"), work("dispatch:10", "验收乙", "done", of: 2, stage: "已验收"),
        ], [])
        let shelf = WorkShelf(work: store, now: start)
        let brief = TaskBrief(tasks: [], work: store, inbox: AnswerInbox(), resolutions: resolutions("registered"), now: start)
        precondition(shelf.current.map(\.id) == (1...5).map { "dispatch:\($0)" } && brief.lines == shelf.current && brief.rest == nil)
        precondition(shelf.current.map(\.progress) == ["在办", "在办", "在办", "在办", "2/5"])
        precondition(shelf.others.map(\.id) == ["dispatch:6", "dispatch:7", "dispatch:8"] && shelf.calling.isEmpty && shelf.missed.isEmpty)
        precondition(Set(shelf.history.map(\.id)) == ["dispatch:9", "dispatch:10"])
    }

    /// The page and the preview list the same tasks: registered work in hand, then other work that asks or has delivered something.
    static func lines() {
        let store = store("lines", [
            work("dispatch:1", "排目录", day: 10), work("dispatch:2", "画封面", "open", of: 5, day: 12, stage: "在办，第二轮"),
            work("dispatch:3", "还没开工", "open", stage: "待领"),
            work("dispatch:4", "交了的图", "done"), work("dispatch:5", "旧海报", "done", day: 1),
            work("a", "校对附录", of: 4), work("b", "翻译说明", "open"), work("c", "只有汇报"), work("d", "旧汇报", of: 4, day: 5),
            work("e", "合成", of: 4), work("f", "选纸样"),
        ], [
            event("p", "question", "目录要不要列附录", minute: 1, ["dispatch:1"], in: nil),
            event("r", "ready", "译稿可看", minute: 2, ["b"], in: nil),
            event("s", "done", "成图可看", minute: 3, ["dispatch:4"], in: nil),
            event("q", "question", "用哪种纸", minute: 4, ["f"], in: nil),
            event("x", "question", "没有归属", minute: 5, [], in: nil),
            event("w", "question", "谁来接", minute: 6, ["dispatch:3"], in: nil),
            event("t", "ready", "目录里的结果", minute: 7, ["e"], in: nil),
            event("u", "done", "旧汇报的结果", minute: 8, ["d"], in: nil),
        ])
        let resolutions = resolutions("lines")
        func shelf() -> WorkShelf { WorkShelf(work: store, now: start) }
        func brief() -> TaskBrief { TaskBrief(tasks: [], work: store, inbox: AnswerInbox(), resolutions: resolutions, now: start) }
        func tick(_ id: String) { store.markRead([store.events.first { $0.id == id }!]) }

        // In each part, what waits for the user comes first.
        precondition(shelf().current.map(\.id) == ["dispatch:1", "dispatch:2", "f", "b", "a"])
        precondition(shelf().current.map(\.call) == [.attention, nil, .attention, .answers, nil])
        // Not taken yet, over, a folder's name, a report from last week: none of them passes for a task in hand, even with
        // something to look at. What they ask or bring is still counted, and so is a request without work.
        precondition(shelf().calling.map(\.id) == ["dispatch:3", "dispatch:4", "e", "d"])
        precondition(shelf().missed.map(\.id) == ["u", "t", "w", "x", "s"] && shelf().loose.map(\.id) == ["x"])
        precondition(shelf().others.map(\.id) == ["c"] && shelf().history.map(\.id) == ["dispatch:5"])
        precondition(brief().lines == shelf().current && brief().rest == "另有 2 个待决定，3 个待看")

        // A result that was looked at still shows that something was delivered; an answered question does not.
        for id in ["p", "r", "s", "q", "w", "t", "u"] { tick(id) }
        precondition(shelf().current.map(\.id) == ["dispatch:2", "dispatch:1", "a", "b"] && shelf().current.allSatisfy { $0.call == nil })
        precondition(shelf().others.map(\.id) == ["c", "e", "f", "d", "dispatch:3"] && shelf().calling.isEmpty)
        precondition(shelf().history.map(\.id) == ["dispatch:4", "dispatch:5"])
        precondition(brief().lines == shelf().current && brief().rest == "另有 1 个待决定")
        // Every item is in one place only.
        let listed = [shelf().current, shelf().calling, shelf().others].joined().map(\.id)
        precondition((listed + shelf().history.map(\.id)).sorted() == store.items.map(\.id).sorted())
    }

    /// A bar needs a real count. Everything else is a short stage, and no percentage is made up.
    static func progress() {
        func make(_ stage: String, _ completed: Int? = nil, of total: Int? = nil, state: WorkItem.State = .running,
                  call: Lane? = nil) -> TaskBrief.Line {
            TaskBrief.Line(item: WorkItem(id: "a", number: nil, project: nil, title: "画封面", owner: nil, state: state, stage: stage,
                                          completed: completed, total: total, updatedAt: nil, conversations: []), call: call)
        }
        let counted = make("核对版式", 2, of: 5)
        precondition(counted.progress == "2/5" && counted.count?.completed == 2 && counted.count?.total == 5)
        // Everything counted and still not over: the figures stand as they are.
        precondition(make("在办", 5, of: 5, state: .open).progress == "5/5" && make("在办", 5, of: 5, state: .open).count != nil)
        let broken: [(Int?, Int?)] = [(nil, 5), (2, nil), (2, 0), (6, 5), (-1, 5)]
        for (completed, total) in broken {
            let line = make("核对版式", completed, of: total)
            precondition(line.count == nil && line.progress == "核对版式")
        }
        let stages = [("核对版式，第二轮", "核对版式"), ("待验收（陆准）", "待验收"), ("", "进行中"), ("约 60%", "进行中"), ("完成 60%，在排版", "在排版"),
                      ("正在逐条核对第三章的脚注", "正在逐条核对第…"), ("reviewing draft 2", "reviewing draft…")]
        for (stage, short) in stages {
            precondition(make(stage).progress == short, "\(stage) became \(make(stage).progress)")
        }
        // Who is asked is said in words where there is no count, and always read aloud.
        precondition(make("核对版式", call: .attention).progress == "待决定" && make("核对版式", call: .answers).progress == "待看")
        let asking = make("核对版式", 2, of: 5, call: .attention)
        precondition(asking.progress == "2/5" && asking.spoken == "画封面，待决定，2/5" && counted.spoken == "画封面，2/5")
        // Work that is over needs no bar.
        let over = make("已验收", 3, of: 5, state: .done)
        precondition(over.count == nil && over.progress == "已验收" && make("", state: .done).progress == "已完成" && make("", state: .stopped).progress == "已停")
    }

    /// What the preview has no room for is counted, and a question among it is named.
    static func overflow() {
        let many = (10..<24).map { work("dispatch:\($0)", "事项\($0)") }
        let store = store("overflow", many + [work("f", "选纸样")], [event("q", "question", "用哪种纸", minute: 1, ["f"], in: nil)])
        let resolutions = resolutions("overflow"), inbox = AnswerInbox()
        let brief = TaskBrief(tasks: [], work: store, inbox: inbox, resolutions: resolutions, now: start)
        precondition(brief.lines.map(\.id) == (10..<22).map { "dispatch:\($0)" } && brief.rest == "另有 3 个任务，1 个待决定")
        precondition(WorkShelf(work: store, now: start).current.count == 15)
        // An ordinary conversation that waits is not a task, and still not passed over.
        let chat = TaskBrief(tasks: [task("codex:x", "waiting", .attention, reason: "要不要继续")], work: Self.store("ordinary", [], []),
                             inbox: inbox, resolutions: resolutions)
        precondition(chat.lines.isEmpty && chat.rest == "另有 1 个待决定")
        precondition(TaskBrief.restText(attention: 0, answers: 0) == nil)
    }

    static func shelf() {
        let old = (10...80).map { work("h\($0)", "旧事\($0)", "done", day: 1) }
        let store = store("shelf", old + [work("n", "新名", "done", day: 2, aliases: ["旧名"])],
                          [event("q", "question", "没有归属", minute: 1, [], in: nil), event("d", "done", "没有归属的结果", minute: 2, [], in: nil)])
        let shelf = WorkShelf(work: store, now: start)
        precondition(shelf.loose.map(\.id) == ["q", "d"] && shelf.groups.isEmpty)
        precondition(WorkShelf(work: store, now: start) { !$0.isResult }.loose.map(\.id) == ["d"])
        // An opened item is on the page even when it is far down the history, also by an earlier name.
        let last = shelf.history.last!.id
        precondition(!shelf.shownHistory(with: []).contains { $0.id == last } && shelf.shownHistory(with: [last]).last?.id == last)
        precondition(shelf.shownHistory(with: []).count == 60 && store.item("旧名")?.id == "n")
    }

    /// A registration is authoritative even when empty, but never edits the original navigation links.
    static func registeredGoals() throws {
        let dir = folder.appendingPathComponent("registered-goals")
        let live = store("registered-goals", [
            work("dispatch:cover","旧封面",of:2,in:["codex:one"]),
            work("dispatch:pages","内页",in:["codex:two"]),
            work("result:legacy","过往条目",in:["codex:third"])
        ], [event("open","question","旧问题",minute:1,["result:legacy"],in:"codex:third"),
            event("proof","ready","旧成果",minute:2,["result:legacy"],in:"codex:third")])
        let path = dir.appendingPathComponent("AISys-Local/调度/任务归属.json")
        try FileManager.default.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true)
        func load(_ source:String,_ count:Int) throws {
            try Data(source.utf8).write(to:path,options:.atomic)
            precondition(live.refresh(now:start.addingTimeInterval(3600)).isEmpty)
            let list = WorkShelf(work:live,now:start)
            let preview = TaskBrief(tasks:[],work:live,inbox:AnswerInbox(),resolutions:resolutions("registered-goals"),now:start)
            precondition(list.current.map(\.id) == preview.lines.map(\.id) && preview.taskCount == count)
            precondition(list.loose.count == 2 && Set(list.loose.map(\.id)) == ["open","proof"])
        }
        let first = """
        {"goals":[{"task_id":"cover","title":"出版画册","status":"在办","phase":"等录音","steps":[
          {"task_id":"cover","step_id":"one","title":"画封面","source_task_id":"cover","conversation_ids":["codex:one","codex:shared"]},
          {"task_id":"cover","step_id":"two","title":"排内页","source_task_id":"pages","conversation_ids":["codex:two","codex:shared"]}]}],
         "closed_goals":[{"task_id":"past","title":"旧稿","status":"已验收","steps":[
          {"task_id":"past","step_id":"before","source_task_id":"pages"}]}]}
        """
        try load(first,1)
        let group = live.item("dispatch:pages")!
        precondition(group.id == "goal:cover" && live.item("goal:past")?.state == .done)
        precondition(WorkShelf(work:live,now:start).current.first?.progress == "等录音")
        let visit = ConversationVisit(link:WorkLink(id:"codex:two",source:"Codex",title:"排内页",url:nil),
                                      work:group,step:"two")
        precondition(visit.step == "two")
        precondition(live.goals.step(in:group.id,conversation:"codex:one") == "one")
        precondition(live.goals.step(in:group.id,conversation:"codex:two") == "two")
        precondition(live.goals.step(in:group.id,conversation:"codex:shared") == nil)
        precondition(live.goals.step(in:group.id,conversation:"codex:unrelated") == nil)
        // The person who made a delivery and the person checking it are different people.
        let waiting = first.replacingOccurrences(of: #""title":"画封面""#,
            with: #""title":"画封面","status":"待验","claimants":["小江"],"phase":"样件已交，等小禾验色""#)
            .replacingOccurrences(of: #""title":"排内页""#, with: #""title":"排内页","status":"待验""#)
        try load(waiting,1)
        let seen = live.goals.details(group.id)!
        precondition(seen.steps.map(\.status) == ["等小禾验色","待验"])
        precondition(seen.steps.map(\.claimants) == [["小江"],[]])
        precondition(live.goals.groups[group.id]?.steps.map(\.status) == ["待验","待验"])
        precondition(WorkShelf(work:live,now:start).current.first?.progress == "等录音")
        try load(first.replacingOccurrences(of:"closed_goals",with:"ignore").replacingOccurrences(
            of:"\"goals\":[",with:"\"goals\":[{\"task_id\":\"rival\",\"title\":\"另一个交付\",\"status\":\"在办\",\"steps\":[{\"task_id\":\"rival\",\"step_id\":\"third\",\"source_task_id\":\"pages\"}]},"),2)
        precondition(live.item("dispatch:pages")?.id == "dispatch:pages")
        try load("{\"goals\":[]}",0)
        try load(first,1)
        try FileManager.default.removeItem(at:path)
        precondition(live.refresh(now:start).isEmpty && !live.goals.registered)
        try Data("{bad".utf8).write(to:path,options:.atomic)
        precondition(live.refresh(now:start).isEmpty && !live.goals.registered)
        precondition(live.item("dispatch:pages")?.id == "dispatch:pages")
    }

    /// Taking a link away and putting it back leaves everything as it was.
    static func links() {
        let store = store("links", [work("a", "甲事", in: ["codex:1", "codex:2"], aliases: ["a0"])], [])
        let item = store.items[0], first = store.conversations(of: item)[0]
        let added = WorkLink(id: "codex:9", source: "Codex", title: "对话 9", url: nil)
        store.link(added, to: item)
        let before = Set(store.conversations(of: item).map(\.id))
        for link in [first, added] {
            store.unlink(link.id, from: item)
            precondition(!store.conversations(of: item).contains { $0.id == link.id } && store.items(of: link.id).isEmpty)
            store.link(link, to: item)
            precondition(Set(store.conversations(of: item).map(\.id)) == before && store.items(of: link.id).map(\.id) == ["a"])
        }
    }

    static func suggestions() {
        func link(_ id: String, _ title: String = "校对 Sample") -> WorkLink {
            WorkLink(id: id, source: "Codex", title: title, url: nil)
        }
        let live = (0..<12).map { link("codex:\($0)") }
        for count in [0, 1, 7, 8, 9, 12] {
            let rows = Array(live.prefix(count))
            let expected = Array(rows.prefix(8))
            for _ in 0..<3 {
                precondition(WorkLink.suggestions(live: rows, stored: rows, excluding: [], query: "") == expected)
            }
        }
        let uuid = "A110BBCC-7654-3210-ABCD-0123456789AB"
        let desktop = link("claude-desktop:" + uuid)
        let web = link("web:claude:" + uuid.lowercased())
        let stored = [web, link("codex:1")] + Array(live.dropFirst(2))
        let shortlist = [link("codex:0"), desktop, link("codex:1", "其他")]
        let matched = WorkLink.suggestions(live: shortlist, stored: stored, excluding: [link("codex:0")], query: "sample  校对")
        precondition(matched == [desktop] + Array(live[1...7]))
        precondition(WorkLink.suggestions(live: shortlist, stored: stored, excluding: [web], query: "Sample") == Array(live.prefix(8)))
        precondition(WorkLink.suggestions(live: live, stored: stored, excluding: [], query: "找不到").isEmpty)
        precondition(WorkLink.suggestions(live: live, stored: stored, excluding: live + [desktop], query: "").isEmpty)
        print("Link suggestions passed with empty, duplicate, linked, searchable and over-limit inputs")
    }

    // MARK: Pictures

    static func snapshot(_ view: NSView, _ name: String) -> NSBitmapImageRep {
        let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: image)
        if CommandLine.arguments.count > 1 {
            let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
            try! image.representation(using: .png, properties: [:])!.write(to: url)
        }
        return image
    }

    /// Reads a picture on this Mac. Frames are in points from the top left.
    static func read(_ image: NSBitmapImageRep) -> [(text: String, frame: CGRect)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        try! VNImageRequestHandler(cgImage: image.cgImage!).perform([request])
        return (request.results ?? []).compactMap { found in
            guard let text = found.topCandidates(1).first?.string else { return nil }
            let box = found.boundingBox
            return (text, CGRect(x: box.minX * image.size.width, y: (1 - box.maxY) * image.size.height,
                                 width: box.width * image.size.width, height: box.height * image.size.height))
        }
    }

    static let long = "底色用米白还是浅灰，封面标题要不要跟着改成同一套颜色，另外封底是否留白，三处要一起定下来才能往下画"

    static func pictures() {
        let works = [work("dispatch:1", "画封面", of: 5, in: ["codex:1"]), work("b", "校对目录", of: 3, in: ["codex:2"]),
                     work("dispatch:2", "翻译说明", of: 8, in: ["codex:3", "codex:4"]), work("dispatch:3", "装订样书", "open", in: ["codex:5"], stage: "在办"),
                     work("e", "补页码")]
        let store = store("pictures", works, [event("q", "question", long, minute: 1, ["dispatch:1"], in: "codex:1"),
                                              event("r", "ready", "校样可看", minute: 2, ["b"], in: "codex:2"),
                                              event("x", "question", "要不要加页", minute: 3, [], in: nil)])
        let brief = TaskBrief(tasks: [task("codex:3", "working", .running)], work: store, inbox: AnswerInbox(),
                              resolutions: resolutions("pictures"), now: start)
        let view = NSHostingView(rootView: TaskPreview(theme: .pixel, brief: brief))
        view.frame.size = view.fittingSize
        view.layoutSubtreeIfNeeded()
        precondition(view.frame.width == 304 && view.frame.height < 480, "\(view.frame.height)")
        let text = read(snapshot(view, "预览")).map(\.text).joined(separator: "|")
        print("preview \(Int(view.frame.height)) pt: \(text)")
        // A name and its progress on every line, and one line for what is left out.
        for word in ["画封面", "2/5", "翻译说明", "装订样书", "在办", "校对目录", "另有"] { precondition(text.contains(word), "\(word) not in \(text)") }
        // No requests, results, conversations or projects, and no report that has nothing to show.
        for word in ["底色", "可看", "加页", "对话", "Codex", "合成", "补页码"] { precondition(!text.contains(word), "\(word) in \(text)") }
    }

    /// Coming to the page with an item opens it and scrolls to it, wherever it is. Buttons do not answer in a window
    /// that is never shown, so clicks are left to a run of the app.
    static func page() {
        guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else { print("Work page not drawn: no separate home"); return }
        let names = ["抄录序言", "描摹插图", "裁切边角", "调配油墨", "试印样张", "缝合书脊", "粘贴环衬", "压平封皮", "烫印书名", "检查漏页",
                     "包装成册", "填写标签", "登记入库", "通知领取"]
        let many = names.enumerated().map { work("dispatch:\($0.offset + 10)", $0.element, "open", stage: "在办") }
        let old = (10...80).map { work("h\($0)", "旧事\($0)", "done", day: 5) }
        let store = store("page", many + old + [work("dispatch:a", "画封面", of: 5, day: 13, in: ["codex:1", "codex:2"]),
                                                work("dispatch:p", "排目录", of: 5, day: 12, in: ["codex:1", "codex:3"]),
                                                work("z", "旧海报", "done", day: 1, in: ["codex:4"])],
                          [event("q", "question", "底色用米白还是浅灰", minute: 1, ["dispatch:a"], in: "codex:1"),
                           event("x", "question", "要不要加页", minute: 2, [], in: nil)])
        let size = CGSize(width: 418, height: 420)
        func show(_ id: String?, _ name: String) -> String {
            var focus = id
            let window = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let view = NSHostingView(rootView: WorkPage(
                work: store, library: ConversationLibrary(), tasks: [], focus: Binding(get: { focus }, set: { focus = $0 }),
                onOpen: { _ in }, onLocate: { _, _, _ in }, source: { _ in {} }, onFinish: { _ in }, isHandled: { _ in false },
                empty: AnyView(EmptyView()))
                .frame(width: size.width, height: size.height).background(Color.white)
                .environment(\.panelTheme, PanelTheme.pixel.stationery).environment(\.deskReading, true).environment(\.colorScheme, .light))
            window.contentView = view
            for _ in 0..<3 { RunLoop.main.run(until: Date().addingTimeInterval(0.2)); view.layoutSubtreeIfNeeded() }
            let text = read(snapshot(view, name)).map(\.text).joined(separator: "|")
            precondition(focus == nil && !window.isVisible)
            return text
        }
        let top = show(nil, "任务页")
        precondition(top.contains("画封面") && !top.contains("排目录") && !top.contains("整理"), top)
        // Names and progress only, as many as fit, under one line for the question that belongs to no work.
        let shown = names.filter { top.contains($0) }.count
        print("first screen: \(shown + 1) tasks: \(top)")
        precondition(shown >= 8 && top.contains("另有"), top)
        for word in ["底色", "加页", "对话", "Codex", "合成"] { precondition(!top.contains(word), "\(word) in \(top)") }
        // Two items share a conversation; each way back leads to its own.
        let first = show("dispatch:a", "任务页-画封面"), second = show("dispatch:p", "任务页-排目录")
        precondition(first.contains("画封面") && !first.contains("整理") && !first.contains("关联对话") && first.contains("对话"), first)
        precondition(second.contains("目录") && !second.contains("整理") && !second.contains("关联对话") && !second.contains("画封面"), second)
        // What is finished stays closed until it is asked for.
        precondition(second.contains("历史") && !second.contains("旧事"), second)
        // Far down the history.
        let last = show("z", "任务页-历史")
        precondition(last.contains("旧海报") && !last.contains("整理") && !last.contains("关联对话"), last)
        _ = show("gone", "任务页-已不在")
        print("Work page opens and scrolls to the item asked for")
    }
}
