import AppKit
import Combine
import Foundation

/// How much of one subscription is left. A value reads "81%", "—" when nothing measured
/// was recorded, or "待复核" once its window has reset since the reading.
struct DispatchRow: Identifiable, Equatable {
    let name: String
    let weekly: String
    /// Nil for GPT, which has no five-hour window.
    let fiveHour: String?
    var id: String { name }
}

/// Short texts about one dispatch. Whatever the list does not say is nil.
struct DispatchDetail: Equatable {
    let assignee: String?
    let elapsed: String?
    let remaining: String?
    let percentage: String?
    var phase: String? = nil
}

/// Reads the optional local dispatch list. It never writes, logs, goes online or runs what it reads.
@MainActor
final class DispatchSummary: ObservableObject {
    /// One local snapshot for the list and its hover preview.
    static let shared = DispatchSummary()

    @Published private(set) var available = false
    /// GPT, 冯保, 陈矩, always in this order. Empty while there is no list.
    @Published private(set) var rows: [DispatchRow] = []
    /// Whether the monitor page is there to open.
    @Published private(set) var canOpen = false
    /// Published so that views redraw when a duration moves on, even if the file did not change.
    @Published private var details: [String: DispatchDetail] = [:]

    private let dataURL: URL
    private let monitorURL: URL
    private let legacyURL: URL?
    private let clock: () -> Date
    private let opener: (URL) -> Void
    private var stamp: DispatchFile.Stamp?
    private var source: DispatchSource?
    private var timer: AnyCancellable?

    convenience init() {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("AISys-Local/调度", isDirectory: true)
        self.init(dataURL: folder.appendingPathComponent("数据.js"),
                  monitorURL: folder.appendingPathComponent("任务进度表.html"),
                  legacyURL: folder.appendingPathComponent("订阅与交办.html"))
    }

    /// For tests: other files, another clock, and an opener that opens nothing.
    init(dataURL: URL, monitorURL: URL, legacyURL: URL? = nil, interval: TimeInterval = 12,
         clock: @escaping () -> Date = { Date() },
         opener: @escaping (URL) -> Void = { _ = NSWorkspace.shared.open($0) }) {
        self.dataURL = dataURL
        self.monitorURL = monitorURL
        self.legacyURL = legacyURL
        self.clock = clock
        self.opener = opener
        refresh()
        // The subscription ends with this object, and the closure does not keep it alive.
        timer = Timer.publish(every: interval, tolerance: interval / 10, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    }

    /// Nil for a number the list does not have.
    func detail(_ number: String?) -> DispatchDetail? {
        guard let number else { return nil }
        return details[number.trimmingCharacters(in: .whitespacesAndNewlines)]
    }

    /// The local page can be renamed while the panel is visible. Never follow
    /// a symlink, and only fall back when the preferred file is absent.
    private var progressPage: URL? {
        guard monitorURL.isFileURL else { return nil }
        var info = stat()
        if lstat(monitorURL.path, &info) == 0 {
            return info.st_mode & S_IFMT == S_IFREG ? monitorURL : nil
        }
        guard errno == ENOENT, let legacyURL, legacyURL.isFileURL,
              DispatchFile.isRegular(legacyURL) else { return nil }
        return legacyURL
    }

    func openMonitor() {
        let page = progressPage
        if canOpen != (page != nil) { canOpen = page != nil }
        if let page { opener(page) }
    }

    /// Reads the file again only if it changed. Everything that depends on the time is worked out anew.
    func refresh() {
        let now = clock()
        load(at: now)
        let newRows = source?.rows(at: now) ?? []
        let newDetails = source?.jobs.mapValues { $0.detail(at: now) } ?? [:]
        let found = progressPage != nil
        if rows != newRows { rows = newRows }
        if details != newDetails { details = newDetails }
        if canOpen != found { canOpen = found }
        if available != (source != nil) { available = source != nil }
    }

    private func load(at now: Date) {
        guard let current = DispatchFile.stamp(dataURL) else {
            stamp = nil
            source = nil
            return
        }
        guard current != stamp else { return }
        source = nil
        // A file that could not be read is tried again next time; one that made no sense waits for a change.
        guard let (data, read) = DispatchFile.read(dataURL) else {
            stamp = nil
            return
        }
        stamp = read
        source = DispatchSource(data, now: now)
    }
}

// MARK: File

private enum DispatchFile {
    static let limit = 4 * 1024 * 1024

    struct Stamp: Equatable {
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanoseconds: Int

        init?(_ info: stat) {
            guard info.st_mode & S_IFMT == S_IFREG else { return nil }
            inode = UInt64(info.st_ino)
            size = Int64(info.st_size)
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    /// Nil unless an ordinary file is there. A symbolic link is not one.
    static func stamp(_ url: URL) -> Stamp? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? Stamp(info) : nil
    }

    static func isRegular(_ url: URL) -> Bool { stamp(url) != nil }

    /// The content and the stamp it had when opened. An oversized file reads as empty.
    static func read(_ url: URL) -> (Data, Stamp)? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, let stamp = Stamp(info) else { return nil }
        guard stamp.size <= limit else { return (Data(), stamp) }
        guard let data = try? handle.read(upToCount: limit + 1) ?? Data() else { return nil }
        return (data.count <= limit ? data : Data(), stamp)
    }
}

// MARK: Content

private struct DispatchSource {
    let quotas: [String: [DispatchQuota]]
    let jobs: [String: DispatchJob]

    /// Nil unless this is real data in strict JSON behind the one known prefix.
    init?(_ data: Data, now: Date) {
        guard var text = String(data: data, encoding: .utf8) else { return nil }
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        guard let prefix = text.range(of: #"^\s*window\.JIAOBAN_DATA\s*="#, options: .regularExpression) else { return nil }
        var body = text[prefix.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasSuffix(";") { body.removeLast() }
        guard !DispatchValue.hasTrailingComma(body),
              let root = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
              DispatchValue.isFalse(root["合成数据"]),
              root["订阅"] is [Any] || root["交办"] is [Any] else { return nil }

        var quotas: [String: [DispatchQuota]] = [:]
        for case let entry as [String: Any] in (root["订阅"] as? [Any] ?? []).prefix(100) {
            guard let name = DispatchValue.line(entry["名称"]), let windows = entry["窗口"] as? [Any] else { continue }
            quotas[name, default: []] += windows.prefix(200).compactMap { ($0 as? [String: Any]).flatMap(DispatchQuota.init) }
        }
        self.quotas = quotas

        var jobs: [String: DispatchJob] = [:]
        for case let entry as [String: Any] in (root["交办"] as? [Any] ?? []).prefix(2000) {
            // The first of two entries with one number counts, as in the collector.
            guard let number = DispatchValue.number(entry["编号"]), jobs[number] == nil else { continue }
            jobs[number] = DispatchJob(entry, now: now)
        }
        self.jobs = jobs
    }

    func rows(at now: Date) -> [DispatchRow] {
        [("GPT", "GPT", false), ("Claude I", "冯保", true), ("Claude II", "陈矩", true)].map { name, shown, hasFiveHour in
            let found = quotas[name] ?? []
            return DispatchRow(name: shown, weekly: DispatchQuota.text(found, .week, at: now),
                               fiveHour: hasFiveHour ? DispatchQuota.text(found, .fiveHours, at: now) : nil)
        }
    }
}

/// One measured reading for all models. Anything else does not become one.
private struct DispatchQuota {
    enum Period: TimeInterval {
        case week = 604_800
        case fiveHours = 18_000
    }

    let period: Period
    let left: Double
    let sampled: Date?
    let resets: Date?

    init?(_ entry: [String: Any]) {
        guard DispatchValue.line(entry["范围"]) == "全模型", DispatchValue.line(entry["性质"]) == "实测",
              DispatchValue.line(entry["名称"])?.localizedCaseInsensitiveContains("fable") != true,
              let left = DispatchValue.amount(entry["余量"]), left <= 100 else { return nil }
        switch DispatchValue.line(entry["周期"])?.replacingOccurrences(of: " ", with: "") {
        case "周": period = .week
        case "5小时": period = .fiveHours
        default: return nil
        }
        self.left = left
        sampled = DispatchValue.moment(entry["采样时刻"])?.date
        resets = DispatchValue.moment(entry["重置时刻"]).map { $0.dayOnly ? $0.date.addingTimeInterval(86_400) : $0.date }
    }

    static func text(_ quotas: [DispatchQuota], _ period: Period, at now: Date) -> String {
        // A reading from the future is wrong about its time, so it never wins over a dated one.
        func order(_ quota: DispatchQuota) -> Date {
            quota.sampled.flatMap { $0 <= now.addingTimeInterval(300) ? $0 : nil } ?? .distantPast
        }
        guard let latest = quotas.filter({ $0.period == period }).max(by: { order($0) < order($1) }) else { return "—" }
        if let resets = latest.resets, resets <= now { return "待复核" }
        // A reading older than its whole window is out of date whatever the reset time says.
        if let sampled = latest.sampled, sampled.addingTimeInterval(period.rawValue) <= now { return "待复核" }
        guard latest.resets != nil || order(latest) != .distantPast else { return "—" }
        let tenths = (latest.left * 10 + 1e-6).rounded(.down)
        return tenths.truncatingRemainder(dividingBy: 10) == 0
            ? "\(Int(tenths / 10))%" : String(format: "%.1f%%", tenths / 10)
    }
}

private struct DispatchJob {
    private static let ended: Set<String> = [
        "已验收", "验收通过", "已完成", "完成", "已结", "已办结", "已结案",
        "已停", "停办", "已撤", "撤销", "已取消", "取消", "已并入",
    ]

    private struct Segment {
        let start: Date
        /// Nil while it is open.
        let end: Date?
    }

    let assignee: String?
    /// From a real count; time never becomes one.
    private let counted: String?
    private let isExperiment: Bool
    /// The usable working periods, or nil when the list keeps none and only a start and an end can tell.
    private let segments: [Segment]?
    private let isPaused: Bool
    private let start: Date?
    private let end: Date?
    /// The work is over, whether or not the list says when.
    private let isOver: Bool
    private let planned: TimeInterval?
    private let phase: String?

    init(_ entry: [String: Any], now: Date) {
        assignee = DispatchValue.line(entry["承办"]).map { String($0.prefix(40)) }
        // Without a time of day a duration would only look precise.
        func exact(_ key: String) -> Date? {
            DispatchValue.moment(entry[key]).flatMap { $0.dayOnly ? nil : $0.date }
        }
        func isRecorded(_ key: String) -> Bool {
            guard let value = entry[key], !(value is NSNull) else { return false }
            return !((value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? false)
        }
        start = exact("开始时刻")
        end = exact("结束时刻")
        isOver = isRecorded("结束时刻") || isRecorded("提交时刻") || isRecorded("验收时刻")
            || Self.ended.contains(DispatchValue.line(entry["状态"]) ?? "")
        planned = DispatchValue.amount(entry["预计总秒数"]).flatMap { $0 > 0 && $0 <= 315_360_000 ? $0 : nil }

        let status = DispatchValue.line(entry["状态"]) ?? ""
        phase = status == "在办" ? DispatchPhase.resolve(entry, now: now) : nil
        isPaused = status.contains("暂停") || status.contains("搁置")
        // An open period only runs on while the work is in hand and nothing was handed in since it began.
        let stops = ["结束时刻", "提交时刻", "验收时刻"].filter(isRecorded).map { exact($0) ?? .distantFuture }
        if let periods = entry["计时段"] as? [Any], !periods.isEmpty {
            segments = periods.prefix(2000).compactMap { period in
                guard let period = period as? [String: Any],
                      let from = DispatchValue.moment(period["起"]), !from.dayOnly else { return nil }
                if let raw = period["止"], !(raw is NSNull) {
                    guard let to = DispatchValue.moment(raw), !to.dayOnly, to.date > from.date else { return nil }
                    return Segment(start: from.date, end: to.date)
                }
                if let stop = stops.filter({ $0 >= from.date }).min() {
                    return stop > from.date && stop != .distantFuture ? Segment(start: from.date, end: stop) : nil
                }
                return status == "在办" ? Segment(start: from.date, end: nil) : nil
            }
        } else {
            segments = nil
        }

        isExperiment = DispatchValue.line(entry["类型"]) == "实验"
        if isExperiment, let done = DispatchValue.amount(entry["已完成量"]),
           let total = DispatchValue.amount(entry["总量"]), total > 0, done <= total {
            // Rounded down, so that only finished work reads 100%.
            let percent = done == total ? 100 : min(99, Int(done / total * 100 + 1e-9))
            counted = percent == 0 && done > 0 ? "不到 1%" : "\(percent)%"
        } else {
            counted = nil
        }
    }

    func detail(at now: Date) -> DispatchDetail {
        let used = used(at: now)
        var remaining: String?, percentage = counted
        // Work taken up again after it was handed in is in hand, whatever the older moments say.
        let isOpen = !isOver || segments?.contains { $0.end == nil && $0.start <= now } == true
        if isOpen, let used, let planned {
            remaining = used < planned ? "预计还需" + Self.words(planned - used, up: true) : "已超预计"
            if counted == nil, isExperiment, used < planned {
                let percent = Int(used / planned * 100 + 1e-9)
                percentage = (percent == 0 ? "不到 1%" : "\(min(99, percent))%") + " 估算"
            }
        }
        return DispatchDetail(assignee: assignee, elapsed: used.map { "已用" + Self.words($0, up: false) },
                              remaining: remaining, percentage: percentage, phase: phase)
    }

    private func used(at now: Date) -> TimeInterval? {
        if let segments {
            // Pauses lie between the periods. Where periods overlap, the time counts once.
            var total: TimeInterval = 0, reached = Date.distantPast
            for segment in segments.sorted(by: { $0.start < $1.start }) {
                let end = segment.end ?? now
                guard segment.start <= now, end <= now else { continue }
                total += max(0, end.timeIntervalSince(max(segment.start, reached)))
                reached = max(reached, end)
            }
            return total > 0 ? total : nil
        }
        // Without periods nobody knows when a pause began.
        guard let start, start <= now, !isPaused || end != nil else { return nil }
        guard isOver else { return now.timeIntervalSince(start) }
        guard let end, end >= start, end <= now else { return nil }
        return end.timeIntervalSince(start)
    }

    /// Time used is rounded down, and time still needed is rounded up. Digits get a space in front.
    private static func words(_ seconds: TimeInterval, up: Bool) -> String {
        if seconds < 60 { return "不到 1 分" }
        var minutes = Int((seconds / 60).rounded(up ? .up : .down))
        if minutes < 60 { return " \(minutes) 分" }
        if minutes < 1440 {
            return " \(minutes / 60) 小时" + (minutes % 60 == 0 ? "" : " \(minutes % 60) 分")
        }
        if up { minutes += 59 }
        let hours = minutes / 60
        return " \(hours / 24) 天" + (hours % 24 == 0 ? "" : " \(hours % 24) 小时")
    }
}

// MARK: Values

private enum DispatchValue {
    static func isBoolean(_ value: NSNumber) -> Bool { CFGetTypeID(value) == CFBooleanGetTypeID() }

    /// The boolean false itself; the number 0 is not enough.
    static func isFalse(_ value: Any?) -> Bool {
        guard let value = value as? NSNumber else { return false }
        return isBoolean(value) && !value.boolValue
    }

    /// A real number from 0 up, never a boolean or a string.
    static func amount(_ value: Any?) -> Double? {
        guard let value = value as? NSNumber, !isBoolean(value) else { return nil }
        let amount = value.doubleValue
        return amount.isFinite && amount >= 0 ? amount : nil
    }

    static func line(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let line = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? nil : line
    }

    static func number(_ value: Any?) -> String? {
        var text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let value = value as? NSNumber, !isBoolean(value), !CFNumberIsFloatType(value) { text = value.stringValue }
        return text.isEmpty || text.count > 80 ? nil : text
    }

    /// A recorded moment. Times without a zone were written on this Mac's clock.
    static func moment(_ value: Any?) -> (date: Date, dayOnly: Bool)? {
        guard let raw = value as? String else { return nil }
        let pattern = #/(\d{4})[-/](\d{2})[-/](\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.\d{1,9})?)?(?:(Z)|([+-])(\d{2}):?(\d{2}))?)?/#
        guard let match = raw.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: pattern)?.output,
              let year = Int(match.1), let month = Int(match.2), let day = Int(match.3) else { return nil }
        var zone = TimeZone.current
        if match.7 != nil { zone = TimeZone(secondsFromGMT: 0)! }
        if let sign = match.8, let hours = match.9.flatMap({ Int($0) }), let minutes = match.10.flatMap({ Int($0) }) {
            guard hours <= 14, minutes < 60,
                  let offset = TimeZone(secondsFromGMT: (sign == "-" ? -1 : 1) * (hours * 3600 + minutes * 60)) else { return nil }
            zone = offset
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = DateComponents(calendar: calendar, timeZone: zone, year: year, month: month, day: day,
                                   hour: match.4.flatMap { Int($0) } ?? 0, minute: match.5.flatMap { Int($0) } ?? 0,
                                   second: match.6.flatMap { Int($0) } ?? 0)
        guard parts.isValidDate, let date = calendar.date(from: parts) else { return nil }
        return (date, match.4 == nil)
    }

    /// Foundation lets a comma stand before a closing bracket. Strict JSON does not.
    static func hasTrailingComma(_ text: String) -> Bool {
        var inString = false, escaped = false, afterComma = false
        for byte in text.utf8 {
            if inString {
                if escaped { escaped = false } else if byte == 0x5C { escaped = true } else if byte == 0x22 { inString = false }
                continue
            }
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D: continue
            case 0x5D, 0x7D: if afterComma { return true }
            case 0x22: inString = true
            default: break
            }
            afterComma = byte == 0x2C
        }
        return false
    }
}

// MARK: Current activity from the dispatch record

// Compact captions only. No phase is written back to the dispatch or used to decide task membership.
enum DispatchPhase {
    static func resolve(_ row: [String: Any], now: Date) -> String? {
        guard text(row["状态"]) == "在办" else { return nil }

        // The progress page stores an issue and its decision together. Older data used plain text.
        if let issue = row["阻点"], !(issue is NSNull) {
            if let text = issue as? String {
                guard text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            } else {
                guard let fields = issue as? [String: Any],
                      DispatchValue.line(fields["事由"]) != nil,
                      DispatchValue.line(fields["裁决"]) != nil else { return nil }
            }
        }

        // 提交、验收、退补写了却读不出时刻，就排不出先后，整条不判。
        let parser = ISO8601DateFormatter()
        var marks: [(at: Date?, fact: Fact)] = []
        if text(row["提交时刻"]) != nil { marks.append((date(row["提交时刻"], parser), .handed)) }
        if text(row["验收时刻"]) != nil { marks.append((date(row["验收时刻"], parser), .closed)) }
        for item in row["退补"] as? [Any] ?? [] where !(item is NSNull) {
            marks.append((returned(item, parser), .closed))
        }
        var facts: [Date: Set<Fact>] = [:]
        for mark in marks {
            guard let at = mark.at else { return nil }
            facts[at, default: []].insert(mark.fact)
        }
        // 一条记录读不出时刻或没写事由，只当没有这一条。
        var sayings: [Date: [String]] = [:]
        for item in row["记录"] as? [Any] ?? [] {
            guard let record = item as? [String: Any],
                  let at = date(record["时刻"], parser), let said = text(record["事"]) else { continue }
            sayings[at, default: []].append(said)
        }

        var stale = false   // 更新的记录说了别的事，再往前的“正在……”不作数
        var denied = false  // 更新的记录说过还没交，或者还要改
        for at in Set(facts.keys).union(sayings.keys).filter({ $0 <= now }).sorted(by: >) {
            var found = facts[at] ?? []
            for said in sayings[at] ?? [] { found.formUnion(read(said)) }
            let names = found.compactMap { $0.name }
            if found.contains(.closed) || names.count > 1 { return nil }
            denied = denied || found.contains(.open)
            if let name = names.first {
                let doubtful = name == waiting ? denied : stale
                return doubtful ? nil : name
            }
            stale = stale || found.contains(.other)
        }
        return nil
    }

    // MARK: 一处事实

    private static let waiting = "待验"

    private enum Fact: Hashable {
        case doing(String)  // 正在做这样活
        case handed         // 已交，等验收
        case open           // 还没交，或者还要改
        case closed         // 退补、撤回、返工、验收，或者在做的活说不清，到此为止
        case other          // 说了别的事

        var name: String? {
            switch self {
            case .doing(let name): return name
            case .handed: return DispatchPhase.waiting
            case .open, .closed, .other: return nil
            }
        }
    }

    // MARK: 词

    /// 只保留能用短词表达的阶段。about 是同一句里必须写明的对象。
    private static let works: [(name: String, words: String, about: String)] = [
        ("修改中", "修改|更改|修正|修订|补正|(?<![修更整])改(?![天期日由用])", "."),
        ("绘制中", "绘制|绘|画(?!面)", "."),
        ("剪辑中", "剪辑|剪", "."),
        ("选片中", "选片|挑选", "选片|画面|镜头|片段|开场(?!白)"),
        ("核对中", "核对|复核|核查|校对", "."),
        ("调研中", "调研|查阅|查资料|检索", "."),
        ("验证中", "验证", "."),
        ("测试中", "测试", "."),
        ("重剪中", "重剪", "."),
        ("调整中", "调整", "."),
    ]
    private static let anyWork = works.map { $0.words }.joined(separator: "|")
    private static let revise = works[0].words
    /// 动词后面跟着这些字，说的是一样东西，不是在做的事。
    private static let nouns = "意见|建议|要求|办法|说明|报告|记录|结果|方案|稿|表|单"
    private static let going = "现?正在|现正|(仍在|还在|(?<![修更改补校订纠])正)(?=继续|把|按|\(anyWork))"
    private static let lead = "^((已经?|现)?(开始|着手|继续)|重新|再次|反复|逐.)+"
    private static let told = "说(?![明法])|(?<![名简对])称(?![呼号])|听闻|据[悉报]|^据(?!此)|转[述告达]|原话|回报|表示|告知|来信"
    private static let planned = "^(准备|打算|计划|拟|将|要(?!求)|下周|下一步|明[天日]|稍后|后续|接下来)"
    /// 交过的不再算等验收：撤回、退回、返工、没通过，或者已经验收。
    private static let voided = "(撤|退回|打回|返工|重做|作废|取消|重新(?!提交|交|送))(?!.*已)"
        + "|[未没]过|[未不没].{0,2}通过|已验|验收已?(通过|合格|完)"
    /// 没写“正在”的句子，带一点否定、完成、计划、请求的字就不当作在做。
    private static let hedged = "[不没未无别勿已完毕了过好致拟将把为要会再待等请需须应若如可能前后时]"
        + "|准备|计划|打算|(\(anyWork))(\(nouns))"

    // MARK: 读一条记录

    private static func read(_ said: String) -> Set<Fact> {
        // 引号、书名号里是别人的话或名目，问句不是陈述，都先去掉。
        let plain = cut(said, "“[^”]*”|「[^」]*」|《[^》]*》|\"[^\"]*\"|[^。；！;!\n]*[？?]")
        var doing = Set<String>()
        var bare: String?
        var vague = false, gave = false, awaits = false
        var open = false, closed = false, other = false
        // A later stop or acceptance ends earlier activity and supersedes stale submissions.
        // A subsequent new action or a new handoff can still start a fresh phase.
        func endPhase() {
            doing.removeAll()
            bare = nil
            vague = false
            gave = false
            awaits = false
            open = false
            closed = true
        }
        var opening = true
        for sentence in plain.components(separatedBy: CharacterSet(charactersIn: "。；！;!\n")) {
            for part in sentence.components(separatedBy: CharacterSet(charactersIn: "，,：:")) {
                let clause = cut(part, "\\s+")
                if clause.isEmpty { continue }
                let first = opening
                opening = false

                if let mark = clause.range(of: going, options: .regularExpression) {
                    let before = String(clause[..<mark.lowerBound])
                    let after = String(clause[mark.upperBound...])
                    if has(before, told) { break }  // 转述，这一句余下的都不算
                    if has(before, "[不没未无非](有|是)?$|若|如果|是否|一旦|比如|例如|假如|假设") { other = true; continue }
                    if has(after, "的(人|同事|同学|小组|那位|那组)|已经离开|不再继续") { return [.closed] }
                    if !has(after, "^(等|待|候|验(?!证))") {
                        if let name = work(after) { doing.insert(name) } else { vague = true }
                        continue
                    }
                }
                if has(clause, told) { break }
                if !has(clause, "[不没未无非]"),
                   let work = works.first(where: { has(clause, "(\($0.words))中$") && has(clause, $0.about) }) {
                    doing.insert(work.name)
                    continue
                }
                if first, !has(cut(clause, lead), hedged), let name = work(clause) {
                    bare = name
                    continue
                }
                if has(clause, "(\(revise))(?!\(nouns))"), !has(clause, "[已完毕了好]") { open = true }  // 还要改，就不算在等验收
                if has(clause, planned) {  // 计划不是事实
                    if has(clause, voided) { open = true }
                    continue
                }
                if has(clause, "(暂停|停工|停止|搁置|中止|终止|完成|办结|结束|完毕)(了|办理|处理|验收|工作)?$"),
                   !has(clause, "[没未不无勿]|请|打算|计划|准备|如果|假设|可能|是否|建议|预计|即将") {
                    endPhase()
                    continue
                }
                // Stopping edits on a submitted draft need not mean review has stopped.
                if has(clause, "停写") { doing = []; bare = nil; vague = false }
                if has(clause, "[未没].{0,4}(交|送|完)") { open = true; continue }
                if has(clause, "已(经|重新|再次|正式)*(提交|交(?![流代谈换叉]|待(?!验))|送|呈)") { gave = true; closed = false }
                if has(clause, "[待交送呈报]验(?!收)|验收(?!口径|标准|人|表|单|方)") { awaits = true }
                if has(clause, voided) { endPhase() }
                other = true
            }
        }
        if vague || doing.count > 1 { return [.closed] }
        if let name = doing.first ?? bare { return [.doing(name)] }
        if closed { return [.closed] }
        var facts = Set<Fact>()
        if gave && awaits && !open { facts.insert(.handed) }  // 只说“等验收”不算交过
        if open { facts.insert(.open) }
        if other { facts.insert(.other) }
        return facts
    }

    /// 紧跟着的动词，或者“把……画开”“从……挑选”这样隔着一段才出现的动词。只看到“并”为止。
    private static func work(_ clause: String) -> String? {
        let body = cut(cut(clause, lead), "(?<!合)并.*$")
        if body.hasPrefix("把"), body.contains(#/移[到至]/#) { return "调整中" }
        if body.hasPrefix("用"), body.contains("测试") { return "测试中" }
        let hits = works.compactMap { work -> (name: String, end: String.Index)? in
            let shape = "^(\(work.words))(?!的)"
                + "|^[把将].*(\(work.words))(?=[成为开好出到进掉一]|$)"
                + "|^(从.*[里中内上头]|(按|照|对|就|依|根据).+)(\(work.words))(?![的前后时]|\(nouns))"
            guard has(clause, work.about),
                  let range = body.range(of: shape, options: .regularExpression) else { return nil }
            return (work.name, range.upperBound)
        }
        return hits.max(by: { $0.end < $1.end })?.name
    }

    // MARK: 取值

    /// 空串、null 和别的类型都当没写。
    private static func text(_ value: Any?) -> String? {
        let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    /// ISO 8601，须带时区。只写到分的补上秒，秒的小数单独加回去。
    private static func date(_ value: Any?, _ parser: ISO8601DateFormatter) -> Date? {
        guard var raw = text(value) else { return nil }
        raw = raw.replacingOccurrences(of: "(T\\d\\d:\\d\\d)(Z|[+-])", with: "$1:00$2", options: .regularExpression)
        var rest = 0.0
        if let dot = raw.range(of: "\\.\\d+", options: .regularExpression) {
            rest = Double("0\(raw[dot])") ?? 0
            raw.removeSubrange(dot)
        }
        return parser.date(from: raw)?.addingTimeInterval(rest)
    }

    /// 退补一项的时刻。没有“时刻”这一栏，就取里面最晚的一个时刻。
    private static func returned(_ item: Any, _ parser: ISO8601DateFormatter) -> Date? {
        guard let entry = item as? [String: Any] else { return date(item, parser) }
        return date(entry["时刻"], parser) ?? entry.values.compactMap { date($0, parser) }.max()
    }

    private static func has(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func cut(_ text: String, _ pattern: String) -> String {
        text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
    }
}
