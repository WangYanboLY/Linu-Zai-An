import AppKit
import SwiftUI

struct PetPose: Equatable {
    var bent = false
    var eyesClosed = false
    var asleep = false
    /// Steps above the ground during a hop.
    var lift = 0
    /// Which "z" is rising while asleep.
    var dream = 0
    /// Stays on for a moment after the landing.
    var happy = false
    /// Small, discrete gestures keep each skin's silhouette intact.
    var gesture = 0
}

struct Pet: Identifiable {
    enum Art {
        case pixel(PetSkin)
        case pictures(PetPictures)
        case status(TaskIcons)
    }

    let id: String
    let name: String
    let art: Art
    /// Nil follows task events. The gallery marks only an explicit choice.
    var chosenIcon: TaskIcon?

    /// A manual choice changes the picture only. Counts, cues and notifications still follow events.
    func displayIcon(for status: TaskIcon) -> TaskIcon {
        guard case .status(let icons) = art else { return status }
        if let chosenIcon { return chosenIcon }
        return icons.isOtto && status == .active ? .quiet : status
    }

    var usesOwnArtwork: Bool {
        if case .status = art { return true }
        return false
    }
}

/// One pet in any style, standing on the same ground. The frame is 120 x 90 at scale 1.
struct PetFigure: View {
    let pet: Pet
    var scale: CGFloat = 1
    var pose = PetPose()
    var status: TaskIcon = .active
    var animate = false

    private var pixelArt: Bool { if case .pixel = pet.art { return true }; return false }
    var body: some View {
        Group {
            switch pet.art {
            case .pixel(let skin):
                MorphingPet(skin: skin, pixel: 3.5 * scale, edge: max(scale, 0.5), pose: pose)
                    .offset(x: 3 * scale, y: 3.5 * scale)
            case .pictures(let pictures):
                Image(nsImage: pictures.image(for: pose))
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 114 * scale, height: 82 * scale, alignment: .bottom)
                    .scaleEffect(x: 1, y: pose.bent ? 0.97 : 1, anchor: .bottom)
                    .offset(x: -1 * scale, y: 3 * scale)
            case .status(let icons):
                TaskPicture(icons: icons, status: pet.displayIcon(for: status), animate: animate)
                    .frame(width: 114 * scale, height: 82 * scale, alignment: .bottom)
                    .offset(x: -1 * scale, y: 3 * scale)
            }
        }
        .rotationEffect(.degrees(pixelArt ? 0 : (pose.gesture == 1 ? -3 : (pose.gesture == 2 ? 3 : 0))), anchor: .bottom)
        .offset(x: CGFloat(pose.gesture == 1 ? -1 : (pose.gesture == 2 ? 1 : 0)) * (pixelArt ? 3.5 : 2) * scale)
        .frame(width: 120 * scale, height: 90 * scale, alignment: .topLeading)
    }
}

/// Each preview plays independently of the desktop status.
struct TaskPicture: View {
    let icons: TaskIcons
    let status: TaskIcon
    var animate = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("assistant.motion") private var motionEnabled = true

    var body: some View {
        let plays = animate && !reduceMotion && motionEnabled
        let nudge = plays && !icons.isOtto && status == .quiet
        let clip = plays ? icons.animation(for: status) : nil
        if nudge || clip != nil {
            StatusPlayer(image: clip ?? icons[status], idle: nudge)
                .allowsHitTesting(false)
        } else {
            let still = Image(nsImage: icons[status]).resizable().interpolation(.high).scaledToFit()
            if icons.isOtto && status == .attention {
                still.clipShape(Circle())
            } else {
                still
            }
        }
    }
}

/// Panels keep their content when ordered out. Pause until the window returns.
private final class StatusImageView: NSImageView {
    private var visibility: NSKeyValueObservation?
    private var source: NSImage?
    private(set) var idle = false

    func display(_ next: NSImage?, idle: Bool) {
        guard next !== source || self.idle != idle else { return }
        animates = false
        self.idle = idle
        source = next
        // Each GIF representation has its own mutable frame cursor.
        image = idle ? next : next?.copy() as? NSImage
        updatePlayback()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        visibility = window?.observe(\.isVisible) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updatePlayback() }
        }
        updatePlayback()
    }

    override func viewDidHide() {
        super.viewDidHide()
        animates = false
        layer?.removeAnimation(forKey: "idleNudge")
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updatePlayback()
    }

    private func updatePlayback() {
        let visible = image != nil && window?.isVisible == true && !isHiddenOrHasHiddenAncestor
        animates = visible && !idle
        guard visible && idle else {
            layer?.removeAnimation(forKey: "idleNudge")
            return
        }
        guard let layer, layer.animation(forKey: "idleNudge") == nil else { return }
        // A brief one-point nudge of the idle control, with no layout or hit area change.
        let nudge = CAKeyframeAnimation(keyPath: "transform.translation.x")
        nudge.values = [0, -1, 1, -0.65, 0.4, 0, 0]
        nudge.keyTimes = [0, 0.014, 0.028, 0.042, 0.056, 0.072, 1]
        nudge.duration = 5
        nudge.repeatCount = .infinity
        layer.add(nudge, forKey: "idleNudge")
    }
}

private struct StatusPlayer: NSViewRepresentable {
    let image: NSImage
    let idle: Bool

    func makeNSView(context: Context) -> StatusImageView {
        let view = StatusImageView()
        view.wantsLayer = true
        view.imageScaling = .scaleProportionallyUpOrDown
        view.imageAlignment = .alignBottom
        return view
    }

    func updateNSView(_ view: StatusImageView, context: Context) {
        view.display(image, idle: idle)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: StatusImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: image.size)
    }

    static func dismantleNSView(_ view: StatusImageView, coordinator: ()) {
        view.display(nil, idle: false)
    }
}

// MARK: What surrounds the pet

/// All three live counts share one small speech slip. The icons make them
/// distinguishable without colour, and a quiet count always keeps its place.
struct DeskTab: Shape {
    var pixel: Bool

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height - 4
        let x = (w / 2).rounded(.down)
        var p = Path()
        if pixel {
            p.addLines([
                CGPoint(x:4,y:0),CGPoint(x:w-4,y:0),CGPoint(x:w-4,y:2),CGPoint(x:w-2,y:2),
                CGPoint(x:w-2,y:4),CGPoint(x:w,y:4),CGPoint(x:w,y:h-4),CGPoint(x:w-2,y:h-4),
                CGPoint(x:w-2,y:h-2),CGPoint(x:w-4,y:h-2),CGPoint(x:w-4,y:h),
                CGPoint(x:x+5,y:h),CGPoint(x:x+5,y:h+2),CGPoint(x:x+2,y:h+2),
                CGPoint(x:x+2,y:h+4),CGPoint(x:x-2,y:h+4),CGPoint(x:x-2,y:h+2),
                CGPoint(x:x-5,y:h+2),CGPoint(x:x-5,y:h),CGPoint(x:4,y:h),
                CGPoint(x:4,y:h-2),CGPoint(x:2,y:h-2),CGPoint(x:2,y:h-4),
                CGPoint(x:0,y:h-4),CGPoint(x:0,y:4),CGPoint(x:2,y:4),
                CGPoint(x:2,y:2),CGPoint(x:4,y:2)])
        } else {
            let end = h / 2
            p.move(to:CGPoint(x:end,y:0))
            p.addLine(to:CGPoint(x:w-end,y:0))
            p.addArc(center:CGPoint(x:w-end,y:end),radius:end,startAngle:.degrees(-90),
                     endAngle:.degrees(90),clockwise:false)
            p.addLine(to:CGPoint(x:x+6,y:h))
            p.addCurve(to:CGPoint(x:x,y:h+4),control1:CGPoint(x:x+3,y:h),control2:CGPoint(x:x+2,y:h+4))
            p.addCurve(to:CGPoint(x:x-6,y:h),control1:CGPoint(x:x-2,y:h+4),control2:CGPoint(x:x-3,y:h))
            p.addLine(to:CGPoint(x:end,y:h))
            p.addArc(center:CGPoint(x:end,y:end),radius:end,startAngle:.degrees(90),
                     endAngle:.degrees(270),clockwise:false)
        }
        p.closeSubpath()
        return p.offsetBy(dx:rect.minX,dy:rect.minY)
    }
}

struct DesktopCounts: View {
    let theme: PanelTheme
    let count: (Lane) -> Int

    private var pixel: Bool { theme.style == .pixel }
    private var mono: Bool { theme.id == "otto" }
    private var paper: Color { mono ? .white : PixelPet.edgeColor }
    private var ink: Color {
        if pixel { return PetSkin.ink }
        if mono { return Color(hex: 0x232323) }
        return Color(hex: theme.style == .pencil ? 0x604638 : 0x422D25)
    }

    /// 55 pt centres the bubble over the pet's face. At three digits, make
    /// room for the leading keyline inside the 124 pt window.
    var centre: CGFloat {
        let content = Lane.allCases.reduce(CGFloat.zero) { $0 + DesktopCounter.width(for: count($1)) }
        return max(55, ((content + 12) / 2).rounded(.up) + 2)
    }

    var body: some View {
        let rim = DeskTab(pixel:pixel)
        let line = StrokeStyle(lineWidth: pixel ? 2 : (mono ? 1 : 1.35), lineJoin: pixel ? .miter : .round)
        HStack(spacing: 0) {
            ForEach(Lane.allCases) { lane in
                if lane != .running {
                    Rectangle().fill(ink.opacity(pixel ? 0.4 : 0.22))
                        .frame(width: pixel ? 1 : 0.75,height: 10)
                        .accessibilityHidden(true)
                }
                DesktopCounter(lane: lane, count: count(lane), theme: theme, ink: ink)
            }
        }
        .padding(.horizontal, pixel ? 4 : 5)
        .frame(height:22)
        .padding(.bottom,4)
        .background {
            rim.stroke(paper, style: StrokeStyle(lineWidth: pixel ? 4 : 3.2,
                                                  lineJoin: pixel ? .miter : .round))
            rim.fill(mono ? .white : Color(hex:0xFFFDF6))
            if theme.style == .pencil {
                Canvas { pen, size in
                    var seed: UInt32 = 294
                    func rough() -> CGFloat {
                        seed = seed &* 1_664_525 &+ 1_013_904_223
                        return CGFloat(seed >> 16) / 65_535
                    }
                    var specks = Path()
                    for _ in 0..<225 {
                        let x = rough() * size.width, y = rough() * 22
                        specks.move(to: CGPoint(x:x, y:y))
                        specks.addLine(to: CGPoint(x:x+0.8, y:y-0.6))
                    }
                    pen.stroke(specks, with: .color(ink.opacity(0.085)), lineWidth: 0.6)
                }
                .clipShape(rim)
                .accessibilityHidden(true)
            }
            rim.stroke(style: line).fill(ink, style: FillStyle(antialiased: !pixel))
        }
        .accessibilityElement(children:.contain)
    }
}

/// The same mark is used on the pet and on the matching disclosure in the panel.
struct DesktopLaneMark: View {
    let lane: Lane
    let theme: PanelTheme
    let ink: Color

    private var pixel: Bool { theme.style == .pixel }
    private var mono: Bool { theme.id == "otto" }
    private var tint: Color {
        if mono { return ink }
        switch lane {
        case .running: return Color(hex: pixel ? 0x5EB477 : 0x529473)
        case .answers: return Color(hex: pixel ? 0xF4BB51 : 0xDAA152)
        case .attention: return Color(hex: pixel ? 0xEA7050 : 0xD76D58)
        }
    }

    @ViewBuilder var body: some View {
        if pixel { pixelMark } else { drawnMark }
    }

    private var drawnMark: some View {
        Canvas { pen, _ in
            let edge = StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round)
            switch lane {
            case .running:
                var play = Path()
                play.move(to:CGPoint(x:2.3,y:2))
                play.addQuadCurve(to:CGPoint(x:4.4,y:1.35),control:CGPoint(x:2.6,y:0.3))
                play.addLine(to:CGPoint(x:10.4,y:5.1))
                play.addQuadCurve(to:CGPoint(x:10.4,y:6.9),control:CGPoint(x:11.7,y:6))
                play.addLine(to:CGPoint(x:4.4,y:10.65))
                play.addQuadCurve(to:CGPoint(x:2.3,y:10),control:CGPoint(x:2.6,y:11.7))
                play.closeSubpath()
                pen.fill(play,with:.color(tint))
                pen.stroke(play,with:.color(ink),style:edge)
            case .answers:
                let body = Path(roundedRect:CGRect(x:0.5,y:2,width:11,height:8),cornerRadius:1.7)
                pen.fill(body,with:.color(mono ? .white : tint.opacity(0.83)))
                pen.stroke(body,with:.color(ink),style:edge)
                var fold = Path()
                fold.addLines([CGPoint(x:1.2,y:3),CGPoint(x:6,y:6.5),CGPoint(x:10.8,y:3)])
                pen.stroke(fold,with:.color(ink),style:edge)
            case .attention:
                let badge = Path(ellipseIn:CGRect(x:0.5,y:0.5,width:11,height:11))
                pen.fill(badge,with:.color(tint))
                pen.stroke(badge,with:.color(ink),style:edge)
                let mark: Color = mono ? .white : ink
                pen.fill(Path(roundedRect:CGRect(x:5.15,y:2.35,width:1.7,height:4.3),cornerRadius:0.8),with:.color(mark))
                pen.fill(Path(ellipseIn:CGRect(x:5.1,y:7.75,width:1.8,height:1.8)),with:.color(mark))
            }
        }.frame(width:12,height:12)
    }

    private var pixelMark: some View {
        let rows: [String]
        switch lane {
        case .running: rows = ["##.....","#x##...","#xxx##.","#xxxxx#","#xxx##.","#x##...","##....."]
        case .answers: rows = [".......","#######","##xxx##","#x###x#","#xxxxx#","#######","......."]
        case .attention: rows = ["..###..",".#xxx#.","#xx#xx#","#xx#xx#","#xx#xx#","#xxxxx#","#xx#xx#",".#xxx#.","..###.."]
        }
        return Canvas { pen, _ in
            for (y,row) in rows.enumerated() {
                for (x,cell) in row.enumerated() where cell != "." {
                    pen.fill(Path(CGRect(x:1.5 * CGFloat(x),y:1.5 * CGFloat(y),width:1.5,height:1.5)),
                             with:.color(cell == "#" ? ink : tint),style:FillStyle(antialiased:false))
                }
            }
        }.frame(width:10.5,height:CGFloat(rows.count)*1.5)
    }
}

private struct DesktopCounter: View {
    let lane: Lane
    let count: Int
    let theme: PanelTheme
    let ink: Color

    private var label: String { count > 99 ? "99+" : String(count) }
    private var pixel: Bool { theme.style == .pixel }
    private var mono: Bool { theme.id == "otto" }

    static func width(for count: Int) -> CGFloat {
        count > 99 ? 36 : (count > 9 ? 33 : 29)
    }

    var body: some View {
        let quiet = count == 0
        let width = Self.width(for: count)
        HStack(spacing: pixel ? 3 : 2.5) {
            DesktopLaneMark(lane: lane, theme: theme, ink: ink)
            if pixel {
                pixelLabel
            } else {
                Text(label)
                    .font(.system(size: count > 99 ? 10 : 12,weight:.bold,design: mono ? .default : .rounded))
                    .monospacedDigit().foregroundStyle(ink)
            }
        }
        .opacity(quiet ? 0.57 : 1)
        .frame(width:width,height:22)
        .contentShape(Rectangle())
        .help("\(lane.badgeTitle)：\(count)")
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("\(lane.badgeTitle) \(count)")
    }

    private static let glyphs: [Character:[UInt8]] = [
        "0":[7,5,5,5,7], "1":[2,6,2,2,7], "2":[7,1,7,4,7], "3":[7,1,7,1,7],
        "4":[5,5,7,1,1], "5":[7,4,7,1,7], "6":[7,4,7,5,7], "7":[7,1,2,2,2],
        "8":[7,5,7,5,7], "9":[7,5,7,1,7], "+":[0,2,7,2,0]
    ]

    private var pixelLabel: some View {
        let unit: CGFloat = count > 99 ? 1.5 : 2
        return Canvas { pen, _ in
            for (i,c) in label.enumerated() {
                for (y,row) in (Self.glyphs[c] ?? []).enumerated() {
                    for x in 0..<3 where row & (4 >> x) != 0 {
                        let box = CGRect(x:CGFloat(i*4+x)*unit,y:CGFloat(y)*unit,width:unit,height:unit)
                        pen.fill(Path(box),with:.color(ink),style:FillStyle(antialiased:false))
                    }
                }
            }
        }
        .frame(width:CGFloat(label.count*4-1)*unit,height:5*unit)
    }
}

/// The count inside the dashboard lane button.
struct LaneBadge: View {
    let lane: Lane
    let count: Int
    let theme: PanelTheme
    let diameter: CGFloat

    var body: some View {
        let isPixel = theme.style == .pixel
        let shadow = isPixel ? CGSize(width: 1, height: 1.5) : .zero
        let edge = theme.id == "otto" ? Color.white : PixelPet.edgeColor
        let fontSize = diameter * (count > 99 ? 0.34 : 0.46)
        Text(count > 99 ? "99+" : "\(count)")
            .font(isPixel ? .system(size: fontSize, weight: .semibold) : .custom("STYuanti-SC-Bold", size: fontSize))
            .foregroundStyle(theme.colors.laneInk)
            .frame(width: diameter, height: diameter)
            .background { Circle().inset(by: 0.6).fill(theme.color(lane)) }
            .overlay { Circle().strokeBorder(theme.colors.laneInk, lineWidth: isPixel ? 1.25 : 1.6) }
            .background { Circle().fill(theme.colors.laneInk).offset(shadow) }
            .background { Circle().fill(edge).padding(-1) }
            .background { Circle().fill(edge).padding(-1).offset(shadow) }
            .help("\(lane.title)：\(count)")
            .accessibilityLabel("\(lane.title) \(count)")
    }
}

extension View {
    /// A thin pale rim that keeps dark drawings visible on a dark desktop.
    func stickerEdge() -> some View {
        let rim = PixelPet.edgeColor
        return shadow(color: rim, radius: 0, x: 1).shadow(color: rim, radius: 0, x: -1)
            .shadow(color: rim, radius: 0, y: 1).shadow(color: rim, radius: 0, y: -1)
    }
}

/// The little "z z z" of a sleeping pet, one more letter per frame.
struct PetDream: View {
    let frame: Int
    let theme: PanelTheme
    private static let glyph = ["#####", "...#.", "..#..", ".#...", "#####"]
    private static let pixelSpots: [(x: CGFloat, y: CGFloat, unit: CGFloat)] = [(0, 9, 1), (10, 5, 1.5), (22, 0, 2)]
    private static let spots: [(x: CGFloat, y: CGFloat, unit: CGFloat)] = [(1, 28, 1), (6, 16, 1.5), (12, 1, 2)]

    var body: some View {
        Canvas { context, _ in
            let positions = theme.style == .pixel ? Self.pixelSpots : Self.spots
            for spot in positions.prefix(frame) {
                if theme.style != .pixel {
                    let letter = Text("z").font(.custom("STYuanti-SC-Bold", size: spot.unit * 8.5))
                    for (x, y) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                        context.draw(letter.foregroundColor(PixelPet.edgeColor), at: CGPoint(x: spot.x + 4 + CGFloat(x), y: spot.y + 4 + CGFloat(y)))
                    }
                    context.draw(letter.foregroundColor(theme.colors.ink), at: CGPoint(x: spot.x + 4, y: spot.y + 4))
                    continue
                }
                var letter = Path(), outline = Path()
                for (y, row) in Self.glyph.enumerated() {
                    for (x, cell) in row.enumerated() where cell == "#" {
                        let rect = CGRect(x: spot.x + 1 + CGFloat(x) * spot.unit, y: spot.y + 1 + CGFloat(y) * spot.unit,
                                          width: spot.unit, height: spot.unit)
                        letter.addRect(rect)
                        outline.addRect(rect.insetBy(dx: -1, dy: -1))
                    }
                }
                context.fill(outline, with: .color(PixelPet.edgeColor))
                context.fill(letter, with: .color(PetSkin.ink))
            }
        }
        .frame(width: theme.style == .pixel ? 36 : 25, height: 36)
    }
}
