import AppKit
import SwiftUI

/// What the pet, the card and their windows have in common.
@MainActor
final class PetEntrance: ObservableObject {
    @Published var state = EntranceState()
    @Published var isCardHovered = false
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

/// The pet or the card: a click opens the panel, a drag moves both, a right click changes the look.
final class EntryView<Content: View>: NSHostingView<Content> {
    /// Gets 1 for a click, 2 for the second of a double-click and so on.
    var onPress: ((Int) -> Void)?
    /// The button went down, before it is known whether this is a click.
    var onDown: ((Int) -> Void)?
    var onDrag: ((CGVector) -> Void)?
    var onDrop: (() -> Void)?
    var onMenu: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    private var press: PressTracker?
    private var counter = ClickCounter()
    private var clicks = 1
    private var tracking: NSTrackingArea?

    /// Clear pixels let clicks through to whatever is below the window. All others belong to this view.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func rightMouseDown(with event: NSEvent) {
        counter.interrupt()
        onMenu?()
    }

    /// A control-click asks for a menu before it counts as a click.
    override func menu(for event: NSEvent) -> NSMenu? {
        if event.type == .leftMouseDown { onMenu?() }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        if press?.isDragging == true { onDrop?() }
        guard !event.modifierFlags.contains(.control) else {
            press = nil
            counter.interrupt()
            return
        }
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
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    // SwiftUI tracks tooltips of its own through the same events.
    override func mouseEntered(with event: NSEvent) {
        if let tracking, event.trackingArea === tracking { onHover?(true) } else { super.mouseEntered(with: event) }
    }
    override func mouseExited(with event: NSEvent) {
        if let tracking, event.trackingArea === tracking { onHover?(false) } else { super.mouseExited(with: event) }
    }
}
