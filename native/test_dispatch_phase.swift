import Foundation
@main
enum DispatchPhaseTests {
    static func main() {
        let now = ISO8601DateFormatter().date(from:"2026-12-26T03:25:00Z")!
        func rec(_ offset: Int, _ text: String) -> [String:Any] {
            ["时刻": ISO8601DateFormatter().string(from: now.addingTimeInterval(TimeInterval(offset))),"事": text, "人": "甲"]
        }
        var checked = 0
        func inspect(_ name: String, _ records: [[String:Any]], allowed:[String?],extra: [String:Any] = [:]) {
            var data: [String:Any] = ["编号":"SAMPLE", "状态":"在办","事项":"剪辑与调研","记录":records,"退补":[]]
            data.merge(extra){_,new in new}
            let got=DispatchPhase.resolve(data,now:now)
            precondition(allowed.contains(got), name + ": " + (got ?? "nil"))
            checked += 1
        }
        inspect("no-evidence",[],allowed:[nil])
        inspect("denied",[rec(-10,"尚未开始剪辑，也没有交验。")],allowed:[nil])
        inspect("plan",[rec(-10,"下周准备修改字体。")],allowed:[nil])
        inspect("future",[rec(3600,"正在修改字体。")],allowed:[nil])
        inspect("quoted",[rec(-10,"客户问“正在修改吗？”")],allowed:[nil])
        inspect("out-of-order",[rec(-30,"正在核对报价。"),rec(-60,"正在剪辑素材。")],allowed:["核对中","核验中","复核中"])
        inspect("change",[rec(-120,"已经提交，等待验收。"),rec(-18,"复检退回，正在修改字幕。")],allowed:["修改中","返工中"],extra:["提交时刻":"2026-12-26T03:22:00Z"])
        inspect("review",[rec(-50,"已交稿，等待验收。")],allowed:["待验","待验收"],extra:["提交时刻":"2026-12-26T03:24:30Z"])
        inspect("mixed",[rec(-18,"第一段通过了，后半段正在剪辑。")],allowed:["剪辑中"])
        inspect("inquiry",[rec(-20,"正在查阅现有论文。")],allowed:["调研中","查阅中","检索中"])
        inspect("stale",[rec(-60,"正在核对现场数据。"),rec(-12,"新条件未定，暂时搁置。")],allowed:[nil,"暂停","待定","待确认","待处理"])
        inspect("submitted-revision",[rec(-160,"首版已经验收。"), rec(-60,"修改稿已提交，正在等复核。")],allowed:["待验","待验收","待复核"],extra:["提交时刻":"2026-12-26T03:24:00Z","验收时刻":"2026-12-26T03:22:20Z"])
        inspect("old-signature-only",[rec(-160,"首版已经验收。"),rec(-60,"另有改稿，未提交。")],allowed:[nil],extra:["验收时刻":"2026-12-26T03:22:20Z"])
        inspect("done-no-publish",[rec(-160,"首版已验。"),rec(-60,"改稿已验，尚未上线。")],allowed:[nil],extra:["状态":"已验收","提交时刻":"2026-12-26T03:23:00Z","验收时刻":"2026-12-26T03:24:00Z"])
        inspect("mention-not-action",[rec(-60,"正在区分剪辑、修改和待验的含义。")],allowed:[nil])
        inspect("not-project",[rec(-18,"已更新任务名称。")],allowed:[nil])
        inspect("short-present",[rec(-10,"首轮结束，正验证第二轮的结果。")],allowed:["验证中"])
        inspect("not-present",[rec(-10,"正式提交安排在明天。")],allowed:[nil])
        let edit = rec(-30, "正在修改稿件。")
        let issue = ["事由":"等机器", "裁决人":"", "裁决":""]
        let clear = ["事由":"等机器", "裁决人":"乙", "裁决":"改用备用机"]
        inspect("unresolved", [edit], allowed:[nil], extra:["阻点":issue])
        inspect("unresolved-sent", [edit], allowed:[nil], extra:["阻点":issue, "提交时刻":"2026-12-26T03:24:55Z"])
        inspect("resolved-fresh", [rec(-60,"乙裁决改用备用机。"),edit], allowed:["修改中"], extra:["阻点":clear])
        inspect("resolved-no-action", [edit,rec(-15,"乙裁决改用备用机。")], allowed:[nil], extra:["阻点":clear])
        inspect("unknown", [edit], allowed:[nil], extra:["阻点":["其他":true]])
        inspect("bad-type", [edit], allowed:[nil], extra:["阻点":["事由":"等机器","裁决":42]])
        inspect("blank", [edit], allowed:[nil], extra:["阻点":["事由":"等机器","裁决":"   "]])
        inspect("legacy", [edit], allowed:[nil], extra:["阻点":"等机器"])
        inspect("legacy-empty", [edit], allowed:["修改中"], extra:["阻点":"  "])
        inspect("null", [edit], allowed:["修改中"], extra:["阻点":NSNull()])
        let previousSubmission = ["提交时刻":"2026-12-26T03:23:00Z"]
        inspect("submitted-text", [rec(-40, "已提交图例，等待验收。")], allowed:["待验"])
        inspect("review-paused", [rec(-40, "这个版本的验收已经暂停，先等授权。")], allowed:[nil], extra:previousSubmission)
        inspect("finished-later", [rec(-40, "正在核对图例，已完成。")], allowed:[nil])
        inspect("returned-later", [rec(-40, "正在修改图例，已退回。")], allowed:[nil])
        inspect("accepted-later", [rec(-40, "正在核对样张，现已验收通过。")], allowed:[nil])
        inspect("new-work-after-review", [rec(-40, "上一版已验收，正在修改新版。")], allowed:["修改中"])
        inspect("new-work-after-return", [rec(-40, "上次已退回，正在核对最新标注。")], allowed:["核对中"], extra:previousSubmission)
        inspect("paused-control", [rec(-40, "正在调整暂停按钮的位置。")], allowed:["调整中"])
        inspect("stopped-then-resubmitted", [rec(-40, "正在核对中，已退回。随后已重新提交，等待验收。")], allowed:["待验"])
        inspect("still-working", [rec(-40, "正在修改图例，暂不停止。")], allowed:["修改中"])
        inspect("unquoted-report", [rec(-40, "别组说正在修改合同。")], allowed:[nil])
        inspect("stopped-editing", [rec(-40, "已改完停写，等同事验收。")], allowed:["待验"], extra:previousSubmission)
        print(checked, "display cases passed")
    }
}
