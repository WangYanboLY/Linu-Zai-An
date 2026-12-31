import CoreGraphics
import Foundation

// Decisions behind the pet and the task card beside it. Nothing here knows about windows.

/// The two things on the desktop that open the panel.
enum PetEntry: Equatable { case pet, card }

/// Which entry holds the panel open. Changing the page inside the panel does not change it.
struct EntranceState: Equatable {
    private(set) var selected: PetEntry?
    /// Goes up with every click that opens the panel from the pet.
    private(set) var cheers = 0
    private(set) var isCheering = false
    /// Goes up with every double-click on the pet.
    private(set) var delights = 0
    /// A pinned panel stays until the user closes it, whichever entry holds it.
    private(set) var isPinned = false

    enum Outcome: Equatable { case opened, closed, closesUnlessDoubled, pinned, ignored }

    /// One mouse click. Opening is immediate. Closing from the pet waits until this can no longer
    /// become a double-click, so that a double-click never makes the panel blink.
    mutating func click(_ entry: PetEntry, count: Int) -> Outcome {
        guard entry == .pet else {
            press(entry)
            return selected == nil ? .closed : .opened
        }
        if count == 2 { pin(); return .pinned }
        if count > 2 { return .ignored }
        if selected == .pet { return .closesUnlessDoubled }
        press(.pet)
        return .opened
    }

    /// Opens the panel from the pet if need be and keeps it.
    mutating func pin() {
        selected = .pet
        isCheering = true
        isPinned = true
        delights += 1
    }

    /// The same entry closes the panel again, the other one takes it over.
    mutating func press(_ entry: PetEntry) {
        if selected == entry { close(); return }
        selected = entry
        isCheering = entry == .pet
        if isCheering { cheers += 1 }
    }

    /// Opens without ever closing, for notifications.
    mutating func reveal(_ entry: PetEntry) {
        guard selected != entry else { return }
        selected = entry
        isCheering = false
    }

    mutating func close() {
        selected = nil
        isCheering = false
        isPinned = false
    }

    /// The look picker takes the panel's place, but never that of a pinned one. Says whether the panel stays.
    mutating func makeWayForPicker() -> Bool {
        if !isPinned { close() }
        return isPinned
    }
}

/// How long the panel waits once the pointer has left. Stored as seconds, zero for never.
enum StayLimit: Int, CaseIterable, Identifiable {
    case tenSeconds = 10, halfMinute = 30, minute = 60, fiveMinutes = 300, never = 0

    static let standard = StayLimit.halfMinute
    var id: Int { rawValue }
    /// Nil keeps the panel open.
    var seconds: TimeInterval? { self == .never ? nil : TimeInterval(rawValue) }

    var title: String {
        switch self {
        case .tenSeconds: return "10 秒"
        case .halfMinute: return "30 秒"
        case .minute: return "1 分钟"
        case .fiveMinutes: return "5 分钟"
        case .never: return "常驻"
        }
    }
}

/// Decides when a panel left alone may close. The time runs only while the pointer is away
/// after it has been there, so a panel opened by a notification waits to be visited first.
struct PanelStay: Equatable {
    /// Tells one opening from the next. A check that belongs to an earlier one does nothing.
    private(set) var visit = 0
    private(set) var isOpen = false
    private(set) var leftAt: Date?
    private var wasVisited = false

    /// Also called when an open panel is asked for again, which only restarts the time.
    @discardableResult
    mutating func open() -> Int {
        if !isOpen {
            visit += 1
            isOpen = true
            wasVisited = false
        }
        leftAt = nil
        return visit
    }

    mutating func close() {
        isOpen = false
        leftAt = nil
    }

    /// The pointer came back, or something was clicked or typed.
    mutating func touch() {
        guard isOpen else { return }
        wasVisited = true
        leftAt = nil
    }

    /// True once the panel should close. Anything that holds it starts the time afresh.
    mutating func check(_ visit: Int, at now: Date, inside: Bool, held: Bool, limit: TimeInterval?) -> Bool {
        guard isOpen, visit == self.visit else { return false }
        if inside { wasVisited = true }
        guard !inside, !held, wasVisited, let limit else { leftAt = nil; return false }
        guard let leftAt, leftAt <= now else { self.leftAt = now; return false }
        return now.timeIntervalSince(leftAt) >= limit
    }
}

/// Counts clicks in a row. A drag or a menu in between starts the count again.
struct ClickCounter {
    private var clicks = 0

    /// Takes the system's count for the button that just went down.
    mutating func down(_ systemCount: Int) -> Int {
        clicks = systemCount > 1 ? clicks + 1 : 1
        return clicks
    }
    mutating func interrupt() { clicks = 0 }
}

/// Tells a click from a drag. A drag stays one, even when it comes back to where it began.
struct PressTracker {
    static let threshold: CGFloat = 4
    let start: CGPoint
    private(set) var isDragging = false

    init(at start: CGPoint) { self.start = start }

    /// The distance to move the pet by, or nil while this may still be a click.
    mutating func move(to point: CGPoint) -> CGVector? {
        let distance = CGVector(dx: point.x - start.x, dy: point.y - start.y)
        if hypot(distance.dx, distance.dy) >= Self.threshold { isDragging = true }
        return isDragging ? distance : nil
    }
}

/// Lets the preview out once the pointer has rested on the card for a moment.
struct PreviewGate {
    static let delay: TimeInterval = 0.2
    private var entered: Date?

    mutating func enter(at now: Date) { entered = now }
    /// Also called for a click or a drag, so the pointer has to come back before the next preview.
    mutating func reset() { entered = nil }

    func isOpen(at now: Date, blocked: Bool) -> Bool {
        guard !blocked, let entered else { return false }
        return now.timeIntervalSince(entered) >= Self.delay
    }
}

/// The small jump after a click: a high arc, then a low one. Whole phases are at rest.
enum PetBounce {
    static let duration: TimeInterval = 0.6
    /// Held instead of a jump when the system asks for less motion.
    static let still: CGFloat = 3.5

    static func height(at phase: Double) -> CGFloat {
        let time = phase - phase.rounded(.down)
        return time < 0.62 ? 11 * sin(.pi * time / 0.62) : 4 * sin(.pi * (time - 0.62) / 0.38)
    }

    static let delightDuration: TimeInterval = 1.1
    /// Three arcs after a double-click, higher than the ones above.
    static func delight(at phase: Double) -> CGFloat {
        let time = phase - phase.rounded(.down)
        if time < 0.42 { return 17 * sin(.pi * time / 0.42) }
        if time < 0.74 { return 11 * sin(.pi * (time - 0.42) / 0.32) }
        return 5 * sin(.pi * (time - 0.74) / 0.26)
    }
}

/// Where things go around the pet, in screen coordinates with the origin at the bottom left.
enum PetPlacement {
    enum Side: Equatable { case left, right, above, below }

    static let cardSize = CGSize(width: 44, height: 48)
    private static let cardGap: CGFloat = 2
    /// The card stands on about the same ground as the pet.
    private static let cardRise: CGFloat = 6
    private static let gap: CGFloat = 8

    /// Whether the pointer is on one of the windows or crossing the gap between them.
    static func isNear(_ point: CGPoint, _ windows: [CGRect]) -> Bool {
        windows.contains { $0.insetBy(dx: -gap - 4, dy: -gap - 4).contains(point) }
    }

    /// Keeps the current side while it has room, so the card does not jump about.
    static func cardSide(pet: CGRect, visible: CGRect, current: Side = .left) -> Side {
        let needed = cardGap + cardSize.width
        let left = pet.minX - visible.minX, right = visible.maxX - pet.maxX
        if (current == .right ? right : left) >= needed { return current == .right ? .right : .left }
        return left >= right ? .left : .right
    }

    static func card(pet: CGRect, side: Side, visible: CGRect) -> CGRect {
        let x = side == .right ? pet.maxX + cardGap : pet.minX - cardGap - cardSize.width
        let y = clamp(pet.minY + cardRise, visible.minY, visible.maxY - cardSize.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: cardSize)
    }

    /// The first side with room that leaves every obstacle uncovered. When the screen
    /// is too small for that, the one that covers least.
    static func window(size: CGSize, anchor: CGRect, avoiding obstacles: [CGRect], order: [Side], visible: CGRect) -> CGRect {
        let around = obstacles.reduce(anchor) { $0.union($1) }
        let area = visible.insetBy(dx: gap, dy: gap)
        func inside(_ origin: CGPoint) -> CGRect {
            CGRect(x: clamp(origin.x, area.minX, area.maxX - size.width),
                   y: clamp(origin.y, area.minY, area.maxY - size.height), width: size.width, height: size.height)
        }
        let candidates = order.map { side -> CGRect in
            let middle = CGPoint(x: anchor.midX - size.width / 2, y: anchor.midY - size.height / 2)
            switch side {
            case .right: return inside(CGPoint(x: around.maxX + gap, y: middle.y))
            case .left: return inside(CGPoint(x: around.minX - gap - size.width, y: middle.y))
            case .above: return inside(CGPoint(x: middle.x, y: around.maxY + gap))
            case .below: return inside(CGPoint(x: middle.x, y: around.minY - gap - size.height))
            }
        }
        func covered(_ frame: CGRect) -> CGFloat {
            (obstacles + [anchor]).reduce(0) { sum, obstacle in
                let shared = frame.intersection(obstacle)
                return shared.isNull ? sum : sum + shared.width * shared.height
            }
        }
        return candidates.first { covered($0) == 0 }
            ?? candidates.min { covered($0) < covered($1) }
            ?? inside(anchor.origin)
    }

    private static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        max(low, min(value, high))
    }
}

/// A shared time line for two windows. Their real hit targets never move.
struct PetTrick: Equatable {
    enum Kind: CaseIterable { case catchToy, volley, tap, nuzzle, hello, hop, snooze, peek, drift, wiggle }
    static let toys: [Kind] = [.catchToy,.volley,.tap]

    struct Choice {
        let title: String
        let kind: Kind
        let symbol: String
        init(_ title: String, _ kind: Kind, _ symbol: String) {
            self.title = title; self.kind = kind; self.symbol = symbol
        }
    }

    // The object is the one drawn by DeskToken. A shared animal id may carry a
    // different toy in a different skin. Imported pets get generic actions.
    static func actions(theme: String, pet: String, motion: Bool) -> [Choice] {
        let calm = [Choice(motion ? "摸摸头" : "比个心", .nuzzle, "heart"),
                    Choice("打个盹", .snooze, "moon.zzz")]
        guard motion else { return calm }
        let toy: (String, Kind)
        let move: (String, Kind)
        switch theme + "/" + pet {
        case "pixel/cream", "pixel/tabby", "pixel/calico", "pixel/black", "line/cat", "pencil/cat":
            toy = ("拨毛线球", .volley); move = ("探头看", .peek)
        case "pixel/shiba", "line/dog": toy = ("接住骨头", .catchToy); move = ("摇一摇", .wiggle)
        case "pixel/puppy": toy = ("追皮球", .volley); move = ("欢跳两下", .hop)
        case "pixel/bunny", "line/bunny": toy = ("接胡萝卜", .catchToy); move = ("蹦两下", .hop)
        case "pixel/panda": toy = ("碰碰春笋", .tap); move = ("左右晃", .wiggle)
        case "pixel/fox": toy = ("接樱桃", .catchToy); move = ("探头看", .peek)
        case "pixel/bear", "line/bear": toy = ("推蜂蜜罐", .tap); move = ("点点头", .hello)
        case "pixel/koala": toy = ("拨桉树枝", .volley); move = ("探头看", .peek)
        case "pixel/hamster", "pencil/hamster": toy = ("接瓜子", .catchToy); move = ("探头看", .peek)
        case "pixel/pig": toy = ("拱苹果", .tap); move = ("扭一扭", .wiggle)
        case "pixel/cow", "line/lamb": toy = ("碰奶瓶", .tap); move = ("点点头", .hello)
        case "pixel/sheep": toy = ("拨牧铃", .volley); move = ("蹦两下", .hop)
        case "pixel/capybara", "pencil/capybara": toy = ("碰碰橘子", .tap); move = ("晃悠悠", .wiggle)
        case "pixel/chick": toy = ("啄蛋壳", .tap); move = ("跳两下", .hop)
        case "pixel/penguin", "line/penguin": toy = ("接小鱼", .catchToy); move = ("摇摇摆摆", .wiggle)
        case "pixel/frog": toy = ("碰睡莲", .tap); move = ("蛙跳", .hop)
        case "pixel/dino": toy = ("滚恐龙蛋", .tap); move = ("探头看", .peek)
        case "pixel/octopus", "line/jellyfish": toy = ("推贝壳", .tap); move = ("漂一会儿", .drift)
        case "pixel/ghost": toy = ("拨南瓜灯", .volley); move = ("飘起来", .drift)
        case "pixel/unicorn": toy = ("接星星", .catchToy); move = ("腾空", .drift)
        case "pixel/mushroom": toy = ("碰碰小蘑菇", .tap); move = ("冒个头", .peek)
        case "line/duck": toy = ("拨小花", .volley); move = ("摇摇摆摆", .wiggle)
        case "line/mouse": toy = ("推奶酪", .tap); move = ("探头看", .peek)
        case "pencil/shiba": toy = ("接饭团", .catchToy); move = ("蹦两下", .hop)
        case "pencil/penguin": toy = ("抛毛帽", .catchToy); move = ("左右晃", .wiggle)
        case "pencil/duck": toy = ("踢雨靴", .tap); move = ("摇摇摆摆", .wiggle)
        case "pencil/seal": toy = ("推小船", .tap); move = ("浮起来", .drift)
        case "pencil/redpanda": toy = ("接苹果", .catchToy); move = ("探头看", .peek)
        case "pencil/hedgehog": toy = ("滚橡果", .tap); move = ("探头看", .peek)
        default:
            switch theme {
            case "nai": toy = ("晃晃布丁", .tap); move = ("扭一扭", .wiggle)
            case "otto": toy = ("推滚木", .tap); move = ("左右摇摆", .wiggle)
            default: toy = ("玩玩具", .catchToy); move = ("跳两下", .hop)
            }
        }
        return [Choice(toy.0, toy.1, "circle.dotted"), Choice(move.0, move.1, "sparkles")] + calm
    }

    /// Words never leave the local view, including names and old @-style addresses.
    static func reaction(to words: String) -> Kind? {
        let text = words.lowercased().filter { !$0.isWhitespace }
        func mentions(_ phrases: [String]) -> Bool { phrases.contains(where:text.contains) }
        if mentions(["晚安","睡","休息","困","打盹","goodnight","nap","💤"]) { return .snooze }
        if mentions(["抱","摸","蹭","乖","可爱","爱你","喜欢","亲","辛苦","累","难过","抱抱","hug","❤️","❤","🥰"]) { return .nuzzle }
        if mentions(["探头","冒个头"]) { return .peek }
        if mentions(["漂一","浮起","飘起","腾空"]) { return .drift }
        if mentions(["摇一摇","扭一扭","摇摆","晃悠悠"]) { return .wiggle }
        if mentions(["跳","蹦","开心","加油","棒","成功","好耶","jump","🎉"]) { return .hop }
        if mentions(["追皮球","追球","踢球","踢毛线球"]) { return .volley }
        if mentions(["接住","接球","抛","扔","catch"]) { return .catchToy }
        if mentions(["拍球","拍一拍","打球","拍两下"]) { return .volley }
        if mentions(["推一推","推球","碰一下","滚一滚"]) { return .tap }
        if mentions(["陪我玩","玩","毛线","皮球","玩具","play","🧶"]) { return nil }
        if mentions(["你好","在吗","早安","早上好","嗨","hello","hi!","招手","拜拜","👋"]) { return .hello }
        return [.hello, .nuzzle, .hop].randomElement() ?? .hello
    }

    let kind: Kind
    let start: TimeInterval
    let onLeft: Bool
    var still = false
    var pursuit: ToyRun?
    var duration: Double {
        if let pursuit { return pursuit.duration }
        switch kind {
        case .catchToy: return 2.14
        case .volley: return 2.44
        case .tap: return 1.68
        case .nuzzle: return 1.28
        case .hello: return 1.45
        case .hop: return 1.66
        case .peek: return 1.7
        case .drift: return 2.85
        case .wiggle: return 1.65
        case .snooze: return 3.8
        }
    }
    var hasToy: Bool { Self.toys.contains(kind) }

    struct Frame {
        var dx = 0.0, rise = 0.0, lean = 0.0
        var toyX = 0.0, toyRise = 0.0, spin = 0.0
        var heart = 0.0
        var smile = false, rest = false, bend = false
        var dream = 0
    }
    func sample(_ now: Double, pixel: Bool) -> Frame {
        let t = (now - start) / duration
        guard t > 0, t < 1 else { return Frame() }
        if still {
            // System Reduce Motion or local animations off. No flight, offset or rotation.
            return kind == .snooze ? Frame(rest: true, dream: 2) : Frame(heart: 0.5, smile: true)
        }
        let direction = onLeft ? -1.0 : 1.0
        func unit(_ a: Double, _ b: Double) -> Double { min(1, max(0, (t-a)/(b-a))) }
        func ease(_ a: Double, _ b: Double) -> Double {
            let v = unit(a,b)
            return v*v*(3-2*v)
        }
        func arc(_ a: Double, _ b: Double) -> Double {
            let v = unit(a,b)
            return 4*v*(1-v)
        }
        var f = Frame()
        switch kind {
        case .catchToy:
            // Wind up, a single leap, catch at the outside paw, two settling bounces.
            let reach = ease(0.12,0.35) - ease(0.5,0.82)
            f.dx = direction * (-3*arc(0,0.18) + 8*reach)
            f.rise = 12 * arc(0.14,0.50) + 3 * arc(0.5,0.66)
            f.lean = direction * (5 * reach - 3 * arc(0.53,0.79))
            f.toyX = -direction * 40 * (ease(0.08,0.37)-ease(0.47,0.96))
            f.toyRise = 17*arc(0.08,0.41) + 12*arc(0.41,0.70) + 4*arc(0.70,0.87) + 1.3*arc(0.87,0.98)
            f.spin = -direction * 19 * (arc(0.08,0.41)-arc(0.41,0.70))
            f.smile = t > 0.38 && t < 0.91
        case .volley:
            // Two little taps at the turning points send the toy back towards its spot.
            let a = arc(0.02,0.44), b = arc(0.44,0.81)
            let tap = arc(0.14,0.34) + arc(0.55,0.73)
            f.dx = direction * 7*tap
            f.rise = 10*arc(0.15,0.39)+7*arc(0.55,0.78)
            f.lean = direction * (5*tap-3*arc(0.34,0.52))
            f.toyX = -direction*(39*a + 38*b)
            f.toyRise = 8*a + 15*b + 4*arc(0.81,0.98)
            f.spin = direction * 20*(a-b)
            f.smile = t > 0.61
        case .tap:
            // Inspect the object, nose it along the ground, then spring back.
            f.dx = direction * 7 * (ease(0,0.36) - ease(0.48,0.72))
            f.lean = direction * (6*arc(0,0.55) - 4*arc(0.55,0.82))
            f.rise = 6*arc(0.47,0.75)
            f.toyX = -direction * 39*(ease(0.07,0.39)-ease(0.40,0.87))
            f.toyRise = 2*arc(0.07,0.39) + 8*arc(0.4,0.68) + 2.5*arc(0.68,0.9)
            f.spin = f.toyX * 0.42
            f.smile = t > 0.37 && t < 0.91
        case .peek:
            let peek = ease(0.08,0.37)-ease(0.64,0.90)
            f.dx = direction * 7 * peek
            f.rise = 5 * arc(0.08,0.45) + 3 * arc(0.49,0.82)
            f.lean = direction * 8 * peek
            f.bend = (0.02...0.15).contains(t) || (0.85...0.94).contains(t)
            f.smile = (0.48...0.82).contains(t)
        case .drift:
            let lift = ease(0,0.32) - ease(0.66,1)
            f.rise = lift * (10.5 + 2.4 * cos(4 * .pi * t))
            f.dx = direction * 6 * sin(2 * .pi * t) * sin(.pi * t)
            f.lean = -f.dx
            f.smile = lift > 0.55
        case .wiggle:
            let sway = sin(6 * .pi * t) * sin(.pi * t)
            f.dx = direction * 7 * sway
            f.lean = f.dx * 1.35
            f.rise = 4 * abs(sway)
            f.smile = (0.21...0.87).contains(t)
            f.bend = abs(sway) < 0.15 && t > 0.12 && t < 0.91
        case .hop:
            let bounce = arc(0.12,0.51) + 0.65 * arc(0.55,0.86)
            f.rise = 13 * bounce
            f.dx = direction * 3.5 * (arc(0.08,0.51)-arc(0.55,0.89))
            f.lean = direction * 5 * (arc(0.12,0.51)-arc(0.55,0.86))
            f.smile = t > 0.12
            f.bend = t < 0.12 || (0.51...0.55).contains(t) || (0.86...0.92).contains(t)
        case .hello:
            let nod = arc(0,0.23) + arc(0.26,0.5)
            f.bend = nod > 0.47
            f.rise = 4 * arc(0.5,0.87)
            f.dx = direction * 4 * (arc(0.28,0.59)-arc(0.59,0.94))
            f.lean = direction * 6 * (arc(0.25,0.59)-arc(0.59,0.94))
            f.smile = t > 0.5
        case .snooze:
            let sleep = ease(0,0.18)-ease(0.8,1)
            f.rest = sleep > 0.45
            f.bend = sleep > 0.22
            f.dx = 4 * sleep
            f.lean = -7 * sleep
            f.rise = 3.5 * (arc(0.2,0.51) + arc(0.53,0.82))
            f.dream = Int(t * 7) % 4
        case .nuzzle:
            let nudge = arc(0,0.32) - arc(0.32,0.64) + 0.42*arc(0.64,0.96)
            f.lean = nudge * 5
            f.dx = nudge * 3.6
            f.rise = 2.5*abs(nudge)
            f.heart = unit(0.12,0.96)
            f.smile = true
        }
        if pixel {
            func snap(_ value: Double, _ pitch: Double) -> Double { (value / pitch).rounded() * pitch }
            f.toyX = snap(f.toyX,2); f.toyRise = snap(f.toyRise,2)
            f.dx = snap(f.dx,3.5); f.rise = snap(f.rise,3.5)
            f.lean = 0; f.spin = 0
        }
        return f
    }
}

/// Requires three long passes, so simply crossing the pet or moving to a menu never counts.
struct StrokeTracker {
    private var anchor: CGFloat?
    private var last = 0.0
    private var previousDirection = 0
    private var passes = 0
    mutating func move(x: CGFloat, at time: TimeInterval) -> Bool {
        if time - last > 0.55 { self = StrokeTracker() }
        last = time
        guard let origin = anchor else { anchor = x; return false }
        let d = x - origin
        guard abs(d) >= 17 else { return false }
        let direction = d > 0 ? 1 : -1
        if direction != previousDirection { passes += 1 }
        previousDirection = direction
        anchor = x
        if passes < 3 { return false }
        self = StrokeTracker()
        return true
    }
}
