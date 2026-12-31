import SwiftUI

// The parts every window is built from. Each part looks at the current theme and
// draws itself in that style, so the windows only say what a part is for.

private struct DeskReading: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var deskReading: Bool {
        get { self[DeskReading.self] }
        set { self[DeskReading.self] = newValue }
    }
}

struct PanelText: View {
    @Environment(\.deskReading) private var reading
    @Environment(\.panelTheme) private var theme
    private let text: String
    private let bold: Bool
    private let scale: CGFloat
    private let limit: Int?

    init(_ text: String, bold: Bool = false, scale: CGFloat = 1, limit: Int? = nil) {
        self.text = text
        self.bold = bold
        self.scale = scale
        self.limit = limit
    }

    var body: some View {
        if reading {
            Text(text)
                .font(.system(size: (bold ? 14 : 13) * scale, weight: bold ? .semibold : .regular))
                .monospacedDigit()
                .lineSpacing(3)
                .lineLimit(limit)
                .fixedSize(horizontal: false, vertical: true)
        } else if theme.style == .pixel {
            PixelText(text, bold: bold, scale: scale, limit: limit)
        } else {
            Text(text)
                .font(theme.font(bold: bold, scale: scale))
                .lineSpacing(2)
                .lineLimit(limit)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Boxes

/// A rectangle whose corners are cut into stair steps.
struct PixelBox: Shape {
    var steps = 1

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for index in 0...steps {
            path.addRect(rect.insetBy(dx: CGFloat(index) * 2, dy: CGFloat(steps - index) * 2))
        }
        return path
    }
}

private struct PanelFrame: ViewModifier {
    @Environment(\.panelTheme) private var theme
    let fill: Color
    let lifted: Bool
    let depth: CGFloat
    let role: PanelBox.Role

    func body(content: Content) -> some View {
        content.background {
            if theme.style == .pixel {
                ZStack {
                    if lifted { PixelBox().fill(theme.colors.ink).offset(x: depth, y: depth) }
                    PixelBox().fill(theme.colors.ink)
                    PixelBox().fill(fill).padding(2)
                }
            } else {
                let box = PanelBox(theme.style, role, themeID: theme.id), outline = theme.outline(role)
                ZStack {
                    if lifted && theme.id != "otto" { box.fill(theme.colors.ink.opacity(0.06)).offset(y: depth * 0.65) }
                    box.fill(fill)
                    box.strokeBorder(outline.color.opacity(0.65), style: StrokeStyle(lineWidth: min(outline.width, 0.9), lineJoin: .round))
                }
            }
        }
    }
}

extension View {
    /// The theme's box around a card, field or button.
    func panelFrame(_ fill: Color, lifted: Bool = false, depth: CGFloat = 3, role: PanelBox.Role = .card) -> some View {
        modifier(PanelFrame(fill: fill, lifted: lifted, depth: depth, role: role))
    }
}

/// Separates areas. The drawn themes let the change of color do it.
struct PanelRule: View {
    @Environment(\.panelTheme) private var theme
    var faint = false

    var body: some View {
        Rectangle()
            .fill(theme.colors.ink.opacity(faint ? 0.13 : (theme.style == .pixel ? 1 : 0)))
            .frame(height: theme.style == .pixel ? 2 : 1)
    }
}

// MARK: Controls

/// Lifts off its shadow and sinks into it while pressed.
struct PanelButtonStyle: ButtonStyle {
    @Environment(\.panelTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    var fill: Color?
    var ink: Color?
    var sunken = false

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed || sunken
        let drop: CGFloat = theme.id == "otto" ? (configuration.isPressed ? 1 : 0) : (down ? 2 : 0)
        return configuration.label
            .foregroundStyle(ink ?? theme.colors.ink)
            .opacity(isEnabled ? 1 : 0.35)
            .panelFrame(fill ?? theme.colors.card, lifted: !down, depth: 2, role: .control)
            .offset(x: down && theme.style == .pixel ? 2 : 0, y: drop)
            .contentShape(Rectangle())
    }
}

struct PanelCheckbox: View {
    @Environment(\.panelTheme) private var theme
    let isOn: Bool
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PanelIcon(.check)
                .foregroundStyle(isOn ? theme.colors.laneInk : .clear)
                .frame(width: 18, height: 18)
                .panelFrame(isOn ? theme.colors.running : theme.colors.card, role: .control)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
    }
}

/// A plain count next to a label, filled with the lane it belongs to.
struct CountChip: View {
    @Environment(\.panelTheme) private var theme
    let count: Int
    var lane: Lane?

    var body: some View {
        PanelText("\(count)")
            .foregroundStyle(lane == nil ? theme.colors.card : theme.colors.laneInk)
            .padding(.horizontal, 6).padding(.vertical, theme.style == .pixel ? 2 : 1)
            .panelFrame(lane.map(theme.color) ?? theme.colors.ink, role: .control)
    }
}

struct TabBackground: View {
    @Environment(\.panelTheme) private var theme
    let selected: Bool

    var body: some View {
        if theme.style == .pixel {
            ZStack {
                PixelBox().fill(theme.colors.ink)
                PixelBox().fill(selected ? theme.colors.paper : theme.colors.desk).padding(2)
            }
            .padding(.bottom, -6)
            .clipped()
        } else {
            PanelBox(theme.style, themeID: theme.id)
                .fill(theme.colors.paper.opacity(selected ? 1 : 0.45))
                .padding(.bottom, -14)
                .clipped()
        }
    }
}

// MARK: Icons

struct PanelIcon: View {
    enum Name { case refresh, close, power, right, down, up, open, check, alert, search }

    @Environment(\.panelTheme) private var theme
    let name: Name

    init(_ name: Name) { self.name = name }

    var body: some View {
        if theme.style == .pixel {
            PixelIcon(rows: Self.pixels[name]!).fill(style: FillStyle(antialiased: false))
        } else {
            LineIcon(name: name)
                .stroke(style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                .frame(width: name == .right ? 6 : (name == .alert ? 4 : 12), height: name == .down ? 6 : 12)
        }
    }

    private static let pixels: [Name: [String]] = [
        .refresh: ["..####.#", ".#....##", "#....###", "#.......", "#......#", "#......#", ".#....#.", "..####.."],
        .close: ["#.....#", "##...##", ".##.##.", "..###..", ".##.##.", "##...##", "#.....#"],
        .power: ["...##...", ".#.##.#.", "#..##..#", "#..##..#", "#......#", "#......#", ".#....#.", "..####.."],
        .right: ["#...", "##..", "###.", "####", "###.", "##..", "#..."],
        .down: ["#######", ".#####.", "..###..", "...#..."],
        .up: ["...#...", "..###..", ".#####.", "#######", "..###..", "..###..", "..###.."],
        .open: [".#####", "....##", "...#.#", "..#..#", ".#....", "#....."],
        .check: ["......#", ".....##", "#...##.", "##.##..", ".###...", "..#...."],
        .alert: ["##", "##", "##", "##", "..", "##"],
        .search: [".####...", "#....#..", "#....#..", "#....#..", "#....#..", ".#####..", ".....##.", "......##"]
    ]
}

private struct PixelIcon: Shape {
    let rows: [String]

    func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        CGSize(width: rows[0].count * 2, height: rows.count * 2)
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (y, row) in rows.enumerated() {
            for (x, cell) in row.enumerated() where cell == "#" {
                path.addRect(CGRect(x: rect.minX + CGFloat(x) * 2, y: rect.minY + CGFloat(y) * 2, width: 2, height: 2))
            }
        }
        return path
    }
}

private struct LineIcon: Shape {
    let name: PanelIcon.Name

    func path(in rect: CGRect) -> Path {
        var path = Path()
        func line(_ points: [(CGFloat, CGFloat)]) {
            path.addLines(points.map { CGPoint(x: rect.minX + $0.0 * rect.width, y: rect.minY + $0.1 * rect.height) })
        }
        func arc(_ from: Double, _ to: Double, radius: CGFloat = 0.42, center: CGFloat = 0.5) {
            let middle = CGPoint(x: rect.minX + center * rect.width, y: rect.minY + center * rect.height)
            let reach = rect.width * radius
            path.move(to: CGPoint(x: middle.x + cos(from * .pi / 180) * reach, y: middle.y + sin(from * .pi / 180) * reach))
            path.addArc(center: middle, radius: reach, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: false)
        }
        switch name {
        case .refresh: arc(-20, 280); line([(0.38, -0.06), (0.62, 0.09), (0.46, 0.32)])
        case .close: line([(0.1, 0.1), (0.9, 0.9)]); line([(0.9, 0.1), (0.1, 0.9)])
        case .power: arc(-50, 230); line([(0.5, 0), (0.5, 0.5)])
        case .right: line([(0.1, 0.05), (0.9, 0.5), (0.1, 0.95)])
        case .down: line([(0.05, 0.1), (0.5, 0.9), (0.95, 0.1)])
        case .up: line([(0.5, 1), (0.5, 0.08)]); line([(0.1, 0.48), (0.5, 0.08), (0.9, 0.48)])
        case .open: line([(0.12, 0.88), (0.86, 0.14)]); line([(0.3, 0.1), (0.9, 0.1), (0.9, 0.7)])
        case .check: line([(0.05, 0.55), (0.38, 0.88), (0.98, 0.12)])
        case .alert: line([(0.5, 0), (0.5, 0.62)]); line([(0.5, 0.96), (0.5, 1)])
        case .search: arc(0, 360, radius: 0.36, center: 0.4); line([(0.66, 0.66), (0.98, 0.98)])
        }
        return path
    }
}

// MARK: Windows

/// The outer frame shared by every window.
struct PanelWindow<Content: View>: View {
    static var margin: CGFloat { 6 }
    let theme: PanelTheme
    @ViewBuilder let content: Content

    var body: some View {
        Group {
            if theme.style == .pixel {
                content
                    .background(theme.colors.desk)
                    .clipShape(PixelBox(steps: 2))
                    .padding(4)
                    .background {
                        PixelBox(steps: 4).fill(theme.colors.ink).offset(x: Self.margin, y: Self.margin)
                        PixelBox(steps: 4).fill(theme.colors.ink)
                    }
            } else {
                let box = PanelBox(theme.style, .window, themeID: theme.id, motif: theme.frame?.motif)
                let outline = theme.outline(.window)
                content
                    .background(theme.colors.desk)
                    .clipShape(box)
                    .overlay { box.strokeBorder(outline.color, style: StrokeStyle(lineWidth: outline.width, lineJoin: .round)) }
                    .overlay { PanelTrim(theme: theme).allowsHitTesting(false) }
                    .padding(4)
            }
        }
        .padding([.trailing, .bottom], Self.margin)
        .environment(\.panelTheme, theme)
        .environment(\.colorScheme, .light)
    }
}

/// The strip behind a window title.
struct PanelTitleBar: View {
    @Environment(\.panelTheme) private var theme

    var body: some View {
        Canvas { context, size in
            guard theme.style == .pixel else { return }
            let dashboard = size.width <= 430
            let x = (size.width * (dashboard ? 0.5 : 0.56)).rounded(), y = (size.height / 2).rounded()
            let start: CGFloat = dashboard ? 116 : 18
            let end = size.width - (dashboard ? 116 : 50)
            let pixel = FillStyle(antialiased: false)
            let ink = theme.colors.ink
            for (left, right) in [(start, x - 26), (x + 26, end)] where right > left {
                let bar = CGRect(x: left, y: y - 2, width: right - left, height: 1)
                context.fill(Path(bar), with: .color(ink.opacity(0.23)), style: pixel)
                context.fill(Path(bar.offsetBy(dx: 0, dy: 3)), with: .color(.white.opacity(0.6)), style: pixel)
            }
            guard let frame = theme.frame, let rows = frame.glyph else { return }
            for center in [x - 20, x + 20] {
                var star = Path()
                star.addRect(CGRect(x: center - 3, y: y - 1, width: 6, height: 2))
                star.addRect(CGRect(x: center - 1, y: y - 3, width: 2, height: 6))
                context.fill(star, with: .color(ink.opacity(0.54)), style: pixel)
                context.fill(Path(CGRect(x: center - 1, y: y - 1, width: 2, height: 2)), with: .color(.white), style: pixel)
            }
            for (row, line) in rows.enumerated() {
                for (column, mark) in line.enumerated() where mark == "#" || mark == "+" {
                    let cell = CGRect(x: x - 9 + CGFloat(2 * column), y: y - 9 + CGFloat(2 * row),
                                      width: 2, height: 2)
                    context.fill(Path(cell), with: .color(mark == "#" ? theme.colors.ink : frame.accent),
                                 style: pixel)
                }
            }
        }
        .background(theme.colors.desk)
    }
}

/// A short burst of confetti in the lanes' colors.
struct PanelBurst: View {
    static let duration = 0.75
    let id = UUID()
    let origin: CGPoint
    let theme: PanelTheme
    let start: Date

    var body: some View {
        TimelineView(.periodic(from: start, by: theme.style == .pixel ? 0.05 : 1.0 / 60)) { timeline in
            Canvas { context, _ in draw(at: timeline.date.timeIntervalSince(start), in: context) }
        }
        .allowsHitTesting(false)
    }

    private func draw(at time: TimeInterval, in context: GraphicsContext) {
        guard time < Self.duration else { return }
        let colors = Lane.allCases.map(theme.color) + [theme.colors.ink]
        for index in 0..<22 {
            let angle = Double(index) / 22 * 2 * .pi + Double(index % 3) * 0.2
            let speed = 150 + Double(index * 37 % 90)
            let x = origin.x + cos(angle) * speed * time
            let y = origin.y + sin(angle) * speed * time + 420 * time * time
            let size: CGFloat = index.isMultiple(of: 3) ? 6 : 4
            let color = GraphicsContext.Shading.color(colors[index % colors.count])
            if theme.style == .pixel {
                let spot = CGRect(x: (x / 2).rounded() * 2, y: (y / 2).rounded() * 2, width: size, height: size)
                context.fill(Path(spot.insetBy(dx: -1, dy: -1)), with: .color(theme.colors.ink))
                context.fill(Path(spot), with: color)
            } else {
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: size + 1, height: size + 1)), with: color)
            }
        }
    }
}

// The speech bubble and the checklist share the cap height of the tab labels.
// Draw whole two-point cells in the pixel theme. The other pets use ink outlines.
struct DeskHeading: View {
    @Environment(\.panelTheme) private var theme
    let title: String
    var body: some View {
        if theme.style == .pixel {
            PanelText(title, bold: true, limit: 1)
        } else {
            Text(title).font(theme.id == "otto" ? .system(size: 15, weight: .semibold)
                                                 : .custom("STSongti-SC-Bold", size: 16))
                .tracking(0.45).lineLimit(1)
        }
    }
}

struct DeskSymbol: View {
    enum Kind { case conversation, checklist, chart }
    let kind: Kind
    let selected: Bool
    @Environment(\.panelTheme) private var theme

    var body: some View {
        Canvas { pen, _ in
            let ink = selected ? theme.colors.ink : theme.colors.muted
            let wash = selected ? (theme.frame?.accent ?? theme.colors.running) : theme.colors.paper
            if theme.style == .pixel {
                let rows = kind == .chart ? [
                    "......##.", "......##.", "...##.##.", "...##.##.", "##.##.##.",
                    "##.##.##.", "##.##.##.", ".........", "#########"
                ] : kind == .conversation ? [
                    ".#######.", "#+++++++#", "#+++++++#", "#+#+#+#+#",
                    "#+++++++#", "#+++++++#", ".##++###.", "..#+#....", "..##....."
                ] : [
                    "...###...", ".###.###.", ".#.###.#.", ".#+++++#.", ".#++++##.", ".##++#+#.", ".#+##++#.", ".#+++++#.", ".#######."
                ]
                for (y, row) in rows.enumerated() {
                    for (x, cell) in row.enumerated() where cell != "." {
                        let rect = CGRect(x: x * 2, y: y * 2, width: 2, height: 2)
                        pen.fill(Path(rect), with: .color(cell == "#" ? ink : wash), style: FillStyle(antialiased: false))
                    }
                }
                return
            }
            let stroke = StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
            switch kind {
            case .conversation:
                var speech = Path()
                speech.move(to: CGPoint(x: 4.6, y: 13.4))
                speech.addCurve(to: CGPoint(x: 1.2, y: 7.9), control1: CGPoint(x: 2.4, y: 12.4), control2: CGPoint(x: 1.2, y: 10.9))
                speech.addCurve(to: CGPoint(x: 9, y: 1.8), control1: CGPoint(x: 1.2, y: 3.8), control2: CGPoint(x: 4.2, y: 1.8))
                speech.addCurve(to: CGPoint(x: 16.8, y: 8), control1: CGPoint(x: 14.2, y: 1.8), control2: CGPoint(x: 16.8, y: 4.2))
                speech.addCurve(to: CGPoint(x: 8.5, y: 14.2), control1: CGPoint(x: 16.8, y: 12.1), control2: CGPoint(x: 13.4, y: 14.4))
                speech.addQuadCurve(to: CGPoint(x: 4, y: 16.6), control: CGPoint(x: 6.4, y: 16.1))
                speech.closeSubpath()
                pen.fill(speech, with: .color(wash.opacity(0.62)))
                pen.stroke(speech, with: .color(ink), style: stroke)
                for x in [5.5, 9.0, 12.5] {
                    pen.fill(Path(ellipseIn: CGRect(x: x - 0.95, y: 7.15, width: 1.9, height: 1.9)), with: .color(ink))
                }
            case .chart:
                for (x, y) in [(2.0, 10.0), (8.0, 6.0), (14.0, 2.0)] {
                    let bar = Path(roundedRect: CGRect(x: x, y: y, width: 2.7, height: 15 - y), cornerRadius: 0.9)
                    pen.fill(bar, with: .color(ink))
                }
            case .checklist:
                let sheet = Path(roundedRect: CGRect(x: 2.7, y: 2.9, width: 12.6, height: 13.9), cornerRadius: 2.8)
                let clip = Path(roundedRect: CGRect(x: 6, y: 1.2, width: 6, height: 3.6), cornerRadius: 1.6)
                pen.fill(sheet, with: .color(theme.colors.card))
                pen.stroke(sheet, with: .color(ink), style: stroke)
                pen.fill(clip, with: .color(wash))
                pen.stroke(clip, with: .color(ink), style: stroke)
                var check = Path()
                check.move(to: CGPoint(x: 5.9, y: 10.1))
                check.addLine(to: CGPoint(x: 8.1, y: 12.4))
                check.addLine(to: CGPoint(x: 12.2, y: 8.1))
                pen.stroke(check, with: .color(ink), style: StrokeStyle(lineWidth: 1.95, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

/// Only pair this mark with a numeric count. Phases have no implied percentage.
struct DeskMeter: View {
    let completed: Int
    let total: Int
    @Environment(\.panelTheme) private var theme

    var body: some View {
        if total > 0 && (0...total).contains(completed) {
            Canvas { pen, size in
                let pixel = theme.style == .pixel
                let color = theme.id == "otto" ? theme.colors.ink : theme.colors.running
                let outline = theme.colors.ink
                let bounds = CGRect(origin: .zero, size: size)
                let inset = bounds.insetBy(dx: pixel ? 2 : 1, dy: pixel ? 2 : 1)
                let rail = pixel ? PixelBox().path(in: bounds) : Path(roundedRect: bounds, cornerRadius: size.height / 2)
                let track = pixel ? Path(inset) : Path(roundedRect: inset, cornerRadius: inset.height / 2)
                pen.fill(rail, with: .color(outline.opacity(pixel ? 1 : 0.36)))
                pen.fill(track, with: .color(theme.colors.paper))
                guard completed > 0 else { return }
                pen.clip(to: track)
                var fill = inset
                fill.size.width = inset.width * CGFloat(completed) / CGFloat(total)
                if pixel { fill.size.width = fill.width.rounded() }
                pen.fill(Path(fill), with: .color(color))
            }
            .frame(width: 60, height: theme.style == .pixel ? 10 : 8)
            .accessibilityHidden(true)
        }
    }
}

// Let an unlinked row keep its contrast. Only an actionable title has a jump arrow.
struct DeskLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.65 : 1)
    }
}

struct DeskFolder: View {
    @Environment(\.panelTheme) private var theme

    var body: some View {
        Canvas { pen, _ in
            let ink = theme.colors.ink, pixel = theme.style == .pixel
            let tint = theme.id == "otto" ? theme.colors.desk : theme.colors.answers
            let radius: CGFloat = pixel ? 0 : 2.2
            let back = Path(roundedRect: CGRect(x: 1, y: 1, width: 7, height: 7), cornerRadius: radius)
            let sheet = Path(roundedRect: CGRect(x: 1, y: 4, width: 15, height: 9), cornerRadius: radius)
            let width: CGFloat = pixel ? 2 : 1.45
            for part in [back, sheet] {
                pen.fill(part, with: .color(tint))
                pen.stroke(part, with: .color(ink), lineWidth: width)
            }
        }
        .frame(width: 17, height: 14)
        .accessibilityHidden(true)
    }
}
