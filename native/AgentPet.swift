import AppKit
import ApplicationServices
import Combine
import SwiftUI
import UserNotifications

private struct PetView: View {
    static let size = NSSize(width: 124, height: 158)
    /// Room for a hop above the status strip, which floats higher over the taller drawn pets.
    private static let headroom: CGFloat = 32
    private static let lift: CGFloat = 16
    @ObservedObject var store: TaskStore
    @ObservedObject var work: WorkStore
    @ObservedObject var inbox: AnswerInbox
    @ObservedObject var resolutions: ManualResolutionStore
    @ObservedObject var look: PetLook
    @ObservedObject var entrance: PetEntrance
    let onPress: () -> Void
    let onPin: () -> Void
    let onMenu: () -> Void

    var body: some View {
        let overview = Overview(tasks: store.tasks, work: work, inbox: inbox, resolutions: resolutions)
        let isSelected = entrance.state.selected == .pet
        CheeringPet(cheers: entrance.state.cheers, delights: entrance.state.delights,
                    isCheering: entrance.state.isCheering, theme: look.theme) { height in
            if look.pet.usesOwnArtwork {
                ZStack(alignment: .topLeading) {
                    Color.clear
                    PetFigure(pet: look.pet, scale: 1.14, status: overview.taskIcon, animate: true)
                        .offset(x: -9.5, y: 20.6 - height)
                    badges(overview).offset(y: -Self.lift - height)
                }
                .offset(y: Self.headroom)
                .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
                .contentShape(Rectangle())
                .transaction { $0.animation = nil }
            } else {
                MovingFigure(overview: overview, key: look.key) { pose in
                    figure(overview, pose: entrance.state.isCheering ? pose.cheered : pose, height: height)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Agent Pet，" + Lane.allCases.map { "\($0.badgeTitle) \(overview.badgeCount($0))" }.joined(separator: "，"))
        .accessibilityValue(entrance.state.isPinned ? "已展开，已固定" : (isSelected ? "已展开" : "已收起"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onPress)
        .accessibilityAction(named: "展开并固定", onPin)
        .accessibilityAction(named: "换皮肤和主题", onMenu)
    }

    private func badges(_ overview: Overview) -> some View {
        let strip = DesktopCounts(theme: look.panelTheme, count: { overview.badgeCount($0) })
        return strip.position(x: strip.centre, y: 18)
    }

    private func figure(_ overview: Overview, pose: PetPose, height: CGFloat) -> some View {
        let isPixel = look.theme.style == .pixel
        // Pixel pets move in whole pixels.
        let rise = CGFloat(pose.lift) * 3.5 + (isPixel ? (height / 3.5).rounded() * 3.5 : height)
        // Keep the outline in the window at the peak of two coincident hops.
        // Sleeping pixel pets leave a short row for their rising z's.
        let restingY: CGFloat = isPixel ? (pose.asleep ? -10 : 0) : -Self.lift
        let counterY = max(-34, restingY + (rise > 0 ? -rise : (pose.bent ? 1 : 0)))
        return ZStack(alignment: .topLeading) {
            Color.clear
            if !isPixel {
                Ellipse()
                    .fill(Color.black.opacity(max(0.07, 0.17 - Double(rise) / 210)))
                    .frame(width: 74 - rise * 1.5, height: 7)
                    .blur(radius: 1.5)
                    .offset(x: 17 + rise * 0.75, y: 114)
            }
            if isPixel {
                PetFigure(pet: look.pet, pose: pose).offset(x: -1, y: 32.5 - rise)
            } else {
                PetFigure(pet: look.pet, scale: 1.14, pose: pose).stickerEdge().offset(x: -9.5, y: 20.6 - rise)
            }
            badges(overview)
                .offset(y: counterY)
            if pose.asleep {
                PetDream(frame: pose.dream, theme: look.theme).offset(x: isPixel ? 87 : 88, y: isPixel ? 20 : 26)
            }
        }
        .offset(y: Self.headroom)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .contentShape(Rectangle())
    }
}

private extension PetPose {
    /// Awake and pleased for as long as a click on the pet holds the panel open.
    var cheered: PetPose {
        var pose = self
        pose.happy = true
        pose.asleep = false
        pose.eyesClosed = false
        return pose
    }
}

/// Answers a click on any pet, whether it is drawn, a still picture or an animated one.
private struct CheeringPet<Content: View>: View {
    let cheers: Int
    let delights: Int
    let isCheering: Bool
    let theme: PanelTheme
    @ViewBuilder let content: (CGFloat) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = 0.0
    @State private var delight = 0.0
    /// Shown instead of the moving rings when the system asks for less motion.
    @State private var stillRings = false

    private struct Jump: View, Animatable {
        var phase: Double
        var delight: Double
        let still: CGFloat
        let content: (CGFloat) -> Content
        var animatableData: AnimatablePair<Double, Double> {
            get { AnimatablePair(phase, delight) }
            set { (phase, delight) = (newValue.first, newValue.second) }
        }
        // The jump of the first click runs into the one of the second instead of adding to it.
        var body: some View { content(still + max(PetBounce.height(at: phase), PetBounce.delight(at: delight))) }
    }

    var body: some View {
        Jump(phase: phase, delight: delight, still: isCheering && reduceMotion ? PetBounce.still : 0, content: content)
            .overlay { DelightRings(phase: stillRings ? 0.4 : delight, theme: theme) }
            .onChange(of: cheers) { _ in
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: PetBounce.duration)) { phase += 1 }
            }
            .onChange(of: delights) { _ in
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: PetBounce.delightDuration)) { delight += 1 }
            }
            .task(id: delights) {
                guard delights > 0, reduceMotion else { return }
                stillRings = true
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if !Task.isCancelled { stillRings = false }
            }
            .onChange(of: isCheering) { cheering in
                // Closing the panel ends the jump at once.
                if !cheering {
                    withTransaction(Transaction(animation: nil)) { phase += 1; delight += 1; stillRings = false }
                }
            }
    }
}

/// Small accents that rise beside the pet after a double-click. They stay below the counts.
private struct DelightRings: View, Animatable {
    var phase: Double
    let theme: PanelTheme
    var animatableData: Double {
        get { phase }
        set { phase = newValue }
    }
    private static let spots: [(x: CGFloat, y: CGFloat, size: CGFloat)] =
        [(10, 122, 9), (15, 97, 6), (8, 82, 5), (110, 124, 6), (115, 100, 9), (107, 82, 5)]

    /// Keep the flares in the outer gutters, in integer steps like the sprite.
    private func pixelFlares(at time: Double) -> some View {
        Canvas { context, size in
            let step = (time * 8).rounded(.down) * 2
            func tile(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color) {
                let box = CGRect(x: x, y: y, width: width, height: height)
                context.fill(Path(box), with: .color(color), style: FillStyle(antialiased: false))
            }
            func star(x: CGFloat, y: CGFloat, tone: Color, large: Bool) {
                let reach: CGFloat = large ? 4 : 2
                let y = y - step
                tile(x - 2, y - reach - 1, 4, 2 * reach + 2, theme.colors.ink)
                tile(x - reach - 1, y - 2, 2 * reach + 2, 4, theme.colors.ink)
                tile(x - 1, y - reach, 2, 2 * reach, tone)
                tile(x - reach, y - 1, 2 * reach, 2, tone)
                if large { tile(x - 1, y - 1, 2, 2, .white) }
            }
            star(x: 6, y: 88, tone: theme.colors.answers, large: time < 0.6)
            star(x: 7, y: 121, tone: theme.colors.running, large: false)
            star(x: size.width - 7, y: 79, tone: theme.colors.attention, large: false)
            star(x: size.width - 6, y: 106, tone: theme.colors.answers, large: time > 0.2 && time < 0.8)
        }
        .opacity(time < 0.75 ? 1 : (1 - time) * 4)
    }

    var body: some View {
        let time = phase - phase.rounded(.down)
        ZStack(alignment: .topLeading) {
            Color.clear
            if time > 0 && theme.style == .pixel {
                pixelFlares(at: time)
            } else if time > 0 {
                ForEach(Self.spots.indices, id: \.self) { index in
                    let spot = Self.spots[index]
                    let colors = [theme.colors.running, theme.colors.answers, theme.colors.attention]
                    Circle()
                        .strokeBorder(colors[index % 3], lineWidth: 2)
                        .background(Circle().strokeBorder(theme.colors.ink.opacity(0.35), lineWidth: 3).padding(-0.5))
                        .frame(width: spot.size, height: spot.size)
                        .scaleEffect(0.5 + 0.7 * min(1, time * 2))
                        .position(x: spot.x, y: spot.y - 14 * time)
                        .opacity(time < 0.6 ? 1 : (1 - time) / 0.4)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Only animated themes own a motion clock.
private struct MovingFigure<Content: View>: View {
    let overview: Overview
    let key: String
    let content: (PetPose) -> Content
    @StateObject private var motion = PetMotion()
    @State private var calls = 0
    /// Results and requests, but never an answer that merely ended.
    private var waiting: Int { overview.results.count + overview.count(.attention) }

    var body: some View {
        content(motion.pose)
            .onAppear {
                calls = waiting
                motion.isWorking = overview.count(.running) > 0
            }
            .onChange(of: overview.count(.running)) { motion.isWorking = $0 > 0 }
            .onChange(of: waiting) { count in
                if count > calls { motion.hop(times: 2) }
                calls = count
            }
            .onChange(of: key) { _ in motion.hop() }
    }
}

private final class FloatingPanel: NSPanel {
    /// The pet, the card and the preview never take the keyboard away from another app.
    var takesKeyboard = true
    override var canBecomeKey: Bool { takesKeyboard }
    override var canBecomeMain: Bool { false }
    /// A click, a scroll or a key in this window.
    var onInput: (() -> Void)?
    private var isPressed = false
    /// A button that went down here is still held, even outside the window.
    var holdsPointer: Bool { isPressed && NSEvent.pressedMouseButtons != 0 }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            isPressed = true
            onInput?()
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            isPressed = false
            onInput?()
        case .keyDown, .scrollWheel: onInput?()
        default: break
        }
        super.sendEvent(event)
    }
}

@MainActor
private final class PetAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store = TaskStore()
    private let work = WorkStore()
    private let inbox = AnswerInbox()
    private let resolutions = ManualResolutionStore()
    private let thoughtStore = ThoughtStore()
    private let library = ConversationLibrary()
    private let notifier = LocalNotifier()
    private let route = DashboardRoute()
    private let look = PetLook()
    private let entrance = PetEntrance()
    private let stayPreference = StayPreference()
    private var stay = PanelStay()
    private var stayTimer: Timer?
    /// Closes the panel once a click on the pet is known not to be a double-click.
    private var closing: Timer?
    private var dashboardHover: HoverWatch?
    private var openMenus = 0
    private var menuWatch: [AnyCancellable] = []
    private var petWindow: FloatingPanel!
    private var cardWindow: FloatingPanel!
    private var previewWindow: FloatingPanel!
    private var dashboardWindow: FloatingPanel!
    private var lookMenu: LookMenu?
    private var pickerOpening: NSKeyValueObservation?
    private var cardSide = PetPlacement.Side.left
    /// Where the pet and the card stood when a drag began.
    private var dragOrigin: (pet: NSPoint, card: NSPoint)?
    private var previewGate = PreviewGate()
    private var previewTimer: Timer?
    private var shownPreview: (look: String, brief: TaskBrief)?
    private var collectorProcess: Process?
    private var isQuitting = false
    private var shadows: AnyCancellable?
    private var themeChange: AnyCancellable?
    private var suona: NSSound?
    private var pendingNotifications: [NotificationTarget] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        notifier.prepare(onOpen: { [weak self] target in self?.open(target) })
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.arguments.contains("--notification-icon-test") {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, authorizationError in
                if let authorizationError {
                    NSLog("Agent Pet icon test authorization failed: %@", authorizationError.localizedDescription)
                }
                guard granted else { return }
                let content = UNMutableNotificationContent()
                content.title = "Agent Pet 图标测试"
                content.body = "请查看这条提醒左侧的应用图标。"
                let request = UNNotificationRequest(
                    identifier: "agent-pet.icon-test.\(UUID().uuidString)",
                    content: content,
                    trigger: nil
                )
                UNUserNotificationCenter.current().add(request) { error in
                    if let error { NSLog("Agent Pet icon test notification failed: %@", error.localizedDescription) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { NSApp.terminate(nil) }
                }
            }
            Timer.scheduledTimer(withTimeInterval: 90, repeats: false) { _ in NSApp.terminate(nil) }
            return
        }
        store.onSnapshot = { [weak self] in self?.handleSnapshot($0) }
        if store.hasSnapshot { handleSnapshot(store.tasks) }
        let petSize = PetView.size
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let petFrame = NSRect(x: screen.maxX - petSize.width - 28,
                              y: screen.minY + 28,
                              width: petSize.width, height: petSize.height)
        petWindow = makePanel(frame: petFrame, shadow: false, takesKeyboard: false)
        petWindow.delegate = self
        let petView = EntryView(rootView: PetView(store: store, work: work, inbox: inbox, resolutions: resolutions,
                                                  look: look, entrance: entrance,
                                                  onPress: { [weak self] in self?.press(.pet) },
                                                  onPin: { [weak self] in self?.pin() },
                                                  onMenu: { [weak self] in self?.toggleLookPicker() }))
        connect(petView, to: .pet)
        petView.onDown = { [weak self] count in if count > 1 { self?.keepOpen() } }
        petView.onHover = { [weak self] _ in self?.pointerMoved() }
        petWindow.contentView = petView

        cardWindow = makePanel(frame: NSRect(origin: .zero, size: PetPlacement.cardSize), shadow: false, takesKeyboard: false)
        let cardView = EntryView(rootView: TaskCardEntry(store: store, work: work, inbox: inbox, resolutions: resolutions,
                                                         look: look, entrance: entrance,
                                                         onPress: { [weak self] in self?.press(.card) }))
        connect(cardView, to: .card)
        cardView.onHover = { [weak self] hovering in
            if hovering { self?.cardEntered() } else { self?.cardLeft() }
            self?.pointerMoved()
        }
        cardWindow.contentView = cardView

        previewWindow = makePanel(frame: .zero, shadow: false, takesKeyboard: false)
        previewWindow.ignoresMouseEvents = true

        dashboardWindow = makePanel(frame: NSRect(origin: .zero, size: DashboardView.size), shadow: false)
        let dashboardView = NSHostingView(rootView: DashboardView(
            store: store,
            work: work,
            inbox: inbox,
            resolutions: resolutions,
            thoughtStore: thoughtStore,
            library: library,
            route: route,
            look: look,
            onClose: { [weak self] in self?.hideDashboard() },
            onChangeLook: { [weak self] in self?.toggleLookPicker() },
            onQuit: { NSApp.terminate(nil) }
        ))
        dashboardWindow.contentView = dashboardView
        dashboardHover = HoverWatch(dashboardView) { [weak self] in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        for window in [petWindow, cardWindow, dashboardWindow] {
            window?.onInput = { [weak self] in self?.stay.touch() }
        }
        // Menus opened inside the panel. Only this app's own menus are reported here.
        menuWatch = [(NSMenu.didBeginTrackingNotification, 1), (NSMenu.didEndTrackingNotification, -1)].map { name, step in
            NotificationCenter.default.publisher(for: name).sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.openMenus = max(0, self.openMenus + step)
                }
            }
        }
        let picker = makePanel(frame: NSRect(origin: .zero, size: LookPicker.size), shadow: false)
        lookMenu = LookMenu(look: look, stay: stayPreference, panel: picker, onQuit: { NSApp.terminate(nil) })
        // The menu bar icon opens the picker too.
        pickerOpening = picker.observe(\.isVisible) { [weak self] picker, _ in
            MainActor.assumeIsolated {
                guard picker.isVisible else { return }
                self?.hidePreview()
                self?.makeWayForPicker()
            }
        }
        // Only a change of theme cancels a reaction. Reloading the current theme is harmless.
        themeChange = look.$theme.map(\.id).removeDuplicates().dropFirst().sink { [weak self] _ in
            self?.work.stopReaction()
            self?.suona?.stop()
        }
        // The pixel windows draw a hard shadow of their own.
        shadows = look.$theme.receive(on: DispatchQueue.main).sink { [weak self] theme in
            // The picker may be browsing another theme and owns its own shadow.
            self?.dashboardWindow?.hasShadow = theme.style != .pixel
            self?.dashboardWindow?.invalidateShadow()
        }
        placeCard()
        petWindow.orderFrontRegardless()
        cardWindow.orderFrontRegardless()
        startCollector()
        flushNotificationOpens()
    }

    private func playSuona() {
        if suona == nil, let url = Bundle.main.url(forResource: "suona", withExtension: "wav",
                                                  subdirectory: "skins/otto/family") {
            suona = NSSound(contentsOf: url, byReference: false)
        }
        guard let suona else { return }
        if suona.isPlaying { suona.stop() }
        suona.currentTime = 0
        suona.play()
    }

    private func handleSnapshot(_ tasks: [AgentTask]) {
        resolutions.reconcile(tasks.map(TaskResolutionObservation.init))
        let arrived = work.refresh(tasks: tasks).filter { event in
            event.conversation.map { !resolutions.isResolved(id: $0) } ?? true
        }
        let hasResult = arrived.contains(where: \.isResult)
        let plays = hasResult && look.theme.id == "otto" && look.pet.usesOwnArtwork
        for event in arrived {
            notifier.notify(event, work: work.items(of: event).first, conversation: conversation(event.conversation),
                            silent: plays && event.isResult)
        }
        // This runs last: handing over a notification can take a moment, and the three seconds start here.
        if hasResult && look.pet.usesOwnArtwork { work.react() }
        if plays { playSuona() }
        if work.hasEventSnapshot { flushNotificationOpens() }
    }

    private func conversation(_ id: String?) -> AgentTask? {
        id.flatMap { id in store.tasks.first { WorkLink.canonical($0.id) == WorkLink.canonical(id) } }
    }

    private func flushNotificationOpens() {
        guard dashboardWindow != nil, !pendingNotifications.isEmpty else { return }
        let pending = pendingNotifications
        pendingNotifications.removeAll()
        pending.forEach(open)
    }

    /// A result leads to its work, a request to the conversation that can answer it.
    private func open(_ target: NotificationTarget) {
        // The click or link that starts the app comes in before its windows are there.
        guard dashboardWindow != nil, target.event == nil || work.hasEventSnapshot else {
            pendingNotifications.append(target)
            return
        }
        if let key = target.event, work.isInternalEvent(key) { return }
        let event = work.events.first { $0.id == target.event }
        let item = target.work.flatMap(work.item) ?? event.flatMap { work.items(of: $0).first }
        let task = conversation(target.conversation)
        if let item, event?.isResult ?? (target.event != nil && task?.needsUser != true) {
            show(.card) { route.show(work: item.id) }
        } else {
            let destination = task?.destination ?? target.conversation.flatMap { id in
                work.items.lazy.flatMap(\.conversations).first { $0.id == id }?.destination
                    ?? library.conversations.first { $0.id == id }?.destination
            }
            if let destination, NSWorkspace.shared.open(destination) {
                if let task { inbox.markRead([task]) }
                if let event, event.isResult { work.markRead([event]) }
                return
            }
            if let item {
                show(.card) { route.show(work: item.id) }
            } else {
                show(.pet) { route.show(.attention) }
            }
        }
    }

    /// Notifications from before 0.10.18 open their conversation through an agentpet://task link.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard url.scheme == "agentpet",
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.host == "task", components.fragment == nil else { continue }
            let queryID = components.queryItems?.first(where: { $0.name == "taskID" })?.value
            let pathID = components.percentEncodedPath.hasPrefix("/")
                ? String(components.percentEncodedPath.dropFirst()).removingPercentEncoding : nil
            guard let taskID = queryID ?? pathID, !taskID.isEmpty else { continue }
            open(NotificationTarget(conversation: taskID))
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        isQuitting = true
        cardLeft()
        if let collectorProcess, collectorProcess.isRunning {
            collectorProcess.terminate()
        }
    }

    private func startCollector() {
        guard let collectorURL = Bundle.main.resourceURL?.appendingPathComponent("collector.py"),
              FileManager.default.fileExists(atPath: collectorURL.path) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [collectorURL.path, "--parent-pid", String(ProcessInfo.processInfo.processIdentifier)]
        // A collector left over from a previous launch may still hold the port for a moment.
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard let self, !self.isQuitting else { return }
                self.startCollector()
            }
        }
        do {
            try process.run()
            collectorProcess = process
        } catch {
            NSLog("Agent Pet collector could not start: %@", error.localizedDescription)
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard let moved = notification.object as? NSWindow, moved === petWindow else { return }
        if dragOrigin == nil { placeCard() }
        positionDashboard()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        guard petWindow != nil, cardWindow != nil else { return }
        hidePreview()
        placeCard()
        positionDashboard()
    }

    private func makePanel(frame: NSRect, shadow: Bool, takesKeyboard: Bool = true) -> FloatingPanel {
        let panel = FloatingPanel(contentRect: frame,
                                  styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        panel.takesKeyboard = takesKeyboard
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = shadow
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }

    private func toggleLookPicker() {
        dismissPreview()
        makeWayForPicker()
        lookMenu?.toggle(beside: petWindow.frame,
                         avoiding: [cardWindow.frame] + (dashboardWindow.isVisible ? [dashboardWindow.frame] : []))
    }

    /// Choosing a look or a time does not close a pinned panel, nor lose its page, search or draft.
    private func makeWayForPicker() {
        if !entrance.state.makeWayForPicker() { hideDashboard() }
    }

    // MARK: The pet and the card

    private func connect<Content: View>(_ view: EntryView<Content>, to entry: PetEntry) {
        view.onPress = { [weak self] in self?.click(entry, count: $0) }
        view.onDrag = { [weak self] in self?.drag(by: $0) }
        view.onDrop = { [weak self] in self?.drop() }
        view.onMenu = { [weak self] in self?.toggleLookPicker() }
    }

    private func click(_ entry: PetEntry, count: Int) {
        dismissPreview()
        keepOpen()
        switch entrance.state.click(entry, count: count) {
        case .opened: opened(from: entry)
        case .closed: hideDashboard()
        case .pinned: pinned()
        case .ignored: break
        case .closesUnlessDoubled:
            let timer = Timer(timeInterval: NSEvent.doubleClickInterval, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.hideDashboard() }
            }
            RunLoop.main.add(timer, forMode: .common)
            closing = timer
        }
    }

    /// Forgets a click that was about to close the panel.
    private func keepOpen() {
        closing?.invalidate()
        closing = nil
    }

    private func pin() {
        dismissPreview()
        entrance.state.pin()
        pinned()
    }

    /// An open panel keeps the page it shows.
    private func pinned() {
        if !dashboardWindow.isVisible { route.show(.running) }
        showDashboard()
    }

    /// For accessibility, where one press is one whole action.
    private func press(_ entry: PetEntry) {
        dismissPreview()
        entrance.state.press(entry)
        guard entrance.state.selected == entry else { hideDashboard(); return }
        opened(from: entry)
    }

    private func opened(from entry: PetEntry) {
        route.show(entry == .pet ? .running : .answers)
        showDashboard()
    }

    private func show(_ entry: PetEntry, at place: () -> Void) {
        dismissPreview()
        entrance.state.reveal(entry)
        place()
        showDashboard()
    }

    /// The card keeps its place beside the pet until the drag ends.
    private func drag(by distance: CGVector) {
        if dragOrigin == nil {
            dismissPreview()
            dragOrigin = (petWindow.frame.origin, cardWindow.frame.origin)
        }
        guard let origin = dragOrigin else { return }
        cardWindow.setFrameOrigin(NSPoint(x: origin.card.x + distance.dx, y: origin.card.y + distance.dy))
        petWindow.setFrameOrigin(NSPoint(x: origin.pet.x + distance.dx, y: origin.pet.y + distance.dy))
    }

    private func drop() {
        dragOrigin = nil
        placeCard()
        positionDashboard()
    }

    /// The visible part of the screen the pet stands on.
    private var visibleFrame: NSRect {
        let pet = petWindow.frame
        return NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: pet.midX, y: pet.midY)) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
    }

    private func placeCard() {
        let visible = visibleFrame
        cardSide = PetPlacement.cardSide(pet: petWindow.frame, visible: visible, current: cardSide)
        cardWindow.setFrameOrigin(PetPlacement.card(pet: petWindow.frame, side: cardSide, visible: visible).origin)
    }

    // MARK: The preview

    private func cardEntered() {
        guard dragOrigin == nil else { return }
        entrance.isCardHovered = true
        previewGate.enter(at: Date())
        previewTimer?.invalidate()
        let timer = Timer(timeInterval: PreviewGate.delay, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPreview() }
        }
        RunLoop.main.add(timer, forMode: .common)
        previewTimer = timer
    }

    private func cardLeft() {
        previewTimer?.invalidate()
        previewTimer = nil
        if entrance.isCardHovered { entrance.isCardHovered = false }
        dismissPreview()
    }

    /// Runs only while the pointer is on the card. An exit can go missing, for example with a change of space.
    private func checkPreview() {
        guard cardWindow.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) else { cardLeft(); return }
        let blocked = entrance.state.selected != nil || dragOrigin != nil || lookMenu?.isOpen == true
        if previewGate.isOpen(at: Date(), blocked: blocked) { showPreview() } else { hidePreview() }
    }

    private func showPreview() {
        let brief = TaskBrief(tasks: store.tasks, work: work, inbox: inbox, resolutions: resolutions)
        if shownPreview?.look != look.key || shownPreview?.brief != brief {
            shownPreview = (look.key, brief)
            let view = NSHostingView(rootView: TaskPreview(theme: look.panelTheme, brief: brief))
            let visible = visibleFrame, pet = petWindow.frame, card = cardWindow.frame
            let other: PetPlacement.Side = cardSide == .left ? .right : .left
            let frame = PetPlacement.window(size: view.fittingSize, anchor: card, avoiding: [pet],
                                            order: [cardSide, .above, other, .below], visible: visible)
            previewWindow.contentView = view
            previewWindow.setFrame(frame, display: true)
        }
        if !previewWindow.isVisible { previewWindow.orderFrontRegardless() }
    }

    private func hidePreview() {
        previewWindow?.orderOut(nil)
        shownPreview = nil
    }

    /// The pointer has to come back to the card before the preview shows again.
    private func dismissPreview() {
        previewGate.reset()
        hidePreview()
    }

    // MARK: The panel

    private func showDashboard() {
        guard dashboardWindow != nil else { return }
        keepOpen()
        if lookMenu?.isOpen == true { lookMenu?.close() }
        positionDashboard()
        if !dashboardWindow.isVisible {
            dashboardWindow.orderFrontRegardless()
        }
        watchStay()
    }

    /// Looks twice a second while the panel may close by itself. Entering and leaving are noticed at once.
    private func watchStay() {
        let visit = stay.open()
        stayTimer?.invalidate()
        stayTimer = nil
        guard !entrance.state.isPinned, stayPreference.limit.seconds != nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkStay(visit) }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        stayTimer = timer
        checkStay(visit)
    }

    private func pointerMoved() {
        // Coming back counts even when the pointer leaves again before the next look.
        if isPointerNear { stay.touch() } else { checkStay(stay.visit) }
    }

    private var isPointerNear: Bool {
        PetPlacement.isNear(NSEvent.mouseLocation, [petWindow.frame, cardWindow.frame, dashboardWindow.frame])
    }

    private func checkStay(_ visit: Int) {
        guard stay.isOpen else { return }
        let isHeld = dragOrigin != nil || closing != nil || openMenus > 0 || lookMenu?.isOpen == true
            || [petWindow, cardWindow, dashboardWindow].contains { $0?.holdsPointer == true }
            || TextInUse.isFound(in: dashboardWindow)
        if stay.check(visit, at: Date(), inside: isPointerNear, held: isHeld,
                      limit: entrance.state.isPinned ? nil : stayPreference.limit.seconds) { hideDashboard() }
    }

    private func hideDashboard() {
        keepOpen()
        stay.close()
        stayTimer?.invalidate()
        stayTimer = nil
        entrance.state.close()
        guard dashboardWindow?.isVisible == true else { return }
        dashboardWindow.orderOut(nil)
        // The next visit starts on the conversations again.
        route.show(.running)
    }

    private func positionDashboard() {
        guard petWindow != nil, cardWindow != nil, dashboardWindow != nil else { return }
        let origin = PetPlacement.window(size: dashboardWindow.frame.size, anchor: petWindow.frame,
                                         avoiding: [cardWindow.frame], order: [.right, .left, .above, .below],
                                         visible: visibleFrame).origin
        let current = dashboardWindow.frame.origin
        if abs(current.x - origin.x) > 0.5 || abs(current.y - origin.y) > 0.5 {
            dashboardWindow.setFrameOrigin(origin)
        }
    }
}

@main
private struct AgentPetApp {
    static func main() {
        if ProcessInfo.processInfo.arguments.contains("--claude-desktop-diagnostic") {
            switch ClaudeDesktopAX.scan() {
            case .unavailable(let reason):
                print("Claude desktop scan: \(reason)")
            case .observed(let conversations):
                let running = conversations.filter { $0.status == "working" }.count
                let linked = conversations.filter { $0.url != nil }.count
                print("Claude desktop scan: \(conversations.count) chats, \(running) running, \(linked) linked")
            }
            return
        }
        if ProcessInfo.processInfo.arguments.contains("--authorization") {
            // Says whether macOS lets the app notify, without asking for it.
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                let names: [UNAuthorizationStatus: String] = [.notDetermined: "not asked yet", .denied: "denied", .authorized: "allowed", .provisional: "provisional"]
                print(names[settings.authorizationStatus] ?? "unknown")
                exit(0)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(5))
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = PetAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
