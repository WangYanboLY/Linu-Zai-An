import Combine
import Foundation

// Synthetic files in a temporary folder only. Run from the project root.
// swiftc -parse-as-library -target $(uname -m)-apple-macosx13.0 native/DispatchSummary.swift native/test_dispatch_summary.swift -o /tmp/test_dispatch_summary && /tmp/test_dispatch_summary
@main
@MainActor
struct DispatchSummaryTests {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-pet-test-\(UUID().uuidString)")
    static let data = folder.appendingPathComponent("数据.js")
    static let page = folder.appendingPathComponent("订阅与交办.html")
    nonisolated static let start = Date(timeIntervalSince1970: 1_800_000_000)
    static var now = start
    static var ticks = 0
    static var opened: [URL] = []
    static var failures = 0
    static var checks = 0

    static func check(_ condition: Bool, _ name: String, _ got: Any? = nil) {
        checks += 1
        if !condition {
            failures += 1
            print("FAIL \(name)" + (got.map { "：\($0)" } ?? ""))
        }
    }

    static func same<T: Equatable>(_ got: T, _ want: T, _ name: String) { check(got == want, name, got) }

    nonisolated static func time(_ seconds: Double) -> String { ISO8601DateFormatter().string(from: start.addingTimeInterval(seconds)) }

    static func quota(_ left: Any, period: String = "周", scope: String = "全模型", kind: Any = "实测",
                      sampled: Any = time(-60), resets: Any = time(3600), name: String = "全模型周余量") -> [String: Any] {
        ["名称": name, "余量": left, "性质": kind, "采样时刻": sampled, "重置时刻": resets, "周期": period, "范围": scope]
    }

    static func job(_ number: Any, _ more: [String: Any] = [:]) -> [String: Any] {
        ["编号": number, "承办": "冯保", "类型": "实验", "状态": "在办", "开始时刻": time(-1200), "结束时刻": NSNull(),
         "预计总秒数": 1500, "已完成量": 2, "总量": 5].merging(more) { $1 }
    }

    static func json(_ plans: [(String, [[String: Any]])] = [], _ jobs: [[String: Any]] = [], synthetic: Any = false) -> String {
        let root: [String: Any] = ["合成数据": synthetic, "交办": jobs,
                                   "订阅": plans.map { ["名称": $0.0, "窗口": $0.1] as [String: Any] }]
        return String(data: try! JSONSerialization.data(withJSONObject: root), encoding: .utf8)!
    }

    static func write(_ text: String) { try! Data(text.utf8).write(to: data, options: .atomic) }

    static func make(interval: TimeInterval = 3600) -> DispatchSummary {
        DispatchSummary(dataURL: data, monitorURL: page, interval: interval, clock: { ticks += 1; return now }, opener: { opened.append($0) })
    }

    static func load(_ text: String) -> DispatchSummary {
        write(text)
        return make()
    }

    static func weekly(_ windows: [[String: Any]], plan: String = "GPT") -> String? {
        load("window.JIAOBAN_DATA = " + json([(plan, windows)]) + ";").rows.first { $0.name == "GPT" }?.weekly
    }

    static func detail(_ more: [String: Any]) -> DispatchDetail? {
        load("window.JIAOBAN_DATA = " + json([], [job("X-01", more)]) + ";").detail("X-01")
    }

    static func wait(_ seconds: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    static func main() async {
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        files()
        quotas()
        jobs()
        periods()
        estimates()
        strictness()
        monitor()
        await timer()
        try? FileManager.default.removeItem(at: folder)
        print(failures == 0 ? "dispatch summary: \(checks) checks passed" : "dispatch summary: \(failures) of \(checks) FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    static func files() {
        let store = make()
        check(!store.available && store.rows.isEmpty && store.detail("X-01") == nil, "没有文件时静默不可用")
        write("window.JIAOBAN_DATA = " + json([("GPT", [quota(81)])], [job("X-01")]) + ";")
        store.refresh()
        check(store.available, "文件出现后可用")
        same(store.rows, [DispatchRow(name: "GPT", weekly: "81%", fiveHour: nil), DispatchRow(name: "冯保", weekly: "—", fiveHour: "—"),
                          DispatchRow(name: "陈矩", weekly: "—", fiveHour: "—")], "固定三行与次序")
        same(store.detail("X-01"), DispatchDetail(assignee: "冯保", elapsed: "已用 20 分", remaining: "预计还需 5 分", percentage: "40%"), "短文本")
        same(store.detail(" X-01 "), store.detail("X-01"), "编号两侧空白")
        check(store.detail(nil) == nil && store.detail("") == nil && store.detail("X-02") == nil, "未知编号")

        var changes = 0
        let watch = store.objectWillChange.sink { changes += 1 }
        store.refresh()
        same(changes, 0, "没有变化时不通知")
        now = start.addingTimeInterval(60)
        store.refresh()
        same(store.detail("X-01")?.elapsed, "已用 21 分", "文件未变也推进用时")
        same(store.detail("X-01")?.remaining, "预计还需 4 分", "文件未变也推进剩余")
        check(changes > 0, "用时变化会通知")
        now = start.addingTimeInterval(3600)
        store.refresh()
        same(store.rows.first?.weekly, "待复核", "到重置时刻转待复核")
        now = start
        store.refresh()

        write("window.JIAOBAN_DATA = " + json([("GPT", [quota(7)])]) + ";")
        store.refresh()
        same(store.rows.first?.weekly, "7%", "文件更新后重读")
        check(store.detail("X-01") == nil, "旧交办不残留")
        write("window.JIAOBAN_DATA = " + json([("GPT", [quota(7)])], synthetic: true) + ";")
        store.refresh()
        check(!store.available && store.rows.isEmpty, "标志变 true 后清空")
        write("window.JIAOBAN_DATA = " + json([("GPT", [quota(9)])], [job("X-01")]) + ";")
        store.refresh()
        check(store.available, "恢复后可用")
        write("window.JIAOBAN_DATA = {\"合成数据\":false,")
        store.refresh()
        check(!store.available && store.rows.isEmpty && store.detail("X-01") == nil, "写坏后清空")
        write("window.JIAOBAN_DATA = " + json([], [job("X-01")]) + ";")
        store.refresh()
        try! FileManager.default.removeItem(at: data)
        store.refresh()
        check(!store.available && store.rows.isEmpty && store.detail("X-01") == nil, "文件消失后清空")
        watch.cancel()
    }

    static func quotas() {
        let all = load("window.JIAOBAN_DATA = " + json([
            ("Claude II", [quota(0), quota(100, period: "5小时")]), ("别家", [quota(3)]),
            ("Claude I", [quota(62.5), quota(18, period: "5小时")]), ("GPT", [quota(40), quota(50, period: "5小时")])]) + ";")
        same(all.rows, [DispatchRow(name: "GPT", weekly: "40%", fiveHour: nil), DispatchRow(name: "冯保", weekly: "62.5%", fiveHour: "18%"),
                        DispatchRow(name: "陈矩", weekly: "0%", fiveHour: "100%")], "名称对应、次序、GPT 无 5 小时")

        for (value, name) in [(true, "布尔真"), (false, "布尔假"), ("81", "字符串"), (-1, "负数"), (100.5, "超过 100"), (NSNull(), "空")] as [(Any, String)] {
            same(weekly([quota(value)]), "—", "余量" + name)
        }
        for kind in ["估算", "推算", "", NSNull(), true] as [Any] { same(weekly([quota(50, kind: kind)]), "—", "性质 \(kind)") }
        same(weekly([quota(50, scope: "Fable", name: "Fable 周余量")]), "—", "Fable 周不代替主周")
        same(weekly([quota(50, name: "Fable 周余量")]), "—", "名为 Fable 却标全模型")
        same(weekly([quota(50, scope: "Fable"), quota(30, sampled: time(-900))]), "30%", "Fable 更新也不盖主周")
        same(weekly([quota(50, period: "月")]), "—", "其他周期")
        same(weekly([quota(50, period: "5小时")]), "—", "5 小时不代替周")

        same(weekly([quota(10, sampled: time(-600)), quota(20, sampled: time(-60)), quota(30, sampled: time(-300))]), "20%", "取最新采样")
        same(weekly([quota(20, sampled: "2027-01-15T08:59:00+01:00"), quota(10, sampled: "2027-01-15T07:58:00Z")]), "20%", "按时刻而非文字比较时区")
        same(weekly([quota(10), quota(20, sampled: time(86_400))]), "10%", "未来采样不当最新")
        same(weekly([quota(10), quota(20, sampled: NSNull())]), "10%", "无采样时刻不当最新")
        same(weekly([quota(10), quota(20, kind: "估算", sampled: time(-1))]), "10%", "较新的估算不盖实测")
        same(weekly([quota(10, sampled: time(-900)), quota(20, resets: time(-1))]), "待复核", "最新一条已重置")

        same(weekly([quota(10, resets: time(0))]), "待复核", "恰到重置时刻")
        same(weekly([quota(10, resets: time(1))]), "10%", "重置前一秒")
        same(weekly([quota(10, sampled: time(-604_800), resets: NSNull())]), "待复核", "采样早于整个窗口")
        same(weekly([quota(10, resets: NSNull())]), "10%", "无重置时刻但采样新")
        same(weekly([quota(10, sampled: NSNull(), resets: "不详")]), "—", "两个时刻都没有")
        same(weekly([quota(99.99)]), "99.9%", "不把未满写成满")
    }

    static func jobs() {
        same(detail(["开始时刻": NSNull()]), DispatchDetail(assignee: "冯保", elapsed: nil, remaining: nil, percentage: "40%"), "无起始时刻")
        same(detail(["开始时刻": time(60)])?.elapsed, nil, "开始在未来")
        same(detail(["开始时刻": "2027-01-15"])?.elapsed, nil, "只有日期不算时长")
        same(detail(["开始时刻": "2027-02-30T01:00:00Z"])?.elapsed, nil, "不存在的日期")
        same(detail(["结束时刻": time(-600)]), DispatchDetail(assignee: "冯保", elapsed: "已用 10 分", remaining: nil, percentage: "40%"), "按结束时刻")
        same(detail(["结束时刻": time(-1300)])?.elapsed, nil, "结束早于开始")
        same(detail(["结束时刻": time(60)])?.elapsed, nil, "结束在未来")
        same(detail(["结束时刻": "昨天"])?.elapsed, nil, "结束时刻读不懂")
        for status in ["已验收", "已完成", "已取消"] {
            same(detail(["状态": status])?.elapsed, nil, status + "无结束时刻不累加")
            same(detail(["状态": status])?.remaining, nil, status + "无剩余")
        }
        same(detail(["状态": "已验收", "结束时刻": time(-600)])?.elapsed, "已用 10 分", "已验收有结束时刻")
        same(detail(["验收时刻": time(-60)])?.elapsed, nil, "只有验收时刻")
        same(detail(["提交时刻": time(-60)])?.elapsed, nil, "已提交而无结束时刻")
        same(detail(["提交时刻": ""])?.elapsed, "已用 20 分", "空白提交时刻不算")

        for (seconds, text) in [(59, "不到 1 分"), (60, " 1 分"), (3599, " 59 分"), (3600, " 1 小时"), (3900, " 1 小时 5 分"),
                                (86_400, " 1 天"), (97_300, " 1 天 3 小时")] as [(Double, String)] {
            same(detail(["开始时刻": time(-seconds)])?.elapsed, "已用" + text, "用时 \(seconds)")
        }
        for (total, text) in [(1230, "预计还需不到 1 分"), (1261, "预计还需 2 分"), (4741, "预计还需 1 小时"), (1200 + 86_401, "预计还需 1 天 1 小时"),
                              (1200, "已超预计"), (900, "已超预计")] as [(Double, String)] {
            same(detail(["预计总秒数": total])?.remaining, text, "预计 \(total)")
        }
        for total in [0, -5, true, "1500", NSNull(), 1e300] as [Any] { same(detail(["预计总秒数": total])?.remaining, nil, "预计无效 \(total)") }

        same(detail(["类型": "写作"])?.percentage, nil, "非实验")
        for (done, total) in [(6, 5), (-1, 5), (true, 5), ("2", 5), (NSNull(), 5), (0, 0), (2, NSNull()), (1, true)] as [(Any, Any)] {
            same(detail(["已完成量": done, "总量": total])?.percentage, "80% 估算", "实绩无效而用估算 \(done)/\(total)")
        }
        for (done, total, text) in [(0, 5, "0%"), (5, 5, "100%"), (999, 1000, "99%"), (1, 1000, "不到 1%"), (29, 100, "29%"), (2.5, 10, "25%")] as [(Double, Double, String)] {
            same(detail(["已完成量": done, "总量": total])?.percentage, text, "比例 \(done)/\(total)")
        }
        for value in [NSNull(), "", "  ", 3] as [Any] { same(detail(["承办": value])?.assignee, nil, "承办无效 \(value)") }

        let store = load("window.JIAOBAN_DATA = " + json([], [job("A", ["承办": "甲"]), job("A", ["承办": "乙"]), job(7, ["承办": "丙"]), job(true), job("")]) + ";")
        same(store.detail("A")?.assignee, "甲", "重复编号取先")
        same(store.detail("7")?.assignee, "丙", "整数编号")
        check(store.detail("1") == nil && store.detail("true") == nil && store.detail("") == nil, "无效编号")
    }

    static func periods() {
        func period(_ from: Any, _ to: Any) -> [String: Any] { ["起": from, "止": to] }
        func used(_ periods: [[String: Any]], _ more: [String: Any] = [:]) -> String? {
            detail(["计时段": periods].merging(more) { $1 })?.elapsed
        }
        let worked = period(time(-3600), time(-3000)), open = period(time(-300), NSNull())
        same(used([worked, open]), "已用 15 分", "两段相加并排掉暂停")
        same(used([open, worked]), "已用 15 分", "次序不影响")
        now = start.addingTimeInterval(600)
        same(used([worked, open]), "已用 25 分", "在办的开放段计至当前")
        same(used([worked, open], ["状态": "暂停"]), "已用 10 分", "暂停后不累计开放段")
        same(used([worked], ["状态": "暂停"]), "已用 10 分", "暂停时只有已结的段")
        now = start
        same(used([worked, period(time(-3300), time(-2700))]), "已用 15 分", "重叠只计一次")
        same(used([worked, period(time(-3500), time(-3400)), worked]), "已用 10 分", "包含与重复")
        same(used([worked, period(time(-100), time(-200)), period("昨天", time(-10)), period(time(-500), "刚才"),
                   period("2027-01-15", NSNull()), period(time(60), time(120)), period(time(-60), time(60))]), "已用 10 分", "无效段不计")
        same(used([period("昨天", NSNull())]), nil, "全部无效时不退回起止")
        same(used([]), "已用 20 分", "没有段时用起止")
        same(detail(["计时段": NSNull()])?.elapsed, "已用 20 分", "计时段为空值")
        same(used([worked, open], ["提交时刻": time(-60)]), "已用 14 分", "开放段到提交为止")
        same(detail(["计时段": [worked, open], "提交时刻": time(-60)])?.remaining, nil, "已交无剩余")
        same(used([worked, open], ["状态": "已验收"]), "已用 10 分", "已验收不累计")
        same(used([worked, open], ["状态": "已验收", "验收时刻": "2027-01-15"]), "已用 10 分", "验收时刻不确切")
        same(used([worked, open], ["提交时刻": time(-1000)]), "已用 15 分", "退补后重新在办")
        same(detail(["计时段": [worked, open], "提交时刻": time(-1000)])?.remaining, "预计还需 10 分", "重新在办有剩余")
        same(detail(["状态": "暂停"])?.elapsed, nil, "无段的暂停不知何时停")
    }

    static func estimates() {
        func percentage(_ more: [String: Any]) -> String? {
            detail(["已完成量": NSNull(), "总量": NSNull(), "预计总秒数": 3200].merging(more) { $1 })?.percentage
        }
        same(percentage([:]), "37% 估算", "实验按工时估算")
        same(percentage(["已完成量": 1, "总量": 5]), "20%", "真实计数优先")
        same(percentage(["类型": "写作"]), nil, "其他类型不估")
        same(percentage(["开始时刻": NSNull()]), nil, "无工时不估")
        same(percentage(["预计总秒数": NSNull()]), nil, "无预计不估")
        same(percentage(["预计总秒数": 1201]), "99% 估算", "未结不报 100%")
        same(percentage(["预计总秒数": 1_000_000]), "不到 1% 估算", "刚开始")
        for total in [1200, 600] {
            same(percentage(["预计总秒数": total]), nil, "到期不报比例")
            same(detail(["已完成量": NSNull(), "预计总秒数": total])?.remaining, "已超预计", "到期未结")
        }
        same(percentage(["结束时刻": time(-600)]), nil, "已结束不估")
        same(percentage(["状态": "已验收"]), nil, "已验收不估")
        same(percentage(["计时段": [["起": time(-3600), "止": time(-2800)]]]), "25% 估算", "估算不含暂停")
    }

    static func strictness() {
        let good = json([("GPT", [quota(81)])])
        for (text, name) in [("window.JIAOBAN_DATA = \(good);", "标准"), ("window.JIAOBAN_DATA=\(good)", "无分号"),
                             ("\u{feff}\n window.JIAOBAN_DATA =\n\(good) ;\n", "BOM 与空白"),
                             ("window.JIAOBAN_DATA = {\"合成数据\":false,\"订阅\":[],\"注\":\"a,]\\\",}\"};", "字符串内的逗号括号")] {
            check(load(text).available, "接受" + name)
        }
        for (text, name) in [
            (good, "缺前缀"), ("window.OTHER = \(good);", "别的变量"), ("var a=1; window.JIAOBAN_DATA = \(good);", "前面有代码"),
            ("// 注\nwindow.JIAOBAN_DATA = \(good);", "前面有注释"), ("window.JIAOBAN_DATA = \(good); alert(1);", "后面有代码"),
            ("window.JIAOBAN_DATA = \(good);;", "两个分号"), ("window.JIAOBAN_DATA = \(good) // 注", "后面有注释"),
            ("window.JIAOBAN_DATA = (\(good));", "括号"), ("window.JIAOBAN_DATA = [\(good)];", "数组"), ("window.JIAOBAN_DATA = ;", "空"),
            ("window.JIAOBAN_DATA = {\"合成数据\":false,\"订阅\":[],};", "对象尾逗号"), ("window.JIAOBAN_DATA = {\"合成数据\":false,\"订阅\":[1,]};", "数组尾逗号"),
            ("window.JIAOBAN_DATA = {'合成数据':false,'订阅':[]};", "单引号"), ("window.JIAOBAN_DATA = {\"合成数据\":false,\"订阅\":[NaN]};", "NaN"),
            ("window.JIAOBAN_DATA = {\"合成数据\":0,\"订阅\":[]};", "标志为 0"), ("window.JIAOBAN_DATA = {\"合成数据\":0.0,\"订阅\":[]};", "标志为 0.0"),
            ("window.JIAOBAN_DATA = {\"合成数据\":\"false\",\"订阅\":[]};", "标志为字符串"), ("window.JIAOBAN_DATA = {\"合成数据\":null,\"订阅\":[]};", "标志为空"),
            ("window.JIAOBAN_DATA = {\"合成数据\":true,\"订阅\":[]};", "标志为真"), ("window.JIAOBAN_DATA = {\"订阅\":[]};", "无标志"),
            ("window.JIAOBAN_DATA = {\"合成数据\":false};", "没有两类数据"),
        ] {
            let store = load(text)
            check(!store.available && store.rows.isEmpty, "拒绝" + name)
        }
        try! Data([0x77, 0xFF, 0xFE]).write(to: data)
        check(!make().available, "拒绝非 UTF-8")
        write("window.JIAOBAN_DATA = \(good);" + String(repeating: " ", count: 4 * 1024 * 1024))
        check(!make().available, "拒绝过大文件")

        write("window.JIAOBAN_DATA = \(good);")
        let moved = folder.appendingPathComponent("别处.js")
        try! FileManager.default.moveItem(at: data, to: moved)
        try! FileManager.default.createSymbolicLink(at: data, withDestinationURL: moved)
        check(!make().available, "拒绝符号链接")
        try! FileManager.default.removeItem(at: data)
        try! FileManager.default.createDirectory(at: data, withIntermediateDirectories: false)
        check(!make().available, "拒绝文件夹")
        try! FileManager.default.removeItem(at: data)
        mkfifo(data.path, 0o600)
        check(!make().available, "拒绝管道且不卡住")
        try! FileManager.default.removeItem(at: data)
    }

    static func monitor() {
        let store = make()
        check(!store.canOpen, "没有监视页")
        store.openMonitor()
        same(opened, [], "没有监视页时不打开")
        try! FileManager.default.createDirectory(at: page, withIntermediateDirectories: false)
        store.refresh()
        check(!store.canOpen, "文件夹不算监视页")
        try! FileManager.default.removeItem(at: page)
        try! Data("<p>合成</p>".utf8).write(to: page)
        store.refresh()
        check(store.canOpen && !store.available, "监视页与数据各自判断")
        same(opened, [], "刷新不会打开")
        store.openMonitor()
        same(opened, [page], "点击后打开固定文件")
        try! FileManager.default.removeItem(at: page)
        store.openMonitor()
        same(opened.count, 1, "点击时文件已消失")
        check(!store.canOpen, "点击时更新状态")
        let web = DispatchSummary(dataURL: data, monitorURL: URL(string: "https://example.invalid/")!, interval: 3600, clock: { now }, opener: { opened.append($0) })
        web.openMonitor()
        same(opened.count, 1, "网址不打开")

        let current = folder.appendingPathComponent("任务进度表.html")
        var visits: [URL] = []
        let local = DispatchSummary(dataURL: data, monitorURL: current, legacyURL: page,
                                    interval: 3600, clock: { now }, opener: { visits.append($0) })
        check(!local.canOpen, "新旧页面均缺时隐藏入口")
        try! Data("old".utf8).write(to: page)
        local.refresh()
        check(local.canOpen && visits.isEmpty, "旧页面单独存在时入口可用")
        local.openMonitor()
        try! Data("new".utf8).write(to: current)
        local.openMonitor()
        try! FileManager.default.removeItem(at: page)
        local.openMonitor()
        same(visits, [page,current,current], "新旧并存及仅有新页面时优先新页")
        try! FileManager.default.removeItem(at: current)
        try! Data("old".utf8).write(to: page)
        try! FileManager.default.createSymbolicLink(at: current, withDestinationURL: page)
        local.openMonitor()
        check(!local.canOpen && visits.count == 3, "新址是符号链接时不打开")
        try! FileManager.default.removeItem(at: current)
        local.openMonitor()
        same(visits, [page,current,current,page], "新页移除后点击时回退")
        try! FileManager.default.removeItem(at: page)
        local.openMonitor()
        check(!local.canOpen && visits.count == 4, "两页均已移除时不打开")
    }

    static func timer() async {
        write("window.JIAOBAN_DATA = " + json([("GPT", [quota(81)])]) + ";")
        var store: DispatchSummary? = make(interval: 0.05)
        weak let released = store
        write("window.JIAOBAN_DATA = " + json([("GPT", [quota(12)])]) + ";")
        await wait(0.5)
        same(store?.rows.first?.weekly, "12%", "计时器自动重读")
        store = nil
        check(released == nil, "计时器不持有对象")
        let stopped = ticks
        await wait(0.4)
        same(ticks, stopped, "释放后计时器停止")
    }
}
