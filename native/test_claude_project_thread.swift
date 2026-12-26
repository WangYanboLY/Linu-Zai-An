import Foundation

private final class Fake: ClaudeProjectNode {
    private let storedRole: String, storedSubrole: String?, name: String?, text: String?
    private let enabled: Bool, kids: [Fake]
    private(set) var labelReads = 0, textReads = 0, childReads = 0

    init(_ role: String, _ name: String? = nil, subrole: String? = nil, text: String? = nil,
         enabled: Bool = true, _ kids: [Fake] = []) {
        storedRole = role; self.name = name; storedSubrole = subrole
        self.text = text; self.enabled = enabled; self.kids = kids
    }

    convenience init(_ role: String, _ kids: [Fake]) { self.init(role, nil, kids) }

    var role: String { storedRole }
    var subrole: String? { storedSubrole }
    var label: String? { labelReads += 1; return name }
    var statusText: String? { textReads += 1; return text }
    var isEnabled: Bool { enabled }
    var children: [ClaudeProjectNode] { childReads += 1; return kids }
}

private func group(_ kids: [Fake]) -> Fake { Fake("AXGroup", kids) }
private func button(_ name: String, enabled: Bool = true) -> Fake {
    Fake("AXButton", name, enabled: enabled)
}
private func words(_ text: String) -> Fake { Fake("AXStaticText", text, text: text) }
private func status(_ kids: [Fake]) -> Fake {
    Fake("AXGroup", subrole: "AXApplicationStatus", kids)
}
private func region(_ kids: [Fake]) -> Fake { Fake("AXGroup", "Thread messages", kids) }
private func panel(_ kids: [Fake]) -> Fake {
    Fake("AXGroup", "Threads", subrole: "AXLandmarkComplementary", kids)
}

private var failures = 0
private var checks = 0
private func expect(_ passed: Bool, _ name: String) {
    checks += 1
    if !passed { failures += 1 }
    print("\(passed ? "通过" : "失败") \(name)")
}

private let page = "https://claude.ai/epitaxy/project/chan_01Ab?thread=cmsg_02Cd"

private func read(_ kids: [Fake],
                  limits: ClaudeProjectThreadReader.Limits = .init()) -> ClaudeProjectThread? {
    ClaudeProjectThreadReader.read(pageURL: page, root: Fake("AXWebArea", kids), limits: limits)
}
private func state(_ kids: [Fake]) -> String? {
    read([panel([button("子线程"), region(kids)])])?.status
}

@main
private enum Main {
    static func main() {
        urls()
        signals()
        isolation()
        titles()
        limits()
        print("共 \(checks) 项，失败 \(failures) 项")
        exit(failures == 0 ? 0 : 1)
    }

    static func urls() {
        let link = ClaudeProjectLink(page)
        expect(link?.projectID == "chan_01Ab" && link?.threadID == "cmsg_02Cd" && link?.url == page,
               "接受规范链接")
        expect(ClaudeProjectLink("https://claude.ai/epitaxy/project/chan_01Ab?x=1&thread=cmsg_02Cd&y=2#z")?.url
               == page, "丢弃其他 query 与 fragment")
        let base = "https://claude.ai/epitaxy/project/"
        for raw in [
            "", "claude.ai/epitaxy/project/chan_1?thread=cmsg_1",
            "http://claude.ai/epitaxy/project/chan_1?thread=cmsg_1",
            "claude://claude.ai/epitaxy/project/chan_1?thread=cmsg_1",
            "https://www.claude.ai/epitaxy/project/chan_1?thread=cmsg_1",
            "https://claude.ai.evil.com/epitaxy/project/chan_1?thread=cmsg_1",
            "https://u@claude.ai/epitaxy/project/chan_1?thread=cmsg_1",
            "https://u:p@claude.ai/epitaxy/project/chan_1?thread=cmsg_1",
            "https://claude.ai:443/epitaxy/project/chan_1?thread=cmsg_1",
            "https://claude.ai/project/chan_1?thread=cmsg_1",
            base + "chan_1", base + "chan_1?thread=", base + "chan_1?thread=cmsg_",
            base + "chan_1#thread=cmsg_1", base + "chan_?thread=cmsg_1",
            base + "chan_1/?thread=cmsg_1", base + "chan_1/x?thread=cmsg_1",
            base + "chan_1%2Fx?thread=cmsg_1", base + "chan_1?thread=cmsg_1%20",
            base + "chan_1?thread=cmsg_1-2", base + "chan_甲?thread=cmsg_1",
            base + "chan_1?thread=cmsg_1&thread=cmsg_2",
            base + "chan_1?thread=cmsg_1&%74hread=cmsg_2", base + "abc?thread=cmsg_1"
        ] { expect(ClaudeProjectLink(raw) == nil, "拒绝 \(raw.isEmpty ? "空串" : raw)") }
        let root = Fake("AXWebArea", [region([button("Stop")])])
        expect(ClaudeProjectThreadReader.read(pageURL: base + "chan_1", root: root) == nil
               && root.childReads == 0, "链接无效时返回 nil 且不碰界面树")
    }

    static func signals() {
        expect(state([Fake("AXGroup", "Claude is working")]) == "working", "带名 group working")
        expect(state([status([words("Claude is working…")])]) == "working", "状态区单一文字 working")
        expect(state([status([Fake("AXImage", "Claude is working")])]) == "working", "状态区图像 working")
        expect(state([group([button("Stop")])]) == "working", "Stop")
        expect(state([button("Stop", enabled: false)]) == nil, "停用的 Stop 不算")
        expect(state([button("Stop sharing")]) == nil, "名字只是以 Stop 开头不算")
        expect(state([button("Allow once"), button("Deny")]) == "waiting", "Allow 与 Deny 成对为等待")
        expect(state([button("Allow once")]) == nil, "只有 Allow 不算")
        expect(state([button("Allow once", enabled: false), button("Deny", enabled: false)]) == nil,
               "已答复而停用的权限按钮不算")
        expect(state([Fake("AXGroup", "Awaiting input")]) == "waiting", "带名 group 等待")
        expect(state([button("Stop"), Fake("AXGroup", "Claude is working"),
                      button("Allow once"), button("Deny")]) == "waiting", "等待优先于 working")
        let none = read([panel([button("子线程"), region([group([words("你好")])])])])
        expect(none == ClaudeProjectThread(link: ClaudeProjectLink(page)!, title: "子线程", status: nil),
               "无证据只留链接和标题")
    }

    static func isolation() {
        let quiet = panel([button("子线程"), region([group([words("完成")])])])
        expect(read([group([Fake("AXGroup", "Claude is working"), button("Stop")]), quiet])?.status == nil,
               "主区 working 不串入")
        let rows = Fake("AXList", [group([button("子线程"), Fake("AXGroup", "Claude is working")])])
        expect(read([group([rows]), quiet])?.status == nil, "侧栏同名行 working 不串入")
        expect(read([panel([rows, button("子线程"), region([])])])?.status == nil, "面板内同名行不串入")
        expect(read([panel([region([]), button("Stop")])])?.status == nil, "区域之后的 Stop 不算")

        let body = [words("Claude is working"), Fake("AXHeading", "Claude is working", [words("Stop")]),
                    words("Allow once"), words("Deny"), Fake("AXLink", "Awaiting input"),
                    Fake("AXImage", "Claude is working"), Fake("AXTextArea", "Stop")]
        let item = words("Claude is working")
        let live = [words("Claude is working"), words("正文")]
        let article = Fake("AXGroup", "Claude is working", subrole: "AXDocumentArticle",
                           [group(body), Fake("AXList", [group([item])])])
        expect(state([article, status([group(live)])]) == nil, "正文里出现这些词不算")
        expect((body + live + [item, article]).allSatisfy { $0.labelReads == 0 && $0.textReads == 0 },
               "不读取正文节点文字")
        expect(body.allSatisfy { $0.childReads == 0 }, "不进入正文节点")

        let mainText = words("主区正文"), mainArticle = Fake("AXGroup", "主区", subrole: "AXDocumentArticle", [mainText])
        _ = read([group([mainArticle]), quiet])
        expect(mainArticle.labelReads == 0 && mainArticle.childReads == 0 && mainText.textReads == 0,
               "不读取主区消息")
    }

    static func titles() {
        func title(_ kids: [Fake]) -> String? { read(kids)?.title }
        expect(title([panel([button("旧"), group([button(" 修复登录 "), button("Close")]),
                             group([region([button("区内")])]), button("之后")])]) == "修复登录",
               "取区前最近的按钮并跳过关闭键")
        expect(title([button("主区按钮"), panel([region([])])]) == nil, "不取面板外的按钮")
        expect(title([group([button("主区按钮"), region([])])]) == nil, "没有 Threads 面板名则无标题")
        expect(title([panel([Fake("AXList", [button("别的线程")]), region([])])]) == nil,
               "不取线程列表行")
        expect(title([panel([button(String(repeating: "长", count: 300)), region([])])])?.count == 160,
               "标题截到 160 字")
        let missing = read([panel([button("子线程"), button("Stop"), Fake("AXGroup", "Claude is working")])])
        expect(missing != nil && missing?.title == nil && missing?.status == nil,
               "没有 Thread messages 区只留链接")
        let double = panel([region([button("Stop")]), region([])])
        expect(read([double])?.status == nil, "两个同层同名区域视为不明")
    }

    static func limits() {
        let tree = [panel([button("子线程"), region([button("Stop")] + (0..<50).map { _ in group([]) })])]
        var small = ClaudeProjectThreadReader.Limits()
        small.signalNodes = 51
        expect(read(tree, limits: small)?.status == "working", "恰到节点上限仍有状态")
        small.signalNodes = 50
        expect(read(tree, limits: small) == ClaudeProjectThread(
            link: ClaudeProjectLink(page)!, title: "子线程", status: nil), "超出区内节点上限无状态")
        small = .init()
        small.locateNodes = 2
        expect(read(tree, limits: small)?.status == nil, "超出定位节点上限无状态")
        var deep = button("Stop")
        for _ in 0..<60 { deep = group([deep]) }
        expect(state([deep]) == nil, "超出深度上限无状态")
        expect(ClaudeProjectThreadReader.read(pageURL: page, root: Fake("AXWebArea", tree),
                                              shouldStop: { true })?.status == nil, "超时无状态")
    }
}
