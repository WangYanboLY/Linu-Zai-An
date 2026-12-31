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
    let onPlay: () -> Void

    var body: some View {
        let overview = Overview(tasks: store.tasks, work: work, inbox: inbox, resolutions: resolutions)
        let isSelected = entrance.state.selected == .pet
        CheeringPet(cheers: entrance.state.cheers, delights: entrance.state.delights,
                    isCheering: entrance.state.isCheering, theme: look.theme) { height in
            if look.pet.usesOwnArtwork {
                ZStack(alignment: .topLeading) {
                    Color.clear
                    playful(PetPose(), overview.taskIcon)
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
        .overlay(alignment:.topLeading) {
            if let charm = entrance.reply?.charm, entrance.trick?.pursuit == nil {
                TimelineView(.animation(minimumInterval:1.0/25)) { _ in
                    PetCharm(kind:charm, elapsed:ProcessInfo.processInfo.systemUptime - entrance.saidAt,
                             pixel:look.theme.style == .pixel)
                }.allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("狸奴，" + Lane.allCases.map { "\($0.badgeTitle) \(overview.badgeCount($0))" }.joined(separator: "，"))
        .accessibilityValue(entrance.state.isPinned ? "已展开，已固定" : (isSelected ? "已展开" : "已收起"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onPress)
        .accessibilityAction(named: "展开并固定", onPin)
        .accessibilityAction(named: "动作菜单", onMenu)
        .accessibilityAction(named: "陪狸奴玩", onPlay)
    }

    @ViewBuilder
    private func playful(_ pose: PetPose, _ status: TaskIcon) -> some View {
        let isPixel = look.theme.style == .pixel
        if entrance.trick?.pursuit != nil {
            Color.clear.frame(width:120,height:90)
        } else if let trick = entrance.trick {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
                let frame = trick.sample(ProcessInfo.processInfo.systemUptime, pixel: isPixel)
                let changed = playingPose(pose, frame)
                picture(changed, status)
                    .rotationEffect(.degrees(frame.lean), anchor: .bottom)
                    .offset(x: frame.dx, y: -frame.rise)
                    .overlay(alignment: .topTrailing) {
                        if frame.heart > 0 && frame.heart < 1 {
                            affection(frame.heart, pixel: isPixel)
                        } else if frame.rest {
                            PetDream(frame: frame.dream, theme: look.theme)
                                .offset(x: isPixel ? -7 : -17, y: 7)
                        }
                    }
            }
        } else { picture(pose, status) }
    }

    private func playingPose(_ pose: PetPose, _ frame: PetTrick.Frame) -> PetPose {
        var next = pose
        next.asleep = frame.rest; next.happy = frame.smile; next.gesture = 0
        next.bent = frame.bend || (frame.rise < 1 && frame.smile)
        next.eyesClosed = frame.rest
        return next
    }

    @ViewBuilder
    private func picture(_ pose: PetPose, _ status: TaskIcon) -> some View {
        if look.theme.style == .pixel {
            PetFigure(pet: look.pet, pose: pose)
        } else if look.pet.usesOwnArtwork {
            PetFigure(pet: look.pet, scale: 1.14, status: status, animate: true)
        } else {
            PetFigure(pet: look.pet, scale: 1.14, pose: pose).stickerEdge()
        }
    }

    private func affection(_ t: Double, pixel: Bool) -> some View {
        let color = look.panelTheme.id == "otto" ? Color.black : Color(hex: 0xCC6670)
        return Group {
            if pixel {
                Canvas { context, _ in
                    for (y, row) in ["0110110","1111111","1111111","0111110","0011100","0001000"].enumerated() {
                        for (x, value) in row.enumerated() where value == "1" {
                            context.fill(Path(CGRect(x:x*2,y:y*2,width:2,height:2)), with: .color(color), style: FillStyle(antialiased: false))
                        }
                    }
                }
            } else {
                Image(systemName:"heart.fill").font(.system(size: 14)).foregroundStyle(color)
                    .shadow(color: .white, radius: 1)
            }
        }
        .frame(width: 14,height: 14)
        .offset(x: pixel ? -6 : -19, y: 17 - (t*12).rounded())
        .opacity(min(1, min(t*5, (1-t)*4)))
        .allowsHitTesting(false)
    }

    private func badges(_ overview: Overview) -> some View {
        let strip = DesktopCounts(theme: look.panelTheme, count: { overview.badgeCount($0) })
        return strip.position(x: strip.centre, y: 18).opacity(entrance.reply == nil ? 1:0)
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
            if !isPixel && entrance.trick?.pursuit == nil {
                Ellipse()
                    .fill(Color.black.opacity(max(0.07, 0.17 - Double(rise) / 210)))
                    .frame(width: 74 - rise * 1.5, height: 7)
                    .blur(radius: 1.5)
                    .offset(x: 17 + rise * 0.75, y: 114)
            }
            if isPixel {
                playful(pose, overview.taskIcon).offset(x: -1, y: 32.5 - rise)
            } else {
                playful(pose, overview.taskIcon).offset(x: -9.5, y: 20.6 - rise)
            }
            badges(overview)
                .offset(y: counterY)
            if pose.asleep && entrance.trick == nil {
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
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @AppStorage("assistant.motion") private var motionEnabled = true
    private var reduceMotion: Bool { systemReduceMotion || !motionEnabled }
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
                motion.needsAttention = overview.count(.attention) > 0
            }
            .onChange(of: overview.count(.attention)) { motion.needsAttention = $0 > 0 }
            .onChange(of: overview.count(.running)) { motion.isWorking = $0 > 0 }
            .onChange(of: waiting) { count in
                if count > calls { motion.hop(times: 2) }
                calls = count
            }
            .onChange(of: key) { _ in motion.hop() }
    }
}

private final class FloatingPanel: NSPanel, CatInputHost {
    weak var catInput: CatInputAnchor?
    // When the dashboard is closed, AppKit restoration and implicit ordering
    // must not bring it back. The pet and the hover preview are independent.
    var requiresExplicitOpen = false
    private var revealing = false
    func revealDashboard() {
        revealing = true
        defer { revealing = false }
        super.orderFrontRegardless()
    }
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if requiresExplicitOpen && !revealing && !isVisible && place != .out { return }
        super.order(place, relativeTo: otherWin)
    }
    override func orderFrontRegardless() {
        guard !requiresExplicitOpen || revealing || isVisible else { return }
        super.orderFrontRegardless()
    }

    /// The pet, the card and the preview never take the keyboard away from another app.
    var takesKeyboard = true
    override var canBecomeKey: Bool { takesKeyboard }
    override var canBecomeMain: Bool { false }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        PetTextEditing.paste(event, in: self) || super.performKeyEquivalent(with: event)
    }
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
        if catInput?.handle(event) == true { return }
        super.sendEvent(event)
    }
}

@MainActor
private final class PetAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store = TaskStore()
    private let work = WorkStore()
    private let inbox = AnswerInbox()
    private let resolutions = ManualResolutionStore()
    private let library = ConversationLibrary()
    private let notifier = LocalNotifier()
    private var gentle = GentleReminder()
    private var nextDue = Date.distantPast
    private var assistantNotices = AssistantNoticeQueue()
    private let goalEditor = GoalEditor()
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
    private var expandedTopics = Set<String>()
    private var lastInside = Date.distantPast
    private var shownPreview: (look: String, brief: TaskBrief)?
    private var collectorProcess: Process?
    private var isQuitting = false
    private var shadows: AnyCancellable?
    private var themeChange: AnyCancellable?
    private var suona: NSSound?
    private var pendingOpen: (target: NotificationTarget, until: TimeInterval)?

    func applicationWillFinishLaunching(_ notification: Notification) {
        notifier.prepare(onOpen: { [weak self] target in self?.open(target) })
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.arguments.contains("--notification-icon-test") {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, authorizationError in
                if let authorizationError {
                    NSLog("狸奴 icon test authorization failed: %@", authorizationError.localizedDescription)
                }
                guard granted else { return }
                let content = UNMutableNotificationContent()
                content.title = "狸奴 图标测试"
                content.body = "请查看这条提醒左侧的应用图标。"
                let request = UNNotificationRequest(
                    identifier: "agent-pet.icon-test.\(UUID().uuidString)",
                    content: content,
                    trigger: nil
                )
                UNUserNotificationCenter.current().add(request) { error in
                    if let error { NSLog("狸奴 icon test notification failed: %@", error.localizedDescription) }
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
                                                  onMenu: { [weak self] in self?.showActions() },
                                                  onPlay: { [weak self] in self?.play() }))
        connect(petView, to: .pet)
        petView.onDown = { [weak self] count in if count > 1 { self?.keepOpen() } }
        petView.onHover = { [weak self] _ in self?.pointerMoved() }
        route.onSurprise = { [weak self] idea in
            self?.answer(idea.question, kind: idea.response.motion, idea: idea) == true
        }
        route.onPlay = { [weak self] kind, text in
            self?.answer(text,kind:kind) == true
        }
        petWindow.acceptsMouseMovedEvents = true
        petView.onStroke = { [weak self] in self?.play(.nuzzle, personal: true) }
        petWindow.contentView = petView

        cardWindow = makePanel(frame: NSRect(origin: .zero, size: PetPlacement.cardSize), shadow: false, takesKeyboard: false)
        let cardView = EntryView(rootView: TaskCardEntry(store: store, work: work, inbox: inbox, resolutions: resolutions,
                                                         look: look, entrance: entrance,
                                                         onPress: { [weak self] in self?.press(.card) },
                                                         onPlay: { [weak self] in self?.play() }))
        connect(cardView, to: .card)
        cardView.onHover = { [weak self] hovering in
            if hovering { self?.cardEntered() } else { self?.cardLeft() }
            self?.pointerMoved()
        }
        cardWindow.contentView = cardView

        previewWindow = makePanel(frame: .zero, shadow: false, takesKeyboard: false)
        previewWindow.ignoresMouseEvents = false

        dashboardWindow = makePanel(frame: NSRect(origin: .zero, size: DashboardView.size), shadow: false)
        dashboardWindow.requiresExplicitOpen = true
        dashboardWindow.isRestorable = false
        dashboardWindow.isExcludedFromWindowsMenu = true
        dashboardWindow.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(leftSpace),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        let dashboardView = NSHostingView(rootView: DashboardView(
            store: store,
            work: work,
            inbox: inbox,
            resolutions: resolutions,
            library: library,
            route: route,
            look: look,
            onClose: { [weak self] in self?.hideDashboard() },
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
        // Only the menu bar icon opens the picker.
        pickerOpening = picker.observe(\.isVisible) { [weak self] picker, _ in
            MainActor.assumeIsolated {
                guard picker.isVisible else { return }
                self?.stopPlay()
                self?.hidePreview()
                self?.makeWayForPicker()
            }
        }
        // Only a change of theme cancels a reaction. Reloading the current theme is harmless.
        themeChange = look.$theme.map(\.id).removeDuplicates().dropFirst().sink { [weak self] _ in
            self?.stopPlay()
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
        let cpuEnabled = UserDefaults.standard.object(forKey:"assistant.cpuBreathing") as? Bool ?? true
        PetMotion.machine.update(at:ProcessInfo.processInfo.systemUptime, enabled:cpuEnabled)
        lookMenu?.showCPU(PetMotion.machine.percent)
        resolutions.reconcile(tasks.map(TaskResolutionObservation.init))
        let hidden = Set(tasks.filter { !$0.forReader }.map { WorkLink.canonical($0.id) })
        let arrived = work.refresh(tasks: tasks).filter { event in
            guard !event.onlyInternal(hidden) else { return false }
            return event.conversation.map { !resolutions.isResolved(id: $0) } ?? true
        }
        goalEditor.update(work, soul: PetSoulWindow.store)
        let notifications = UserDefaults.standard.object(forKey: "assistant.notifications") as? Bool ?? true
        let urgent = assistantNotices.receive(arrived)
        let digest = assistantNotices.digest(unread: Set(work.pending.filter { !$0.onlyInternal(hidden) }.map(\.id)), now: Date())
        let hasResult = !digest.isEmpty
        let plays = hasResult && notifications && look.theme.id == "otto" && look.pet.usesOwnArtwork
        if notifications {
            for event in urgent {
                notifier.notify(event, work: work.items(of: event).first, conversation: conversation(event.conversation))
            }
            if digest.count == 1, let event = digest.first {
                notifier.notify(event, work: work.items(of: event).first, conversation: conversation(event.conversation), silent: plays)
            } else if digest.count > 1 {
                let names = digest.compactMap { work.items(of: $0).first.map(WorkTopic.caption) }
                notifier.assistantNotice(title: "有 \(digest.count) 份成果待看", body: names.prefix(2).joined(separator: "、"),
                                         target: NotificationTarget(work: "assistant:results"))
            }
            let local = AssistantLocal.shared
            let now = Date(), due = local.due(now: Date())
            if let first = due.first, now >= nextDue {
                let ids = Set(due.map(\.id))
                nextDue = now.addingTimeInterval(600)
                notifier.assistantNotice(title: due.count == 1 ? "待办提醒" : "\(due.count) 项待办到时",
                    body: first.title, target: NotificationTarget(work: "assistant:due")) { [weak self] ok in
                        if ok { local.markNotified(ids); self?.nextDue = .distantPast }
                    }
            } else if due.isEmpty && digest.isEmpty && urgent.isEmpty {
                considerReminder(tasks, now: now)
            }
        }
        // This runs last: handing over a notification can take a moment, and the three seconds start here.
        if hasResult && look.pet.usesOwnArtwork { work.react() }
        if plays { playSuona() }
        if !urgent.isEmpty || hasResult { stopPlay() }
        else if !playAllowed && entrance.trick?.still == false { stopPlay() }
        else if Date() >= nextPlay {
            occasionalPlay(Overview(tasks: tasks, work: work, inbox: inbox, resolutions: resolutions))
        }
        if work.hasEventSnapshot { flushNotificationOpens() }
    }

    private var reviewingReminders = false

    private var quietForReminder: Bool {
        !isQuitting && petWindow?.isVisible == true && dashboardWindow?.isVisible != true &&
        !PetSoulWindow.store.sending && !NSApp.isActive && entrance.reply == nil &&
        entrance.trick == nil && !entrance.isCardHovered && dragOrigin == nil &&
        openMenus == 0 && lookMenu?.isOpen != true && NSEvent.pressedMouseButtons == 0
    }

    private var reminderIdle: TimeInterval {
        [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .mouseMoved, .scrollWheel, .leftMouseDragged]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
    }

    private func reminderCandidates(_ tasks: [AgentTask], now: Date) -> [GentleReminder.Candidate] {
        let local = AssistantLocal.shared
        let requests = local.followups(work.pending, now: now)
        var items: [GentleReminder.Candidate] = []
        var seen = Set<String>()
        for task in tasks where task.forReader && task.familiar == true && task.lane != .running &&
                !resolutions.isResolved(id: task.id) && task.destination != nil {
            let event: WorkEvent
            let linked: [WorkItem]
            if task.needsUser {
                guard let request = requests.first(where: { $0.concerns(task.id) }) else { continue }
                event = request
                linked = work.items(of: request)
            } else if let answer = task.recentAnswer, answer.answerEvidence == "unread", !inbox.isRead(answer) {
                event = WorkEvent(id: "gentle:" + task.id + ":" + answer.revision, kind: "unread", reason: "",
                                  at: answer.updatedAt, works: [], conversation: task.id)
                guard !local.followups([event], now: now).isEmpty else { continue }
                linked = work.items(of: task.id)
            } else { continue }
            let open = linked.filter { $0.state != .done && $0.state != .stopped && !work.goals.closed.contains($0.id) }
            guard linked.isEmpty || !open.isEmpty else { continue }
            // Never describe a multi-goal conversation as a specific task without a unique link.
            let key = linked.count == 1 ? open.first?.id : nil
            let summary = key.flatMap { work.goals.summaries[$0] }
            let shortName = key.flatMap { work.wording[$0]?.title } ?? summary?.title
            let title = shortName.flatMap { (1...9).contains($0.count) && GoalEditor.clean($0) ? $0 : nil }
            guard let label = title ?? task.seat, (1...9).contains(label.count), GoalEditor.clean(label),
                  seen.insert(event.id).inserted else { continue }
            items.append(.init(event: event, conversation: task.id, label: label,
                               isPerson: title == nil, summary: summary))
        }
        return items
    }

    private func considerReminder(_ tasks: [AgentTask], now: Date) {
        let defaults = UserDefaults.standard, soul = PetSoulWindow.store
        guard now >= gentle.next, !reviewingReminders, soul.allowsReminders, quietForReminder,
              gentle.check(now: now, last: defaults.object(forKey: "assistant.lastGentle") as? Date, idle: reminderIdle),
              GentleReminder.canReview(now: now, lastAttempt: defaults.object(forKey: "linu.lastGentleReview") as? Date)
        else { return }
        let candidates = reminderCandidates(tasks, now: now)
        guard !candidates.isEmpty else { return }
        // A mix of requests and missed replies. Do not let a busy list permanently
        // exclude older candidates, and never let the model supply a destination.
        let shuffled = candidates.shuffled()
        let requests = shuffled.filter { $0.event.kind != "unread" }
        let unread = shuffled.filter { $0.event.kind == "unread" }
        let batch = Array((Array(requests.prefix(4)) + unread + Array(requests.dropFirst(4))).prefix(6))
        let serial = replySerial
        reviewingReminders = true
        Task { @MainActor [weak self] in
            defer { self?.reviewingReminders = false }
            guard let pick = await soul.reviewReminders(batch, now: now), let self else { return }
            let showAt = Date(), local = AssistantLocal.shared
            guard self.replySerial == serial, self.quietForReminder, soul.allowsReminders,
                  local.due(now: showAt).isEmpty,
                  GentleReminder.eligible(now: showAt, last: defaults.object(forKey: "assistant.lastGentle") as? Date,
                                          idle: self.reminderIdle, hour: Calendar.current.component(.hour, from: showAt)),
                  self.reminderCandidates(self.store.tasks, now: showAt).contains(pick.candidate) else { return }
            let id = pick.candidate.conversation
            self.showReply(PetSaying(text: pick.text, motion: nil, charm: nil)) { [weak self] in
                guard let self, self.replySerial == serial else { return }
                self.clearReply()
                guard self.conversation(id)?.forReader == true else { return }
                self.open(NotificationTarget(conversation: id))
            }
            local.markFollowed([pick.candidate.event])
            defaults.set(showAt, forKey: "assistant.lastGentle")
        }
    }

    private func conversation(_ id: String?) -> AgentTask? {
        id.flatMap { id in store.tasks.first { WorkLink.canonical($0.id) == WorkLink.canonical(id) } }
    }

    private func flushNotificationOpens() {
        guard let pending = pendingOpen else { return }
        guard ProcessInfo.processInfo.systemUptime <= pending.until else { pendingOpen = nil; return }
        guard dashboardWindow != nil, pending.target.event == nil || work.hasEventSnapshot else { return }
        pendingOpen = nil
        open(pending.target)
    }

    /// A result leads to its work, a request to the conversation that can answer it.
    private func open(_ target: NotificationTarget) {
        pendingOpen = nil
        // The click or link that starts the app comes in before its windows are there.
        guard dashboardWindow != nil, target.event == nil || work.hasEventSnapshot else {
            pendingOpen = (target, ProcessInfo.processInfo.systemUptime + 4)
            return
        }
        if let key = target.work, ["assistant:overview","assistant:results","assistant:due"].contains(key) {
            show(.card) { route.showAssistant(key == "assistant:due" ? .risk : (key == "assistant:results" ? .results : nil)) }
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
        stopPlay()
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
            NSLog("狸奴 collector could not start: %@", error.localizedDescription)
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard let moved = notification.object as? NSWindow, moved === petWindow else { return }
        stopPlay()
        if dragOrigin == nil { placeCard() }
        positionDashboard()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        guard petWindow != nil, cardWindow != nil else { return }
        stopPlay()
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

    private func showActions() {
        guard !isQuitting, dragOrigin == nil, petWindow.isVisible else { return }
        lookMenu?.close()
        dismissPreview()
        stopPlay()
        let identity = look.key
        let menu = PetActionItem.menu(theme: look.theme.id, pet: look.pet.id, motion: playAllowed) { [weak self] kind in
            guard let self, self.look.key == identity else { return }
            self.stopPlay()
            self.play(kind, fromMenu: true)
        }
        let point = NSApp.currentEvent.map { event in
            if event.type == .rightMouseDown || event.type == .leftMouseDown { return NSEvent.mouseLocation }
            return NSPoint(x: petWindow.frame.midX, y: petWindow.frame.midY)
        } ?? NSPoint(x: petWindow.frame.midX, y: petWindow.frame.midY)
        menu.popUp(positioning: nil, at: point, in: nil)
    }

    /// Choosing a look or a time does not close a pinned panel, nor lose its page, search or draft.
    private func makeWayForPicker() {
        if !entrance.state.makeWayForPicker() { hideDashboard() }
    }

    private var speechPanel: FloatingPanel?
    private var replyTimer: Task<Void,Never>?
    private var replyRequest: Task<Void,Never>?
    private var replySerial = 0

    private func answer(_ words:String,kind:PetTrick.Kind?, idea: CatIdea? = nil) -> Bool {
        guard !isQuitting, petWindow.isVisible, dragOrigin == nil else { return false }
        stopPlay()
        var saying = idea?.response ?? PetSaying.make(words,motion:kind,pet:look.key)
        if playAllowed { play(saying.motion) }
        else { saying = PetSaying(text:saying.text,motion:saying.motion,charm:nil,privateJoke:saying.privateJoke) }
        let serial=replySerial
        let soul = PetSoulWindow.store
        if !saying.privateJoke && soul.allowsPetReplies {
            showReply(PetSaying(text:"…",motion:kind,charm:saying.charm),fallback:saying.text)
            replyRequest = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds:410_000_000)
                guard !Task.isCancelled else { return }
                let line = await soul.shortReply(to:words)
                guard let self, self.replySerial==serial, !Task.isCancelled else { return }
                self.showReply(PetSaying(text:line ?? saying.text,motion:saying.motion,charm:nil))
            }
        } else { showReply(saying) }
        return true
    }

    private func showReply(_ saying:PetSaying, fallback:String? = nil, onOpen: (() -> Void)? = nil) {
        let frame=petWindow.frame, visible=visibleFrame
        let side = look.theme.style == .pixel ? 54.0 : 60.0
        let cx = frame.minX+side
        var lo=visible.minX, hi=visible.maxX
        if dashboardWindow.isVisible {
            let page=dashboardWindow.frame
            if page.maxX <= frame.minX { lo=max(lo,page.maxX+3) }
            if page.minX >= frame.maxX { hi=min(hi,page.minX-3) }
        }
        let width = min(212,hi-lo)
        let left = max(lo,min(hi-width,cx-width/2))
        let y = min(visible.maxY-76,frame.minY+(look.theme.style == .pixel ? 98:110))
        let rect=CGRect(x:left.rounded(),y:y.rounded(),width:width,height:76)
        let pop = speechPanel ?? makePanel(frame:rect,shadow:false,takesKeyboard:false)
        pop.ignoresMouseEvents = onOpen == nil
        pop.isExcludedFromWindowsMenu=true
        let speech = PetSpeech(text: saying.text, theme: look.panelTheme, animated: playAllowed)
        if let onOpen {
            // Only the bubble is clickable. Keep the normal reply and the rest
            // of the desktop click-through, including the space over the pet.
            let view = NSHostingView(rootView: Button(action: onOpen) {
                speech.contentShape(Rectangle())
            }.buttonStyle(.plain).frame(maxWidth: width - 16).padding(3))
            let size = view.fittingSize
            let w = min(width, ceil(size.width)), h = min(rect.height, ceil(size.height))
            pop.setFrame(CGRect(x: (rect.midX - w / 2).rounded(), y: rect.minY + 3, width: w, height: h),display:false)
            pop.contentView = view
        } else {
            pop.setFrame(rect,display:false)
            pop.contentView=NSHostingView(rootView:
                speech.padding(.horizontal,8).padding(.bottom,6)
                    .frame(width:rect.width,height:rect.height,alignment:.bottom))
        }
        entrance.saidAt=ProcessInfo.processInfo.systemUptime
        entrance.reply=saying
        speechPanel=pop
        pop.orderFrontRegardless()
        replyTimer?.cancel()
        let seconds=max(onOpen == nil ? 3.6 : 10.0,Double(saying.text.count)*0.24+1.3,entrance.trick?.duration ?? 0)
        replyTimer=Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds:UInt64(seconds*1e9))
            guard !Task.isCancelled else { return }
            if let fallback, let self {
                self.replyRequest?.cancel()
                self.showReply(PetSaying(text:fallback,motion:nil,charm:nil))
            } else { self?.clearReply() }
        }
    }
    private func clearReply() {
        replySerial += 1
        replyRequest?.cancel(); replyRequest=nil
        replyTimer?.cancel(); replyTimer=nil
        speechPanel?.orderOut(nil); speechPanel?.contentView=nil; speechPanel=nil
        if entrance.reply != nil { entrance.reply=nil }
    }

    // The two hit targets stay put. The transparent stage carries the moving actors.
    private var toyPanel: FloatingPanel?
    private var previousTrick: PetTrick.Kind?
    private var playEnd: Task<Void, Never>?
    private var nextPlay = Date().addingTimeInterval(84)
    private var playAllowed: Bool {
        (UserDefaults.standard.object(forKey: "assistant.motion") as? Bool ?? true) &&
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    private func play(_ kind: PetTrick.Kind? = nil, fromMenu: Bool = false, personal: Bool = false) {
        let still = !playAllowed
        guard !still || (fromMenu && (kind == .nuzzle || kind == .snooze)), entrance.trick == nil, dragOrigin == nil, !isQuitting,
              petWindow.isVisible, cardWindow.isVisible, lookMenu?.isOpen != true else { return }
        let choices = PetTrick.toys.filter { $0 != previousTrick }
        let chosen = kind ?? choices.randomElement() ?? .tap
        if fromMenu || personal { route.remember(.play(chosen, pet: look.key)) }
        var trick = PetTrick(kind: chosen, start: ProcessInfo.processInfo.systemUptime, onLeft: cardSide == .left, still: still)
        if trick.hasToy {
            previousTrick = chosen
            cardLeftForPlay()
            trick.pursuit = ToyRun.plan(key:look.key, kind:chosen, pet:petWindow.frame,
                                       card:cardWindow.frame, visible:visibleFrame,
                                       obstacle:dashboardWindow.isVisible ? dashboardWindow.frame : nil)
            var box = petWindow.frame.union(cardWindow.frame).insetBy(dx: -8, dy: -8)
            if let run = trick.pursuit {
                let atTurn = petWindow.frame.offsetBy(dx:run.turn - run.sign*38,dy:0)
                box = box.union(atTurn.insetBy(dx:-52,dy:-5)).intersection(visibleFrame)
            }
            let center = CGPoint(x: cardWindow.frame.midX - box.minX, y: box.maxY - cardWindow.frame.midY)
            let panel = makePanel(frame: box, shadow: false, takesKeyboard: false)
            panel.ignoresMouseEvents = true
            panel.isExcludedFromWindowsMenu = true
            let ground = CGPoint(x:center.x - (trick.pursuit?.distance ?? 0),
                                 y:box.maxY - petWindow.frame.minY - 8.5)
            let scene = ToyOverlay(store:store, work:work, inbox:inbox, resolutions:resolutions,
                                   trick:trick, theme:look.panelTheme, pet:look.pet,
                                   ground:ground, home:center)
            panel.contentView = NSHostingView(rootView:scene.frame(width:box.width,height:box.height))
            toyPanel = panel
            panel.orderFrontRegardless()
        }
        entrance.trick = trick
        nextPlay = Date().addingTimeInterval(.random(in: 150...330))
        playEnd = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(trick.duration * 1e9))
            guard !Task.isCancelled, self?.entrance.trick == trick else { return }
            self?.stopPlay(keepReply:true)
        }
    }
    private func cardLeftForPlay() {
        previewTimer?.invalidate()
        previewTimer = nil
        entrance.isCardHovered = false
        dismissPreview()
    }
    private func stopPlay(keepReply:Bool = false) {
        if !keepReply { clearReply() }
        playEnd?.cancel(); playEnd = nil
        toyPanel?.orderOut(nil); toyPanel?.contentView = nil; toyPanel = nil
        if entrance.trick != nil { entrance.trick = nil }
    }
    private func occasionalPlay(_ overview: Overview) {
        guard entrance.reply == nil, Date() >= nextPlay, playAllowed, !NSApp.isActive, !dashboardWindow.isVisible,
              entrance.trick == nil, !entrance.isCardHovered, dragOrigin == nil, openMenus == 0,
              overview.count(.attention) == 0, !overview.showingNewAnswer,
              NSEvent.pressedMouseButtons == 0 else { return }
        let idle = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .mouseMoved, .scrollWheel]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
        guard (32...155).contains(idle) else { return }
        play()
    }

    // MARK: The pet and the card

    private func connect<Content: View>(_ view: EntryView<Content>, to entry: PetEntry) {
        view.onPlay = { [weak self] in self?.play(personal: true) }
        view.onPress = { [weak self] in self?.click(entry, count: $0) }
        view.onDrag = { [weak self] in self?.drag(by: $0) }
        view.onDrop = { [weak self] in self?.drop() }
        view.onMenu = { [weak self] in self?.showActions() }
    }

    private func click(_ entry: PetEntry, count: Int) {
        stopPlay()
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
        route.interacted()
        route.visit(.pet, tasks: store.tasks, work: work, soul: PetSoulWindow.store)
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
        route.interacted()
        route.visit(entry, tasks: store.tasks, work: work, soul: PetSoulWindow.store)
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
            stopPlay()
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
        guard dragOrigin == nil, entrance.trick?.hasToy != true else { return }
        entrance.isCardHovered = true
        lastInside = Date()
        previewGate.enter(at: Date())
        previewTimer?.invalidate()
        let timer = Timer(timeInterval: PreviewGate.delay, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPreview() }
        }
        RunLoop.main.add(timer, forMode: .common)
        previewTimer = timer
    }

    private func cardLeft() {
        // Give the pointer a short crossing from the toy to the floating stack.
        if previewWindow.isVisible && Date().timeIntervalSince(lastInside) < 0.56 { return }
        previewTimer?.invalidate()
        previewTimer = nil
        if entrance.isCardHovered { entrance.isCardHovered = false }
        dismissPreview()
    }

    /// Runs only while the pointer is on the card. An exit can go missing, for example with a change of space.
    private func checkPreview() {
        let pointer = NSEvent.mouseLocation
        if cardWindow.frame.insetBy(dx: -3, dy: -3).contains(pointer) ||
            (previewWindow.isVisible && previewWindow.frame.insetBy(dx: -5, dy: -5).contains(pointer)) {
            lastInside = Date()
        } else { cardLeft(); return }
        let blocked = entrance.state.selected != nil || dragOrigin != nil || lookMenu?.isOpen == true
        if previewGate.isOpen(at: Date(), blocked: blocked) { showPreview() } else { hidePreview() }
    }

    private func showPreview() {
        let brief = TaskBrief(tasks: store.tasks, work: work, inbox: inbox, resolutions: resolutions)
        if shownPreview?.look != look.key || shownPreview?.brief != brief {
            shownPreview = (look.key, brief)
            let view = NSHostingView(rootView: TaskPreview(theme: look.panelTheme, brief: brief, expanded: expandedTopics,
                toggle: { [weak self] id in
                    DispatchQueue.main.async {
                        guard let self, self.previewWindow.isVisible else { return }
                        if self.expandedTopics.remove(id) == nil { self.expandedTopics.insert(id) }
                        self.shownPreview = nil
                        self.lastInside = Date()
                        self.showPreview()
                    }
                }, select: { [weak self] id in
                    self?.show(.card) { self?.route.show(work: id) }
                }))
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
        expandedTopics.removeAll()
        shownPreview = nil
    }

    /// The pointer has to come back to the card before the preview shows again.
    private func dismissPreview() {
        previewGate.reset()
        hidePreview()
    }

    // MARK: The panel

    @objc private func leftSpace(_ notification: Notification) {
        pendingOpen = nil
        if dashboardWindow?.isVisible == true && !dashboardWindow.isOnActiveSpace { hideDashboard() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { false }

    private func showDashboard() {
        pendingOpen = nil
        stopPlay()
        guard dashboardWindow != nil else { return }
        keepOpen()
        if lookMenu?.isOpen == true { lookMenu?.close() }
        positionDashboard()
        if !dashboardWindow.isVisible {
            TokenTrackerStore.shared.setPanelVisible(true)
            dashboardWindow.revealDashboard()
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
        route.leave()
        pendingOpen = nil
        keepOpen()
        stay.close()
        stayTimer?.invalidate()
        stayTimer = nil
        entrance.state.close()
        guard dashboardWindow?.isVisible == true else { return }
        route.dismissMorning()
        TokenTrackerStore.shared.setPanelVisible(false)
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
