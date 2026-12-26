import Foundation

// 只测通知文字和旧数据兼容，不碰通知中心。人名和内容都是编的。
@main
struct NoticeTextTests {
    static func main() throws {
        func check(
            _ kind: String, _ reason: String, _ title: String, _ body: String,
            by name: String? = "赵甲", work: String? = "首页改版", talk: String? = nil,
            number: String? = nil, count: Int = 1, line: UInt = #line
        ) {
            let text = NoticeText.make(
                kind: kind, reason: reason, recipient: name, work: work, conversation: talk,
                number: number, workCount: count
            )
            precondition(text.title == title && text.body == body, "第 \(line) 行得到：\(text.title)｜\(text.body)")
        }
        let unclear = "首页改版"  // 没有具体内容时，正文只留短题

        // 交件：标题只有人名，正文只有短题
        check("done", "已完成，等你看", "赵甲", "首页改版")
        check("ready", "可以看了", "赵甲", "登录页改版", work: "已完成登录页改版（已验收）")
        check("decision", "已交付，等你验收", "赵甲", "首页改版")
        check("done", "经过三轮核对，已完成导出页改版", "赵甲", "导出页改版", work: nil)
        check("done", "已完成", "赵甲", "完成度统计", work: "完成度统计")
        check("done", "已完成", "赵甲", "首页改版等 2 项", count: 2)

        // 缺材料和要选择分开，缺什么、选什么直接写出来
        check("question", "需要你补充：缺登录截图和测试账号", "赵甲需要你补充", "首页改版：缺登录截图和测试账号")
        check("question", "数据已整理，请选 A 稿或 B 稿", "赵甲需要你决定", "首页改版：选 A 稿或 B 稿")
        check("decision", "请选择：\nA. 蓝底\nB. 白底", "赵甲需要你决定", "首页改版：A. 蓝底；B. 白底")
        check("approval", "请批准发布到正式站", "赵甲需要你决定", "首页改版：批准发布到正式站")
        check("question", "等你回复", "赵甲需要你补充", unclear)

        // 没有人名：短题作标题，动作和问题都在，不重复
        check("done", "已完成", "首页改版", "", by: nil)
        check("question", "请补充登录截图", "首页改版：需要你补充", "登录截图", by: nil)
        let choice = "首页用 A 稿还是 B 稿？"
        check("decision", choice, "需要你决定", choice, by: nil, work: nil, talk: choice)

        // 认不出的种类不说要你做什么；没有短题正文就空着
        check("status", "还在排队", "赵甲", "首页改版：还在排队")
        check("status", "还在排队", "首页改版", "还在排队", by: nil)
        check("status", "", "有新消息", "", by: nil, work: nil, talk: "新对话")
        check("done", "", "有新交件", "", by: nil, work: nil)
        check("decision", "已交付，等你验收", "赵甲", "", work: nil)

        // 链接、路径、命令、编号和日志都不进通知
        check("question", "参见 https://example.com/x?key=1 和 /demo/草稿.txt，请选 A 或 B", "赵甲需要你决定", "首页改版：选 A 或 B")
        check("decision", "存到 /tmp/甲 还是 /tmp/乙？", "赵甲需要你决定", unclear)
        check("approval", "请求执行 `git push origin main`", "赵甲需要你决定", unclear)
        check(
            "question", "2026-01-02 03:04:05 ERROR boom\nTraceback (most recent call last):\n缺登录截图",
            "赵甲需要你补充", "登录页改版：缺登录截图", work: "XX-01 登录页改版", number: "XX-01"
        )

        // 只有路径、链接或日志时什么都不留；同一句里的提问和选项还在
        let path = "/demo/工作 资料/文件 12.pdf"
        let link = "https://example.invalid/some_(file)?x=DEMO"
        let noise = "\(link)；git push origin main；ERROR 合成日志 code=7"
        for text in [path, link, noise, "\(path)；\(noise)"] {
            check("done", text, "赵甲", "", work: nil)
            check("done", text, "有新交件", "", by: nil, work: text)
            check("question", text, "需要你补充", "", by: nil, work: nil, talk: text)
            check("question", text, "赵甲需要你补充", "首页改版")
            check("question", "\(text)；请选甲稿或乙稿", "赵甲需要你决定", "首页改版：选甲稿或乙稿")
        }
        check("question", "参见 \(path) 请选甲稿或乙稿", "赵甲需要你决定", "首页改版：选甲稿或乙稿")
        check("question", "封面用甲稿还是乙稿？参见 \(link)", "赵甲需要你决定", "首页改版：封面用甲稿还是乙稿？")

        // 旧数据没有姓名也能读，新字段能读出来
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let common = #""id":"e","kind":"done","reason":"已完成","at":"2026-01-02T03:04:05Z","works":[],"conversation":null"#
        let old = try decoder.decode(WorkEvent.self, from: Data("{\(common)}".utf8))
        precondition(old.noticeRecipient == nil, "旧数据应没有姓名")
        let new = try decoder.decode(WorkEvent.self, from: Data("{\(common),\"notice_recipient\":\"赵甲\"}".utf8))
        precondition(new.noticeRecipient == "赵甲", "应读出姓名")

        print("通知文字测试通过")
    }
}
