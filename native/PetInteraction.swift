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

/// A press outside the look picker closes it. The release of the same press must not open it again.
struct PickerDismissal {
    private var press: (window: Int, at: CGPoint)?

    mutating func closed(byPressIn window: Int, at point: CGPoint) { press = (window, point) }
    /// Also forgets the press, so the next one counts.
    mutating func isSamePress(in window: Int, at point: CGPoint) -> Bool {
        defer { press = nil }
        guard let press, press.window == window else { return false }
        return hypot(point.x - press.at.x, point.y - press.at.y) < PressTracker.threshold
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
