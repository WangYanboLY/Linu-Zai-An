import Foundation

// GoalProjection 的合成自测。数据全部自造，不读文件，不联网。
//   swiftc GoalProjection.swift test_goal_projection.swift -o test_goal_projection && ./test_goal_projection

@main
struct GoalProjectionTests {
    private var checks = 0
    private var failures: [String] = []

    static func main() {
        var tests = GoalProjectionTests()
        tests.documentedShape()
        tests.unknownKeysAndNulls()
        tests.severalStepsInOneGoal()
        tests.sameConversationInTwoGoals()
        tests.sameTitleDifferentGoals()
        tests.severalClaimants()
        tests.goalWithoutSteps()
        tests.sharedNumbers()
        tests.repeatedRecords()
        tests.badRecords()
        tests.dispatchedButUnclaimed()
        tests.wordsForEachStage()
        tests.twoPeopleTwoSteps()
        tests.rereading()
        tests.returnedAfterDelivery()
        tests.acceptedStaysAccepted()
        tests.deliveredIsNotAccepted()
        tests.noGoalNoTask()
        tests.unprovenChanges()
        tests.onlyTheTargetChanges()
        tests.orderOfTime()
        tests.namesDoNotMatter()

        tests.failures.forEach { print("未通过：\($0)") }
        print("\(tests.checks) 项断言，\(tests.failures.count) 项未通过")
        exit(tests.failures.isEmpty ? 0 : 1)
    }

    private mutating func expect<Value: Equatable>(_ got: Value, _ want: Value, _ what: String, line: Int = #line) {
        checks += 1
        if got != want { failures.append("第 \(line) 行，\(what)。得到 \(got)，应为 \(want)") }
    }

    // MARK: 解析

    private mutating func documentedShape() {
        let sheet = GoalSheet.decode(json("""
        {"goals":[{"task_id":"G7","title":"完成花历","status":"在办","deliverable":"花历样书","done_when":"校样获验收",
        "steps":[{"task_id":"G7","step_id":"s2","title":"校对节气","status":"在办","claimants":["甲"],
        "conversation_ids":["c7","c8"],"evidence":["r7"],"deliverable":"校样","done_when":"节气无误"}]}]}
        """))
        let step = GoalStep(
            taskID: "G7", stepID: "s2", title: "校对节气", status: "在办", claimants: ["甲"],
            conversationIDs: ["c7", "c8"], evidence: ["r7"], deliverable: "校样", doneWhen: "节气无误"
        )
        let goal = GoalGroup(
            taskID: "G7", title: "完成花历", status: "在办", deliverable: "花历样书", doneWhen: "校样获验收", steps: [step]
        )
        expect(sheet, GoalSheet(goals: [goal]), "各字段照名读入")
        expect(sheet?.project([]), [goal], "干净的快照投影后不变")
        expect([goal.id, step.id], ["G7", "s2"], "组和步的标识")

        let changes = GoalChange.decode(json("""
        [{"task_id":"G7","step_id":"s2","kind":"claim","actor":"乙","conversation_id":"c9",
        "at":"2030-01-01T00:00:00Z","evidence":"r8","verified":true}]
        """))
        expect(changes, [GoalChange(
            taskID: "G7", stepID: "s2", kind: "claim", actor: "乙", conversationID: "c9",
            at: "2030-01-01T00:00:00Z", evidence: "r8", verified: true
        )], "变更各字段照名读入")
        var claimed = step
        claimed.claimants = ["甲", "乙"]
        claimed.conversationIDs = ["c7", "c8", "c9"]
        claimed.evidence = ["r7", "r8"]
        expect(sheet?.project(changes).first?.steps, [claimed], "认领并入对应的步骤")
    }

    private mutating func unknownKeysAndNulls() {
        let groups = project("""
        {"version":3,"goals":[{"task_id":"堤","title":null,"status":null,"owner":{"name":"舟"},"deliverable":null,"done_when":null,
        "steps":[{"task_id":null,"step_id":"一","title":null,"claimants":null,"conversation_ids":null,"evidence":null,"weight":0.5}]},
        {"task_id":"坝","steps":null}]}
        """)
        expect(groups, [
            GoalGroup(taskID: "堤", steps: [GoalStep(taskID: "堤", stepID: "一")]),
            GoalGroup(taskID: "坝"),
        ], "未知键不碍事，空值和缺项读成空")
    }

    // MARK: 归组

    private mutating func severalStepsInOneGoal() {
        let groups = project("""
        {"goals":[{"task_id":"桥","title":"修桥","status":"在办","steps":[
        {"task_id":"桥","step_id":"9","title":"打桩","status":"已验","claimants":["林"],"conversation_ids":["a","b"]},
        {"task_id":"桥","step_id":"2","title":"铺面","status":"在办","claimants":["禾"],"conversation_ids":["b","c"]},
        {"task_id":"桥","step_id":"5","title":"栏杆","status":"派出"}]}]}
        """)
        expect(groups.map(\.id), ["桥"], "多步仍是一组")
        expect(groups.first?.steps.map(\.id), ["9", "2", "5"], "步骤照原来的先后")
        expect(groups.first?.memberIDs, ["桥", "9", "2", "5"], "成员只有本组任务号和步骤号")
        expect(groups.first?.conversationIDs, ["a", "b", "c"], "本组对话不重复")
        expect(GoalGroup.ownerMap(groups), ["桥": "桥", "9": "桥", "2": "桥", "5": "桥"], "成员号都查得到大任务")
    }

    private mutating func sameConversationInTwoGoals() {
        let sheet = """
        {"goals":[
        {"task_id":"桥","steps":[{"task_id":"桥","step_id":"1","status":"派出","conversation_ids":["谈"]}]},
        {"task_id":"渠","steps":[{"task_id":"渠","step_id":"2","status":"派出","conversation_ids":["谈"]}]}]}
        """
        expect(project(sheet).map(\.conversationIDs), [["谈"], ["谈"]], "同一对话可在两组")
        expect(project(sheet).map(\.memberIDs), [["桥", "1"], ["渠", "2"]], "同一对话不使两组相并")
        let after = project(sheet, [change("claim", "林", "渠", "2", minute: 1, evidence: "证", conversation: "谈")])
        expect(after.flatMap { $0.steps.map(\.claimants) }, [[], ["林"]], "在同一对话里认领，只算写明的那一步")
    }

    private mutating func sameTitleDifferentGoals() {
        let groups = project("""
        {"goals":[
        {"task_id":"甲-1","title":"修桥","steps":[{"task_id":"甲-1","step_id":"x","title":"打桩","claimants":["林"]}]},
        {"task_id":"甲-2","title":"修桥","steps":[{"task_id":"甲-2","step_id":"y","title":"打桩","claimants":["林"]}]}]}
        """)
        expect(groups.map(\.id), ["甲-1", "甲-2"], "标题、前缀和人都相同，仍是两个目标")
        expect(groups.map { $0.steps.map(\.id) }, [["x"], ["y"]], "同名步骤各归各组")
    }

    private mutating func severalClaimants() {
        let groups = project("""
        {"goals":[{"task_id":"桥","steps":[
        {"task_id":"桥","step_id":"1","title":"打桩","status":"在办","claimants":["林","禾"],"conversation_ids":["a"],"evidence":["p"]},
        {"task_id":"桥","step_id":"2","title":"铺面","status":"在办","claimants":["林"]},
        {"task_id":"桥","step_id":"1","status":"在办","claimants":["禾","舟"],"conversation_ids":["b","a"],"evidence":["q","p"]}]}]}
        """)
        expect(groups.first?.steps.map(\.id), ["1", "2"], "同一步的两条记录并成一步")
        let shared = groups.first?.steps.first
        expect(shared?.claimants, ["林", "禾", "舟"], "同一步可以多人认领")
        expect(shared?.conversationIDs, ["a", "b"], "同一步可以有多个对话")
        expect(shared?.evidence, ["p", "q"], "两条记录的证据都在")
        expect(shared?.title, "打桩", "文字以先登记的为准")
    }

    private mutating func goalWithoutSteps() {
        let groups = project("""
        {"goals":[{"task_id":"堤","title":"筑堤","status":"派出","deliverable":"堤图","done_when":"过汛"},{"task_id":"坝"}]}
        """)
        expect(groups, [
            GoalGroup(taskID: "堤", title: "筑堤", status: "派出", deliverable: "堤图", doneWhen: "过汛"),
            GoalGroup(taskID: "坝"),
        ], "没有步骤的大目标照样显示，不补步骤和状态")
        expect(groups.map(\.memberIDs), [["堤"], ["坝"]], "成员只有任务号")
        expect(groups.map(\.conversationIDs), [[], []], "没有登记的对话")
    }

    private mutating func sharedNumbers() {
        let sheet = """
        {"goals":[
        {"task_id":"桥","steps":[{"task_id":"桥","step_id":"1","title":"打桩","status":"派出"},{"task_id":"桥","step_id":"2"}]},
        {"task_id":"渠","steps":[{"task_id":"渠","step_id":"1","title":"放线","status":"派出"},{"task_id":"桥","step_id":"4"},
        {"task_id":"渠","step_id":"堤"}]},
        {"task_id":"堤"}]}
        """
        let groups = project(sheet)
        expect(groups.map(\.memberIDs), [["桥", "1", "2"], ["渠", "1", "堤"], ["堤"]], "同号步骤各留在自己组，写明属别组的不收")
        expect(groups.compactMap { $0.steps.first?.title }, ["打桩", "放线"], "同号不使两组相并")
        expect(GoalGroup.ownerMap(groups), ["桥": "桥", "渠": "渠", "2": "桥"], "归属有歧义的号不收，包括与别的任务号相同的")
        expect(GoalGroup.ownerMap(groups + groups), GoalGroup.ownerMap(groups), "同一组出现两次不算歧义")
        expect(GoalGroup.ownerMap([GoalGroup(steps: [GoalStep(stepID: "1")])]), [:], "没有任务号的组查不出归属")
        let after = project(sheet, [change("claim", "林", "渠", "1", minute: 1, evidence: "证")])
        expect(after.compactMap { $0.steps.first?.claimants }, [[], ["林"]], "同号步骤按任务号分清")

        let own = project(#"{"goals":[{"task_id":"桥","steps":[{"task_id":"桥","step_id":"桥"}]}]}"#)
        expect(own.map(\.memberIDs), [["桥"]], "步骤号与本组任务号相同，只列一次")
        expect(GoalGroup.ownerMap(own), ["桥": "桥"], "同一组内重号不算歧义")
    }

    private mutating func repeatedRecords() {
        let groups = project("""
        {"goals":[
        {"task_id":"桥","title":"修桥","status":"已验","steps":[
        {"task_id":"桥","step_id":"1","title":"打桩","status":"待验","claimants":["林"]},
        {"task_id":"桥","step_id":"1","title":"改打桩","status":"在办","claimants":["禾"],"done_when":"承重合格"}]},
        {"task_id":"渠","title":"开渠"},
        {"task_id":"桥","title":"另一个名字","status":"在办","deliverable":"新桥","steps":[
        {"task_id":"桥","step_id":"2","status":"已验"},{"task_id":"桥","step_id":"2","status":"待验"},
        {"task_id":"桥","step_id":"3","status":"派出"},{"task_id":"桥","step_id":"3","status":"在办","claimants":["舟"]}]}]}
        """)
        expect(groups.map(\.title), ["修桥", "开渠"], "同一任务号并成一组，位置和标题照第一次出现")
        expect(groups.first?.status, "在办", "同一目标两种总阶段，取进展较少的")
        expect(groups.first?.steps.map(\.id), ["1", "2", "3"], "两处登记的步骤依次相接")
        expect(groups.first?.steps.map(\.status), ["在办", "待验", "在办"], "同一步两种状态，取进展较少的")

        let twice = project("""
        {"goals":[{"task_id":"渠","steps":[
        {"task_id":"渠","step_id":"1"},
        {"task_id":"渠","step_id":"2","title":"开挖","status":"在办","claimants":["林"],"deliverable":"土方","done_when":"见底"},
        {"task_id":"渠","step_id":"3","status":"待验"}]},
        {"task_id":"渠","title":"开渠","status":"已验","deliverable":"新渠","done_when":"通水","steps":[
        {"task_id":"渠","step_id":"1","title":"放线","status":"已验","deliverable":"线图","done_when":"复测相符"},
        {"task_id":"渠","step_id":"2","title":"改名","status":"待验","claimants":["林"],"deliverable":"改交","done_when":"改成"},
        {"task_id":"渠","step_id":"3","status":"已交"}]},
        {"task_id":"渠","title":"改名","deliverable":"改交","done_when":"改成"}]}
        """)
        expect(twice, [
            GoalGroup(taskID: "渠", title: "开渠", status: "已验", deliverable: "新渠", doneWhen: "通水", steps: [
                GoalStep(taskID: "渠", stepID: "1", title: "放线", status: "已验", deliverable: "线图", doneWhen: "复测相符"),
                GoalStep(
                    taskID: "渠", stepID: "2", title: "开挖", status: "在办", claimants: ["林"], deliverable: "土方", doneWhen: "见底"
                ),
                GoalStep(taskID: "渠", stepID: "3", status: "待验"),
            ]),
        ], "各项以先写的为准，先一条没写的由后一条补上")
    }

    private mutating func badRecords() {
        let groups = project("""
        {"goals":[null,5,"x",[],{},{"title":"没有编号"},{"task_id":12,"title":"编号不是文字"},{"task_id":"  "},
        {"task_id":" 桥 ","title":["不是文字"],"status":"在办","steps":[null,"x",{"title":"没有编号"},{"step_id":7},
        {"step_id":"1","status":"在办","claimants":["林",null,3,""," 林 "],"conversation_ids":"不是数组","evidence":[["x"],"证"]}]},
        {"task_id":"渠","title":"开渠","steps":"不是数组"}]}
        """)
        expect(groups, [
            GoalGroup(taskID: "桥", status: "在办", steps: [
                GoalStep(taskID: "桥", stepID: "1", status: "在办", claimants: ["林"], evidence: ["证"]),
            ]),
            GoalGroup(taskID: "渠", title: "开渠"),
        ], "坏条目只丢它自己，好的都在")

        for text in ["", "不是 JSON", "[]", "7", #"{"goals":7}"#, #"{"goals":[{"task_id":"桥"}"#] {
            expect(GoalSheet.decode(json(text)), nil, "整份读不懂：\(text)")
        }
        for text in ["{}", #"{"goals":null}"#, #"{"goals":[]}"#] {
            expect(GoalSheet.decode(json(text)), GoalSheet(), "没有目标的任务单：\(text)")
        }

        let changes = GoalChange.decode(json("""
        [null,5,"x",{"task_id":"桥","step_id":"1","kind":"claim","actor":"禾","at":"2031-05-06T08:00:00Z","evidence":"证二",
        "verified":true,"note":"多余的键","conversation_id":null},{"task_id":"桥","verified":"true"}]
        """))
        expect(changes, [
            GoalChange(
                taskID: "桥", stepID: "1", kind: "claim", actor: "禾",
                at: "2031-05-06T08:00:00Z", evidence: "证二", verified: true
            ),
            GoalChange(taskID: "桥"),
        ], "坏变更略过，缺项读成空，核实标记只认布尔值")
        for text in ["", "不是 JSON", "{}", "null"] {
            expect(GoalChange.decode(json(text)), [], "不是变更数组：\(text)")
        }
    }

    // MARK: 认领和交件

    private mutating func dispatchedButUnclaimed() {
        let groups = project("""
        {"goals":[{"task_id":"桥","status":"在办","steps":[
        {"task_id":"桥","step_id":"1","status":"派出","acceptor":"舟","mentions":["禾"],"conversation_ids":["a"],"evidence":["p"]},
        {"task_id":"桥","step_id":"2","status":"在办","claimants":[]},
        {"task_id":"桥","step_id":"3","status":"在办","claimants":[" "]},
        {"task_id":"桥","step_id":"4","status":"派出","claimants":["林"]},
        {"task_id":"桥","step_id":"5","status":"待验"},
        {"task_id":"桥","step_id":"6"}]}]}
        """)
        expect(groups.first?.steps.map(\.status), ["待领", "待领", "待领", "在办", "待验", ""], "没有人认领的派出和在办仍待领")
        expect(groups.first?.steps.map(\.claimants), [[], [], [], ["林"], [], []], "验收人和被点名的人不算认领")
        expect(groups.first?.steps.first?.evidence, ["p"], "派出的证据还在")
        let idle = project(#"{"goals":[{"task_id":"渠","steps":[{"step_id":"1","status":"派出"},{"step_id":"2"}]}]}"#)
        expect(idle.first?.status, "待领", "没有一步有人认领，总阶段也只是待领")
    }

    private mutating func wordsForEachStage() {
        func status(_ word: String, _ claimants: [String], _ changes: [GoalChange] = []) -> String {
            let step = GoalStep(stepID: "1", status: word, claimants: claimants)
            return GoalSheet(goals: [GoalGroup(taskID: "桥", steps: [step])]).project(changes)[0].steps[0].status
        }
        let claim = change("claim", "禾", "桥", "1", minute: 1, evidence: "领")
        let deliver = change("deliver", "禾", "桥", "1", minute: 2, evidence: "交")
        for word in ["待领", "待认领", "派出", "已派出"] {
            expect(status(word, []), "待领", "\(word)，没有人认领")
            expect(status(word, ["林"]), "在办", "\(word)，已有人认领")
        }
        for word in ["待验", "待验收", "验收中", "已交", "已交件", "已交付"] {
            expect(status(word, ["林"], [claim, deliver]), word, "\(word) 不因认领或交件改动")
        }
        for word in ["在办", "退补", "暂停"] {
            expect(status(word, ["林"], [claim]), "在办", "\(word)，又有人认领")
            expect(status(word, ["禾"], [claim]), word, "\(word)，原认领人的认领不改它")
            expect(status(word, ["禾"], [deliver]), "待验", "\(word)，认领人交件")
        }
        expect(status("", ["林"]), "", "没写状态的照空")
        expect(status("", ["禾"], [claim]), "在办", "没写状态，认领后在办")
    }

    /// 一个没写总阶段的目标，两步都已派出，没有人认领。
    private static let twoSteps = """
    {"goals":[{"task_id":"桥","title":"修桥","steps":[
    {"task_id":"桥","step_id":"1","title":"打桩","status":"派出","conversation_ids":["派一"],"evidence":["派一证"],"deliverable":"桩"},
    {"task_id":"桥","step_id":"2","title":"铺面","status":"派出","conversation_ids":["派二"],"evidence":["派二证"]}]}]}
    """

    /// 两个人依次接手两步，各自交件。
    private static let relay = [
        change("claim", "林", "桥", "1", minute: 1, evidence: "领一", conversation: "林谈"),
        change("deliver", "林", "桥", "1", minute: 2, evidence: "交一", conversation: "林谈", deliverable: "木桩"),
        change("claim", "禾", "桥", "2", minute: 3, evidence: "领二", conversation: "禾谈"),
        change("deliver", "禾", "桥", "2", minute: 4, evidence: "交二", conversation: "禾谈二"),
    ]

    private mutating func twoPeopleTwoSteps() {
        let stages = (0...4).map { count -> [String] in
            let goal = project(Self.twoSteps, Array(Self.relay.prefix(count)))[0]
            return [goal.status] + goal.steps.map(\.status)
        }
        expect(stages, [
            ["待领", "待领", "待领"],
            ["在办", "在办", "待领"],
            ["在办", "待验", "待领"],
            ["在办", "待验", "在办"],
            ["待验", "待验", "待验"],
        ], "依次接手和交件，每次只动一步")

        let steps = project(Self.twoSteps, Self.relay)[0].steps
        expect(steps.map(\.claimants), [["林"], ["禾"]], "各步只记自己的认领人")
        expect(steps.map(\.conversationIDs), [["派一", "林谈"], ["派二", "禾谈", "禾谈二"]], "对话接在原有的后面")
        expect(steps.map(\.evidence), [["派一证", "领一", "交一"], ["派二证", "领二", "交二"]], "原证据保留，新证据接在后面")
        expect(steps.map(\.deliverable), ["木桩", ""], "交件写了交付就用它，没写的照旧")

        let receipt = [
            change("claim", "舟", "桥", "2", minute: 1, evidence: "同一张"),
            change("deliver", "舟", "桥", "2", minute: 2, evidence: "同一张"),
        ]
        let single = project(Self.twoSteps, receipt)[0].steps[1]
        expect(single.status, "待验", "认领和交件用同一份证据，也都算")
        expect(single.evidence, ["派二证", "同一张"], "同一份证据只记一次")
    }

    private mutating func rereading() {
        let once = project(Self.twoSteps, Self.relay)
        expect(project(Self.twoSteps, Self.relay), once, "同样的输入再读一遍")
        expect(project(Self.twoSteps, Self.relay + Self.relay), once, "整批重放")
        expect(project(Self.twoSteps, Self.relay.reversed()), once, "倒着给，结果照发生先后")
        expect(project(Self.twoSteps, Self.relay + Self.relay.prefix(1)), once, "交件之后又见旧认领，不退回在办")
        expect(GoalSheet(goals: once).project(Self.relay), once, "快照已并入这些变更，再给一遍也不变")
        expect(GoalSheet(goals: once).project(Array(Self.relay.prefix(1))), once, "快照已待验，只重放旧认领也不变")
        expect(GoalSheet(goals: once).project([]), once, "投影结果再投影不变")

        let late = project(Self.twoSteps, Self.relay + [change("claim", "舟", "桥", "1", minute: 9, evidence: "领三")])
        expect(late[0].steps[0].status, "待验", "交件之后又有人认领，仍待验")
        expect(late[0].steps[0].claimants, ["林", "舟"], "后来的认领人照记")

        let early = [
            change("deliver", "舟", "桥", "2", minute: 1, evidence: "先交"),
            change("claim", "舟", "桥", "2", minute: 2, evidence: "后领"),
        ]
        let started = project(Self.twoSteps, early)
        expect(started[0].steps[1].status, "在办", "认领之前的交件不算")
        expect(GoalSheet(goals: started).project(early), started, "快照记下认领后再读，之前的交件仍不算")
    }

    private mutating func returnedAfterDelivery() {
        let returned = """
        {"goals":[{"task_id":"桥","steps":[
        {"task_id":"桥","step_id":"1","status":"在办","claimants":["林"],"evidence":["派一证","领一","交一","退一"]},
        {"task_id":"桥","step_id":"2","status":"退补","claimants":["禾"],"evidence":["派二证","领二","交二"]}]}]}
        """
        expect(project(returned, Self.relay)[0].steps.map(\.status), ["在办", "退补"], "快照已记下交件又退回，旧交件不再算")
        let again = Self.relay + [
            change("deliver", "林", "桥", "1", minute: 8, evidence: "再交一"),
            change("deliver", "禾", "桥", "2", minute: 9, evidence: "再交二"),
        ]
        expect(project(returned, again)[0].steps.map(\.status), ["待验", "待验"], "退回后重新交件，回到待验")
        let handover = [change("claim", "舟", "桥", "2", minute: 7, evidence: "接手")]
        expect(project(returned, handover)[0].steps[1].status, "在办", "退回后换人接手，算在办")

        let resumed = """
        {"goals":[{"task_id":"桥","steps":[
        {"task_id":"桥","step_id":"1","status":"在办","claimants":["林","禾"],"evidence":["再领"]}]}]}
        """
        let earlier = change("deliver", "林", "桥", "1", minute: 2, evidence: "交一")
        let reclaimed = change("claim", "林", "桥", "1", minute: 5, evidence: "再领")
        let later = change("deliver", "林", "桥", "1", minute: 8, evidence: "再交")
        let other = change("deliver", "禾", "桥", "1", minute: 2, evidence: "禾交")
        expect(project(resumed, [earlier, reclaimed])[0].steps[0].status, "在办", "快照已记下本人再次认领，之前的交件不再算")
        expect(project(resumed, [earlier, reclaimed, later])[0].steps[0].status, "待验", "再次认领之后的交件照算")
        expect(project(resumed, [other, reclaimed])[0].steps[0].status, "待验", "别人再次认领，不妨碍本人的交件")
    }

    private mutating func acceptedStaysAccepted() {
        let words = ["已验", "已验收", "验收通过", "完成", "已完成", "办结", "已办结", "结案", "已结案", "归档", "已归档"]
        for status in words {
            let sheet = """
            {"goals":[{"task_id":"桥","status":"在办","steps":[
            {"task_id":"桥","step_id":"1","status":"\(status)","claimants":["林"],"evidence":["旧证"],"deliverable":"桩"}]}]}
            """
            let changes = [
                change("claim", "林", "桥", "1", minute: 1, evidence: "领一"),
                change("claim", "禾", "桥", "1", minute: 2, evidence: "领二"),
                change("deliver", "林", "桥", "1", minute: 3, evidence: "交一", deliverable: "新桩"),
            ]
            expect(project(sheet, changes), project(sheet), "\(status) 的步骤不因认领或交件重开")
        }
    }

    private mutating func deliveredIsNotAccepted() {
        let sheet = """
        {"goals":[{"task_id":"桥","steps":[
        {"task_id":"桥","step_id":"1","status":"待验","claimants":["林"],"evidence":["旧证"],"deliverable":"桩"}]}]}
        """
        let joined = project(sheet, [
            change("claim", "舟", "桥", "1", minute: 5, evidence: "领"),
            change("deliver", "舟", "桥", "1", minute: 6, evidence: "交", deliverable: "新桩"),
        ])
        expect(joined[0].steps, [
            GoalStep(
                taskID: "桥", stepID: "1", status: "待验", claimants: ["林", "舟"], evidence: ["旧证", "领", "交"], deliverable: "新桩"
            ),
        ], "待验时又有人认领并交件，都记下，仍是待验")

        func overall(_ goal: String, _ steps: [String]) -> String {
            let entries = steps.enumerated().map { index, status in
                GoalStep(stepID: "\(index)", status: status, claimants: ["林"])
            }
            return GoalSheet(goals: [GoalGroup(taskID: "桥", status: goal, steps: entries)]).project([])[0].status
        }
        expect(overall("", ["待验", "待验"]), "待验", "各步都交件，只算待验")
        expect(overall("", ["已验", "已验"]), "待验", "各步都验过，大目标仍未验")
        expect(overall("", ["已验", "待验"]), "待验", "有已验有待验")
        expect(overall("", ["已验", "在办"]), "在办", "有一步在办")
        expect(overall("", ["已验", ""]), "在办", "有一步状态不明")
        expect(overall("", ["暂停", "暂停"]), "暂停", "各步一致的说法照写")
        expect(overall("", ["", ""]), "", "都没写就不说")
        expect(overall("在办", ["已验", "已验"]), "在办", "原单总阶段优先")
        expect(overall("已验", ["在办", "待验"]), "已验", "原单总阶段优先，步骤没完也照写")
    }

    // MARK: 不造、不乱收

    private mutating func noGoalNoTask() {
        expect(project(#"{"goals":[]}"#, Self.relay), [], "没有目标，变更不造任务")
        let sheet = #"{"goals":[{"task_id":"堤","title":"筑堤"}]}"#
        expect(project(sheet, Self.relay), project(sheet), "目标不在单上，变更不造目标")
        let changes = [change("claim", "林", "堤", "1", minute: 1, evidence: "证"), change("claim", "林", "堤", "", minute: 2, evidence: "证")]
        expect(project(sheet, changes), project(sheet), "步骤不在单上，变更不造步骤")
    }

    private mutating func unprovenChanges() {
        let sheet = """
        {"goals":[
        {"task_id":"桥","steps":[{"task_id":"桥","step_id":"1","status":"派出"},
        {"task_id":"桥","step_id":"2","status":"在办","claimants":["林"],"evidence":["旧证"]}]},
        {"task_id":"渠","steps":[{"task_id":"渠","step_id":"3","status":"派出"}]}]}
        """
        var timeless = change("claim", "禾", "桥", "1", minute: 1, evidence: "证")
        timeless.at = ""
        var vague = timeless
        vague.at = "昨天"
        var ignored: [(String, GoalChange)] = [
            ("未核实的认领", change("claim", "禾", "桥", "1", minute: 1, evidence: "证", verified: false)),
            ("未核实的交件", change("deliver", "林", "桥", "2", minute: 1, evidence: "证", verified: false)),
            ("步骤不在单上", change("claim", "禾", "桥", "8", minute: 1, evidence: "证")),
            ("步骤属别组", change("claim", "禾", "桥", "3", minute: 1, evidence: "证")),
            ("任务号不在单上", change("claim", "禾", "堤", "1", minute: 1, evidence: "证")),
            ("没写任务号", change("claim", "禾", "", "1", minute: 1, evidence: "证")),
            ("没写步骤号", change("claim", "禾", "桥", "", minute: 1, evidence: "证")),
            ("缺证的认领", change("claim", "禾", "桥", "1", minute: 1, evidence: "")),
            ("缺证的交件", change("deliver", "林", "桥", "2", minute: 1, evidence: "")),
            ("没写是谁", change("claim", "", "桥", "1", minute: 1, evidence: "证")),
            ("没写时间", timeless),
            ("时间读不出", vague),
            ("替别人交件", change("deliver", "禾", "桥", "2", minute: 1, evidence: "证", deliverable: "面")),
            ("没有人认领就交件", change("deliver", "禾", "桥", "1", minute: 1, evidence: "证")),
        ]
        for kind in ["mention", "relay", "assign", "accept", ""] {
            ignored.append(("\(kind)，当事人还没认领", change(kind, "禾", "桥", "1", minute: 1, evidence: "证")))
            ignored.append(("\(kind)，当事人已认领", change(kind, "林", "桥", "2", minute: 1, evidence: "证")))
        }
        for (name, change) in ignored {
            expect(project(sheet, [change]), project(sheet), "\(name)，不算")
        }

        let delivered = change("deliver", "林", "桥", "2", minute: 1, evidence: "交")
        let mentioned = change("mention", "林", "桥", "2", minute: 2, evidence: "旧证")
        expect(project(sheet, [delivered, mentioned]), project(sheet, [delivered]), "点名不影响别的变更")

        let early = [
            change("deliver", "禾", "桥", "1", minute: 1, evidence: "先交", deliverable: "桩"),
            change("claim", "禾", "桥", "1", minute: 2, evidence: "后领"),
        ]
        let step = project(sheet, early)[0].steps[0]
        expect([step.status, step.deliverable], ["在办", ""], "认领之前的交件不算")
        expect(step.evidence, ["后领"], "没算的交件不留证据")
    }

    private mutating func onlyTheTargetChanges() {
        let sheet = """
        {"goals":[
        {"task_id":"桥","title":"修桥","status":"派出","deliverable":"新桥","done_when":"通车","steps":[
        {"task_id":"桥","step_id":"1","title":"打桩","status":"派出","conversation_ids":["a"],"evidence":["p"],"deliverable":"桩","done_when":"承重合格"},
        {"task_id":"桥","step_id":"2","title":"铺面","status":"派出"}]},
        {"task_id":"渠","title":"开渠","steps":[{"task_id":"渠","step_id":"1","title":"打桩","status":"派出"}]}]}
        """
        var want = project(sheet)
        want[0].steps[0].status = "待验"
        want[0].steps[0].claimants = ["林"]
        want[0].steps[0].conversationIDs = ["a", "b"]
        want[0].steps[0].evidence = ["p", "领", "交"]
        expect(project(sheet, [
            change("claim", "林", "桥", "1", minute: 1, evidence: "领", conversation: "b"),
            change("deliver", "林", "桥", "1", minute: 2, evidence: "交"),
        ]), want, "只有目标那一步变，原单总阶段、其他步骤和其他组都不动")
    }

    private mutating func orderOfTime() {
        let claim = change("claim", "林", "桥", "1", minute: 1, evidence: "领")
        let deliver = change("deliver", "林", "桥", "1", minute: 1, evidence: "交")
        let cases: [(name: String, claimed: String, delivered: String, status: String)] = [
            ("时区不同，先领后交", "2031-05-06T16:01:00+08:00", "2031-05-06T08:02:00Z", "待验"),
            ("时区不同，先交后领", "2031-05-06T08:03:00Z", "2031-05-06T16:02:00+08:00", "在办"),
            ("相差不到一秒，先领后交", "2031-05-06T08:01:00.250Z", "2031-05-06T08:01:00.500Z", "待验"),
            ("相差不到一秒，先交后领", "2031-05-06T08:01:00.500Z", "2031-05-06T08:01:00.250Z", "在办"),
            ("同一时刻领和交", "2031-05-06T08:01:00Z", "2031-05-06T08:01:00Z", "待验"),
        ]
        for item in cases {
            var (first, second) = (claim, deliver)
            (first.at, second.at) = (item.claimed, item.delivered)
            for order in [[first, second], [second, first]] {
                expect(project(Self.twoSteps, order)[0].steps[0].status, item.status, item.name)
            }
        }
        let people = project(Self.twoSteps, [
            change("claim", "禾", "桥", "1", minute: 5, evidence: "后"),
            change("claim", "林", "桥", "1", minute: 3, evidence: "先"),
        ])
        expect(people[0].steps[0].claimants, ["林", "禾"], "认领人照认领先后")
        let together = project(Self.twoSteps, [
            change("claim", "禾", "桥", "1", minute: 5, evidence: "甲证"),
            change("claim", "林", "桥", "1", minute: 5, evidence: "乙证"),
        ])
        expect(together[0].steps[0].claimants, ["禾", "林"], "同一时刻认领的，照给出的先后")
    }

    private mutating func namesDoNotMatter() {
        // 编号、标题、人和对话全部换名后，结果也应只差这些名字。
        let names = ["桥": "Q-900", "修桥": "Harbour", "打桩": "7", "铺面": "s", "林": "Ana", "禾": "Bo", "1": "桥", "2": "0"]
        func renamed(_ text: String) -> String { names[text] ?? text }
        var goals = GoalSheet.decode(json(Self.twoSteps))!.goals
        for goal in goals.indices {
            goals[goal].taskID = renamed(goals[goal].taskID)
            goals[goal].title = renamed(goals[goal].title)
            goals[goal].steps = goals[goal].steps.map { rename($0, renamed) }
        }
        let changes = Self.relay.map { change -> GoalChange in
            var change = change
            change.taskID = renamed(change.taskID)
            change.stepID = renamed(change.stepID)
            change.actor = renamed(change.actor)
            return change
        }
        var want = project(Self.twoSteps, Self.relay)
        for goal in want.indices {
            want[goal].taskID = renamed(want[goal].taskID)
            want[goal].title = renamed(want[goal].title)
            want[goal].steps = want[goal].steps.map { rename($0, renamed) }
        }
        expect(GoalSheet(goals: goals).project(changes), want, "换掉全部名字和编号，结果照旧")
    }
}

// MARK: - 自造数据

private func json(_ text: String) -> Data { Data(text.utf8) }

private func project(_ sheet: String, _ changes: [GoalChange] = []) -> [GoalGroup] {
    guard let sheet = GoalSheet.decode(json(sheet)) else { fatalError("自测用的任务单写错了：\(sheet)") }
    return sheet.project(changes)
}

private func change(
    _ kind: String, _ actor: String, _ task: String, _ step: String, minute: Int, evidence: String,
    conversation: String = "", deliverable: String = "", verified: Bool = true
) -> GoalChange {
    GoalChange(
        taskID: task, stepID: step, kind: kind, actor: actor, conversationID: conversation,
        at: String(format: "2031-05-06T08:%02d:00Z", minute), evidence: evidence, verified: verified, deliverable: deliverable
    )
}

private func rename(_ step: GoalStep, _ renamed: (String) -> String) -> GoalStep {
    var step = step
    step.taskID = renamed(step.taskID)
    step.stepID = renamed(step.stepID)
    step.title = renamed(step.title)
    step.claimants = step.claimants.map(renamed)
    return step
}
