import AppKit
import SwiftUI

/// What the pet, the card and their windows have in common.
@MainActor
final class PetEntrance: ObservableObject {
    @Published var state = EntranceState()
    @Published var isCardHovered = false
    @Published var trick: PetTrick?
    @Published var reply: PetSaying?
    var saidAt = 0.0
}

/// How long the panel stays, remembered between launches.
@MainActor
final class StayPreference: ObservableObject {
    static let key = "panelStaySeconds"
    @Published private(set) var limit: StayLimit
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        limit = (defaults.object(forKey: Self.key) as? Int).flatMap(StayLimit.init) ?? .standard
    }

    func choose(_ limit: StayLimit) {
        self.limit = limit
        defaults.set(limit.rawValue, forKey: Self.key)
    }
}

/// Reports the pointer entering and leaving a view that handles its own events.
final class HoverWatch: NSObject {
    private let onChange: () -> Void

    @MainActor
    init(_ view: NSView, onChange: @escaping () -> Void) {
        self.onChange = onChange
        super.init()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                            owner: self, userInfo: nil))
    }

    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { onChange() }
    @objc(mouseExited:) func mouseExited(with event: NSEvent) { onChange() }
}

/// Says whether text in a window is being composed or would be left behind. An empty field that merely
/// holds the cursor does not count: a click in the panel can put it there. Keys restart the time by themselves.
@MainActor
enum TextInUse {
    static func isFound(in window: NSWindow) -> Bool {
        window.contentView.map(holdsText) ?? false
    }

    private static func holdsText(_ view: NSView) -> Bool {
        if view.isHidden { return false }
        if let field = view as? NSTextField, field.isEditable, !field.stringValue.isEmpty { return true }
        if let text = view as? NSTextView, text.isEditable, text.hasMarkedText() || !text.string.isEmpty { return true }
        return view.subviews.contains(where: holdsText)
    }
}

/// NSMenuItem retains its handler for exactly the lifetime of this popup.
@MainActor
final class PetActionItem: NSMenuItem {
    private let invoke: () -> Void
    init(_ choice: PetTrick.Choice, perform: @escaping (PetTrick.Kind) -> Void) {
        invoke = { perform(choice.kind) }
        super.init(title: choice.title, action: #selector(runAction), keyEquivalent: "")
        target = self
        image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil)
    }
    required init(coder: NSCoder) { fatalError("Pet actions are created in code") }
    @objc private func runAction(_ sender: NSMenuItem) { invoke() }

    static func menu(theme: String, pet: String, motion: Bool,
                     perform: @escaping (PetTrick.Kind) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for choice in PetTrick.actions(theme: theme, pet: pet, motion: motion) {
            menu.addItem(PetActionItem(choice, perform: perform))
        }
        return menu
    }
}

/// The pet and its toy share the same action menu. A drag still moves both.
final class EntryView<Content: View>: NSHostingView<Content> {
    /// Gets 1 for a click, 2 for the second of a double-click and so on.
    var onPress: ((Int) -> Void)?
    /// The button went down, before it is known whether this is a click.
    var onDown: ((Int) -> Void)?
    var onDrag: ((CGVector) -> Void)?
    var onDrop: (() -> Void)?
    var onMenu: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var onPlay: (() -> Void)?
    var onStroke: (() -> Void)?
    private var downAt: TimeInterval = 0
    private var stroke = StrokeTracker()
    private var press: PressTracker?
    private var counter = ClickCounter()
    private var clicks = 1
    private var tracking: NSTrackingArea?

    /// Clear pixels let clicks through to whatever is below the window. All others belong to this view.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private weak var lastMenuEvent: NSEvent?

    private func requestActions(_ event: NSEvent) {
        // AppKit may ask menu(for:) before handing the very same press to mouseDown.
        guard event !== lastMenuEvent else { return }
        lastMenuEvent = event
        if press?.isDragging == true { onDrop?() }
        press = nil
        stroke = StrokeTracker()
        counter.interrupt()
        onMenu?()
    }

    override func rightMouseDown(with event: NSEvent) { requestActions(event) }

    override func menu(for event: NSEvent) -> NSMenu? {
        if event.type == .leftMouseDown && event.modifierFlags.contains(.control) {
            requestActions(event)
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            requestActions(event)
            return
        }
        if press?.isDragging == true { onDrop?() }
        downAt = event.timestamp
        stroke = StrokeTracker()
        clicks = counter.down(event.clickCount)
        press = PressTracker(at: location(of: event))
        onDown?(clicks)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = location(of: event)
        if let distance = press?.move(to: point) { onDrag?(distance) }
    }

    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        let point = location(of: event)
        let distance = press?.move(to: point)
        press = nil
        if let distance {
            counter.interrupt()
            onDrag?(distance)
            onDrop?()
        } else if let onPlay, event.timestamp - downAt >= 0.52 || event.modifierFlags.contains(.option) {
            counter.interrupt()
            onPlay()
        } else {
            onPress?(clicks)
        }
    }

    /// Once the window follows the pointer, positions within it no longer say where the pointer is.
    private func location(of event: NSEvent) -> NSPoint {
        guard press?.isDragging != true, let window else { return NSEvent.mouseLocation }
        return window.convertPoint(toScreen: event.locationInWindow)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        guard onHover != nil else { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    // SwiftUI tracks tooltips of its own through the same events.
    override func mouseEntered(with event: NSEvent) {
        if let tracking, event.trackingArea === tracking { onHover?(true) } else { super.mouseEntered(with: event) }
    }
    override func mouseMoved(with event: NSEvent) {
        if let onStroke, press == nil, NSEvent.pressedMouseButtons == 0 {
            let point = convert(event.locationInWindow, from: nil)
            let y = isFlipped ? point.y : bounds.height - point.y
            if (49...139).contains(y), stroke.move(x: point.x, at: event.timestamp) { onStroke() }
        }
        super.mouseMoved(with: event)
    }
    override func mouseExited(with event: NSEvent) {
        stroke = StrokeTracker()
        if let tracking, event.trackingArea === tracking { onHover?(false) } else { super.mouseExited(with: event) }
    }
}

/// The stationary window keeps its input target. The visual and its live count
/// move together in this click-through window, even across a task refresh.
struct ToyOverlay: View {
    @ObservedObject var store: TaskStore
    @ObservedObject var work: WorkStore
    @ObservedObject var inbox: AnswerInbox
    @ObservedObject var resolutions: ManualResolutionStore
    let trick: PetTrick
    let theme: PanelTheme
    let pet: Pet
    let ground: CGPoint
    let home: CGPoint

    var body: some View {
        // Observe the same data as the desk button, outside the animation clock.
        let count = TaskBrief(tasks:store.tasks, work:work, inbox:inbox, resolutions:resolutions).taskCount
        TimelineView(.animation(minimumInterval:1.0/40)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            if let run = trick.pursuit {
                ChaseScene(plan:run, theme:theme, pet:pet, ground:ground, time:now-trick.start, count:count)
            } else {
                let frame = trick.sample(now, pixel:theme.style == .pixel)
                ZStack {
                    DeskToken(theme:theme, count:nil, hovering:false, pinned:false, airborne:true)
                        .rotationEffect(.degrees(frame.spin))
                    DeskToken(theme:theme, count:count, hovering:false, pinned:false, badgeOnly:true)
                }
                .frame(width:44,height:48)
                .position(x:home.x+frame.toyX, y:home.y-frame.toyRise)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
