import AppKit
import SwiftUI

struct TokenReport: Decodable {
    let generated_at: Double
    let sources: [TokenSource]
    let note: String?
}
struct TokenSource: Decodable, Identifiable {
    let id: String
    let name: String
    let windows: [TokenWindow]
    let note: String?
}
struct TokenWindow: Decodable, Identifiable {
    let id: String
    let start: Double?
    let total: Int64
    let cached: Int64
    let rows: [TokenRow]
    let previous: Int64?
    let note: String?
}
struct TokenRow: Decodable, Identifiable {
    let name: String
    let tokens: Int64
    let share: Double
    let cached: Int64
    let input: Int64
    let output: Int64
    let model: String?
    let model_kind: String?
    let effort: String?
    let models: [String]?
    let last_model: String?
    let partial: Bool?
    var seat_title: String? = nil
    var seat_topic: String? = nil
    var id: String { name }
    var label: String {
        if model_kind == "mixed" { return last_model.map { $0 + " ⁺" } ?? "混用" }
        return model ?? "—"
    }
    var modelDetail: String {
        let strength = effort.map { " · " + $0.capitalized } ?? ""
        let incomplete = partial == true ? " · 部分未记录" : ""
        switch model_kind {
        case "current": return "当前配置  " + label + strength + incomplete
        case "recent": return "最近使用  " + label + incomplete
        case "mixed":
            let last = last_model.map { " · 最近 " + $0 } ?? ""
            return (models ?? []).joined(separator: " / ") + last + incomplete
        default: return "模型未记录"
        }
    }
}

/// Local, explicit contact statistics. Never infer a round from the presence of a conversation.
struct ContactReport: Decodable {
    struct Person: Decodable, Identifiable {
        let name: String
        let thread_id: String
        let rounds: Int?
        let last_at: Double?
        var id: String { thread_id.lowercased() }
        var target: URL? {
            guard UUID(uuidString: id) != nil else { return nil }
            return URL(string:"codex://threads/" + id)
        }
    }
    let start: Double
    let end: Double
    let rows: [Person]
    let missing: Int?

    func checked(names: [String:String]) -> ContactReport? {
        guard start > 0, end >= start, rows.count <= 1024 else { return nil }
        var known = Set<String>()
        let people = rows.filter { row in
            guard let n = row.rounds, n >= 0, row.target != nil, !row.name.isEmpty,
                  names[row.id] == row.name || names[row.thread_id] == row.name else { return false }
            if n == 0 {
                guard row.last_at == nil else { return false }
            } else {
                guard let date = row.last_at, date >= start, date <= end else { return false }
            }
            return known.insert(row.id).inserted
        }.sorted { a,b in
            if a.rounds != b.rounds { return (a.rounds ?? 0) < (b.rounds ?? 0) }
            if a.last_at != b.last_at { return (a.last_at ?? 0) < (b.last_at ?? 0) }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return ContactReport(start:start, end:end, rows:Array(people.prefix(3)),
                             missing:max(0,missing ?? 0) + rows.count - people.count)
    }

    static func file<Value: Decodable>(_ type: Value.Type, _ url: URL) -> Value? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let length = attrs[.size] as? Int, length <= 1_048_576,
              let data = try? Data(contentsOf:url), data.count <= 1_048_576 else { return nil }
        return try? JSONDecoder().decode(type, from:data)
    }

    static func read() -> ContactReport? {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".agent-pet")
        let data: Self?
        if let script = Bundle.main.url(forResource:"contact_stats", withExtension:"py") {
            data = TokenReader.run(Self.self, script:script)
        } else {
            data = file(Self.self,root.appendingPathComponent("contact_stats.json"))
        }
        guard let names = file([String:String].self,root.appendingPathComponent("人员映射.json")) else { return nil }
        return data?.checked(names:names)
    }
}

enum TokenReader {
    /// Runs off the main actor. Never forwards stderr or raw accounting files to the UI.
    static func read(script: URL) -> TokenReport? { run(TokenReport.self, script:script) }

    static func run<Result: Decodable>(_ type: Result.Type, script: URL) -> Result? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-IB", script.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            var data = Data()
            while let part = try pipe.fileHandleForReading.read(upToCount: 65536), !part.isEmpty {
                guard data.count + part.count <= 8_388_608 else {
                    process.terminate()
                    process.waitUntilExit()
                    return nil
                }
                data.append(part)
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return try JSONDecoder().decode(type, from: data)
        } catch { return nil }
    }
}

@MainActor
final class TokenTrackerStore: ObservableObject {
    static let shared = TokenTrackerStore()
    @Published private(set) var report: TokenReport?
    @Published private(set) var loading = false
    @Published private(set) var failed = false
    @Published private(set) var contactReport: ContactReport?
    @Published private(set) var readingContacts = false
    @Published var showContacts = false {
        didSet {
            guard showContacts != oldValue else { return }
            if showContacts {
                polling?.cancel(); polling = nil
                readContacts()
            } else { resumeIfNeeded() }
        }
    }
    private func readContacts() {
        guard !readingContacts else { return }
        readingContacts = true
        Task {
            let result = await Task.detached(priority:.utility) { ContactReport.read() }.value
            contactReport = result
            readingContacts = false
        }
    }
    private var viewers = 0
    private var panelVisible = true
    private var polling: Task<Void, Never>?
    private let script: URL?

    init(script: URL? = Bundle.main.url(forResource: "token_tracker", withExtension: "py")) {
        self.script = script
    }
    func start() {
        viewers += 1
        resumeIfNeeded()
    }
    func setPanelVisible(_ visible: Bool) {
        guard visible != panelVisible else { return }
        panelVisible = visible
        if visible { resumeIfNeeded() }
        else { polling?.cancel(); polling = nil }
    }
    private func resumeIfNeeded() {
        guard panelVisible, viewers > 0, polling == nil else { return }
        guard !showContacts else { readContacts(); return }
        refresh()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.refresh()
            }
        }
    }
    func stop() {
        viewers = max(0, viewers - 1)
        if viewers == 0 { polling?.cancel(); polling = nil; showContacts = false }
        // An in-flight index is allowed to finish and remains available on return.
    }
    @Published private(set) var petUsage = LinuUsage()
    func refresh() {
        petUsage = LinuUsage.read()
        if showContacts { readContacts(); return }
        guard !loading else { return }
        guard let script else { failed = true; return }
        loading = true
        failed = false
        Task {
            let result = await Task.detached(priority: .utility) { TokenReader.read(script: script) }.value
            if let result, !result.sources.isEmpty { report = result }
            else {
                if report == nil { report = result }
                failed = true
            }
            loading = false
        }
    }
}

struct TokenPalette {
    var ink: Color = .primary
    var muted: Color = .secondary
    var accent: Color = .primary
    var wash: Color = .primary.opacity(0.07)
    var card: Color = .white
    var radius: CGFloat = 8
}

@MainActor
struct TokenTrackerView: View {
    @ObservedObject var tracker: TokenTrackerStore
    @Binding var selectedWindow: String
    @Binding private var sourceID: String
    @Binding private var resetID: String
    var palette: TokenPalette
    @State private var expanded: String?
    @State private var details = false
    private let fmt = IntegerFormatStyle<Int64>.number
    init(tracker: TokenTrackerStore? = nil, selectedWindow: Binding<String> = .constant("1h"),
         sourceID: Binding<String> = .constant(""), resetID: Binding<String> = .constant("reset"),
         palette: TokenPalette = .init()) {
        self.tracker = tracker ?? .shared
        _selectedWindow = selectedWindow
        _sourceID = sourceID
        _resetID = resetID
        self.palette = palette
    }
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M/d HH:mm"
        return f
    }()
    private func time(_ seconds: Double) -> String {
        Self.clock.string(from: Date(timeIntervalSince1970: seconds))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if tracker.showContacts { contacts }
            else if sourceID == "linu" {
                controls(petSource, sources)
                let values = tracker.petUsage.display(selectedWindow)
                HStack(spacing: 24) {
                    Text(values.0 + " tokens")
                    Text(values.1)
                }
                .font(.system(size: 23, weight: .medium).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            else if let report = tracker.report,
                    let source = report.sources.first(where: { $0.id == sourceID }) ?? report.sources.first {
                controls(source, sources)
                if tracker.failed {
                    Text("刷新失败，已保留上次结果").foregroundStyle(palette.muted).padding(.bottom, 6)
                }
                let short = source.windows.first { $0.id == "reset" }
                let week = source.windows.first { $0.id == "weekly" }
                let separate = selectedWindow == "reset" && short?.start != nil && week?.start != nil && short?.start != week?.start
                let useWeek = selectedWindow == "reset" && (separate ? resetID == "weekly" : short?.start == nil && week?.start != nil)
                let id = useWeek ? "weekly" : selectedWindow
                let window = source.windows.first { $0.id == id }
                if let w = window, let start = w.start {
                    summary(w, start, report.generated_at, separate, source)
                    ranking(w, source.id).id(source.id + "|" + id)
                } else {
                    placeholder("未记录重置时间", loading: false)
                }
            } else {
                controls(sources[0], sources)
                placeholder(tracker.failed ? "用量暂不可用" : "正在读取用量", loading: !tracker.failed)
            }
            if sourceID != "linu" || tracker.showContacts { contactButton }
        }
        .padding(.horizontal, 16).padding(.top, 14)
        .foregroundStyle(palette.ink)
        .onAppear { tracker.start() }
        .onDisappear { tracker.stop() }
        .onChange(of: selectedWindow) { _ in resetDetail() }
        .onChange(of: sourceID) { _ in resetDetail() }
        .onChange(of: resetID) { _ in resetDetail() }
    }

    private func resetDetail() { expanded = nil; details = false }

    private func placeholder(_ title: String, loading: Bool) -> some View {
        VStack(spacing: 10) {
            if loading { ProgressView().controlSize(.small) }
            Text(title).font(.system(size: 14))
            if tracker.failed { Button("重试") { tracker.refresh() } }
        }.foregroundStyle(palette.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var contactButton: some View {
        Button {
            tracker.showContacts.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: tracker.showContacts ? "chart.bar" : "person.2").foregroundStyle(palette.ink)
                Text(tracker.showContacts ? "返回用量" : "最少联系").fontWeight(.medium)
                Spacer()
                Image(systemName: tracker.showContacts ? "chevron.up" : "chevron.right").fontWeight(.medium)
            }
            .font(.system(size: 14)).padding(.horizontal, 4)
            .frame(height: 40).contentShape(Rectangle())
            .overlay(alignment:.top) { Rectangle().fill(palette.ink.opacity(0.14)).frame(height:1) }
        }.buttonStyle(.plain)
    }

    private var contacts: some View {
        VStack(alignment:.leading, spacing: 12) {
            Text("最少联系").font(.system(size: 19, weight: .semibold))
            if let record = tracker.contactReport {
                Text(time(record.start) + "  –  " + time(record.end))
                    .font(.system(size: 14)).monospacedDigit().foregroundStyle(palette.muted)
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("姓名").frame(maxWidth:.infinity, alignment:.leading)
                        Text("亲聊").frame(width:60,alignment:.trailing)
                        Text("上次联系").frame(width:118,alignment:.trailing)
                        Color.clear.frame(width:16, height:1)
                    }.font(.system(size: 14, weight: .medium)).foregroundStyle(palette.muted).padding(.vertical, 10)
                    ForEach(record.rows) { row in
                        Button {
                            if let url = row.target { NSWorkspace.shared.open(url) }
                        } label: {
                            HStack(spacing: 8) {
                                Text(row.name).fontWeight(.medium).frame(maxWidth:.infinity, alignment:.leading)
                                Text("\(row.rounds ?? 0) 轮").monospacedDigit().frame(width:60,alignment:.trailing)
                                Text(row.last_at.map(time) ?? "—").monospacedDigit().frame(width:118, alignment:.trailing)
                                Image(systemName:"arrow.up.right").foregroundStyle(palette.muted).frame(width:16)
                            }.font(.system(size: 15)).lineLimit(1).padding(.vertical, 14)
                            .contentShape(Rectangle())
                            .overlay(alignment:.top) { Rectangle().fill(palette.ink.opacity(0.12)).frame(height:1) }
                        }.buttonStyle(.plain).help("打开" + row.name + "的对话")
                    }
                }
                if let n = record.missing, n > 0 {
                    Text("\(n) 人记录不全").foregroundStyle(palette.muted)
                } else if record.rows.isEmpty { Text("暂无联系记录") }
            } else if tracker.readingContacts {
                ProgressView().controlSize(.small)
            } else {
                Text("暂无可核对的联系记录").foregroundStyle(palette.muted)
            }
            Spacer(minLength: 0)
        }.padding(.horizontal,4).frame(maxWidth:.infinity, alignment:.leading)
    }

    private let petSource = TokenSource(id:"linu",name:"狸奴",windows:[],note:nil)
    private var sources: [TokenSource] {
        let base = tracker.report?.sources ?? []
        let list = base.isEmpty ? [("codex","朝臣"),("claude","冯保"),("claude-second","陈矩")].map {
            TokenSource(id:$0.0,name:$0.1,windows:[],note:nil)
        } : base
        return list.filter { $0.id != "linu" } + [petSource]
    }

    private func controls(_ source: TokenSource, _ sources: [TokenSource]) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 1) {
                interval("1 小时", "1h")
                interval("24 小时", "24h")
                interval("上次重置", "reset")
            }
            .padding(3).background(palette.wash, in: RoundedRectangle(cornerRadius: palette.radius))
            Menu {
                ForEach(sources) { s in
                    Button { sourceID = s.id } label: {
                        if s.id == source.id { Label(s.id == "codex" ? "朝臣" : s.name, systemImage: "checkmark") }
                        else { Text(s.id == "codex" ? "朝臣" : s.name) }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(source.id == "codex" ? "朝臣" : source.name).font(.system(size: 14, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }.frame(height: 32).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .disabled(sources.count < 2).accessibilityLabel("来源 " + (source.id == "codex" ? "朝臣" : source.name))
        }.padding(.bottom, 12)
    }

    private func interval(_ name: String, _ id: String) -> some View {
        let on = id == selectedWindow
        return Button { selectedWindow = id } label: {
            Text(name).font(.system(size: 13.5, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? palette.ink : palette.muted)
                .frame(maxWidth: .infinity, minHeight: 27)
                .background(on ? palette.card : .clear, in: RoundedRectangle(cornerRadius: max(0, palette.radius - 2)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func summary(_ w: TokenWindow, _ start: Double, _ end: Double, _ separate: Bool, _ source: TokenSource) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button { details.toggle() } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(w.total, format: fmt).font(.system(size: 24, weight: .semibold)).monospacedDigit()
                        Text("tokens").font(.system(size: 13)).foregroundStyle(palette.muted)
                    }.lineLimit(1).minimumScaleFactor(0.78).contentShape(Rectangle())
                }.buttonStyle(.plain).help("查看统计明细")
                Spacer(minLength: 0)
                if separate {
                    Picker("重置周期", selection: $resetID) {
                        Text("短窗").tag("reset")
                        Text("周窗").tag("weekly")
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 106)
                }
            }
            HStack(spacing: 7) {
                Text(time(start) + "  –  " + time(end)).foregroundStyle(palette.muted)
                Spacer(minLength: 0)
                if let previous = w.previous, previous > 0, w.total > 0 {
                    let ratio = Double(w.total) / Double(previous)
                    let period = w.id == "1h" ? "比上小时 " : w.id == "24h" ? "比前一天 " : "比上期 "
                    let text = period + (ratio >= 10 ? String(format: "×%.0f", ratio) : String(format: "%+.0f%%", (ratio - 1) * 100))
                    Text(text).fontWeight(.medium).foregroundStyle(palette.accent)
                        .help("上一等长时段 " + previous.formatted() + " tokens")
                }
            }.font(.system(size: 13)).monospacedDigit()
            if details {
                if let previous = w.previous { Text("上一等长时段 \(previous, format: fmt)") }
                Text("缓存读取 \(w.cached, format: fmt)").monospacedDigit()
                if let note = w.note, !note.isEmpty { Text(note) }
                if let note = source.note, !note.isEmpty { Text(note) }
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 2).padding(.bottom, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.ink.opacity(0.14)).frame(height: 1) }
    }

    private func ranking(_ w: TokenWindow, _ source: String) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(w.rows.sorted { $0.tokens == $1.tokens ? $0.name < $1.name : $0.tokens > $1.tokens }) { row in
                    entry(row, source + "|" + w.id + "|" + row.name, w.rows.count > 1, source == "codex" ? row.seat_title : nil)
                }
                if w.rows.isEmpty { placeholder("暂无用量", loading: false).padding(.vertical, 22) }
            }.padding(.horizontal, 2).padding(.bottom, 10)
        }.scrollIndicators(.never)
    }

    @ViewBuilder
    private func seatHeading(_ title: String, _ topic: String?) -> some View {
        let name = Text(title).fontWeight(.semibold).foregroundStyle(palette.ink)
        if let topic, !topic.isEmpty {
            let subject = Text(topic).foregroundStyle(palette.muted)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    name.fixedSize()
                    Spacer(minLength: 0)
                    subject.fixedSize()
                }
                VStack(alignment: .leading, spacing: 3) { name; subject }
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            name.fixedSize(horizontal: false, vertical: true)
        }
    }

    private func entry(_ row: TokenRow, _ key: String, _ multiple: Bool, _ seat: String?) -> some View {
        let open = expanded == key
        let pct = min(1, max(0, row.share))
        let share = pct > 0 && pct < 0.001 ? "<0.1%" : String(format: "%.1f%%", pct * 100)
        return VStack(alignment: .leading, spacing: 0) {
            Button { expanded = open ? nil : key } label: {
                VStack(alignment: .leading, spacing: 7) {
                    if let seat {
                        seatHeading(seat, row.seat_topic).font(.system(size: 14))
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if seat == nil {
                            Text(row.name).fontWeight(.medium).truncationMode(.middle).frame(minWidth: 44, alignment: .leading)
                        }
                        Text(row.label).foregroundStyle(palette.muted).fixedSize()
                        Spacer(minLength: 0)
                        Text(row.tokens, format: fmt).monospacedDigit().fixedSize()
                        if multiple { Text(share).monospacedDigit().foregroundStyle(palette.muted).frame(width: 59, alignment: .trailing) }
                    }.font(.system(size: 14)).lineLimit(1)
                    if multiple { GeometryReader { geo in
                        let bar = RoundedRectangle(cornerRadius: min(2, palette.radius))
                        bar.fill(palette.ink.opacity(0.075))
                            .overlay(alignment: .leading) {
                                bar.fill(palette.accent).frame(width: max(pct > 0 ? 1 : 0, geo.size.width * pct))
                            }
                    }.frame(height: 3) }
                }.padding(.vertical, 10).contentShape(Rectangle())
            }.buttonStyle(.plain).help(row.name + " · " + row.modelDetail)
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    Text(row.name).fontWeight(.medium)
                    Text(row.modelDetail)
                    Text("输入 \(row.input, format: fmt)   输出 \(row.output, format: fmt)")
                    Text("缓存读取 \(row.cached, format: fmt)")
                }.font(.system(size: 13)).monospacedDigit().foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    .background(palette.wash, in: RoundedRectangle(cornerRadius: palette.radius))
                    .padding(.bottom, 4)
            }
        }
    }
}
