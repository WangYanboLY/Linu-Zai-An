import AppKit
import SwiftUI

// Synthetic data in a temporary folder and a window that is never shown. Run from the project root in zsh.
// swiftc -parse-as-library native/{AnswerInbox,Claude*,Dashboard,DeskArt,Dispatch*,L*,Manual*,P*,SkinLibrary,SoulCore,TaskAssistant,TaskStore,ThoughtStore,TokenTracker,Work*,test_pet_interaction}.swift -o /tmp/test_pet_interaction && /tmp/test_pet_interaction
@main
@MainActor
struct PetInteractionTests {
    static func main() {
        machineBreath()
        play()
        entrance()
        clicks()
        counting()
        staying()
        preference()
        stayLabels()
        textInUse()
        picker()
        pickerVisibility()
        presses()
        preview()
        bounce()
        placement()
        brief()
        events()
        print("Pet interaction tests passed")
    }

    static func machineBreath() {
        typealias Tick = MachineBreath.Sample
        var cpu = MachineBreath()
        cpu.update(at:0,enabled:true) { Tick(user:0,system:0,idle:0,nice:0) }
        precondition(cpu.percent == nil)
        cpu.update(at:1,enabled:true) { fatalError("refresh burst") }
        cpu.update(at:3,enabled:true) { Tick(user:40,system:40,idle:10,nice:10) }
        precondition(cpu.percent == 90 && cpu.pressure == 0)
        for i in 2...22 {
            cpu.update(at:3*Double(i),enabled:true) { Tick(user:UInt32(100*i),system:40,idle:10,nice:10) }
        }
        precondition(cpu.halfCycle(asleep:false,working:false) == 6)
        precondition(cpu.halfCycle(asleep:false,working:true) == 5)
        precondition(cpu.halfCycle(asleep:true,working:false) == 11)
        cpu.update(at:90,enabled:true) { Tick(user:2400,system:40,idle:10,nice:10) }
        precondition(cpu.percent == nil && cpu.pressure == 0)
        cpu.update(at:93,enabled:false) { fatalError("sampling disabled") }
        precondition(cpu.percent == nil)
        print("PASS CPU deltas, isolated spike, cadence limits, resume and off")
    }

    static func play() {
        precondition(PetTrick.reaction(to:"摸摸头") == .nuzzle)
        precondition(PetTrick.reaction(to:"晚安！") == .snooze)
        precondition(PetTrick.reaction(to:"跳一下") == .hop)
        precondition(PetTrick.reaction(to:"狸奴你好呀") == .hello)
        precondition(PetTrick.reaction(to:"陪我玩毛线球") == nil)
        precondition(PetTrick.reaction(to:"接住！") == .catchToy)
        for kind in PetTrick.Kind.allCases {
            let left = PetTrick(kind: kind, start: 0, onLeft: true)
            let right = PetTrick(kind: kind, start: 0, onLeft: false)
            for pixel in [true, false] {
                var reach = 0.0
                for step in 0...200 {
                    let t = Double(step) * left.duration / 200
                    let a = left.sample(t, pixel: pixel), b = right.sample(t, pixel: pixel)
                    if left.hasToy { precondition(abs(a.toyX + b.toyX) < 0.001 && abs(a.dx + b.dx) < 0.001) }
                    precondition(a.toyX >= 0 && a.toyX <= 48 && a.toyRise >= 0 && a.toyRise <= 30)
                    precondition(abs(a.dx) <= 9 && a.rise <= 14)
                    reach = max(reach, a.toyX)
                    if step == 0 || step == 200 { precondition(abs(a.toyX)+abs(a.rise)+abs(a.dx) < 0.01) }
                    if pixel { precondition(a.spin == 0 && a.lean == 0 && a.toyX.truncatingRemainder(dividingBy: 2) == 0) }
                }
                precondition(left.hasToy ? reach > 36 : reach == 0)
            }
        }
        var players = PetSkin.all.map { "pixel/" + $0.id }
        players += ["dog","penguin","cat","bunny","bear","duck","jellyfish","mouse","lamb"].map { "line/" + $0 }
        players += ["cat","shiba","penguin","hamster","duck","seal","redpanda","hedgehog","capybara"].map { "pencil/" + $0 }
        precondition(PetTrick.reaction(to:"追皮球") == .volley)
        precondition(ToyRun.Gait.of("custom/cat") == nil)
        for key in players {
            for side in [PetPlacement.Side.left,.right] {
                for kind in PetTrick.toys {
                    let screen = CGRect(x:0,y:0,width:1000,height:800)
                    let pet = CGRect(x:400,y:200,width:124,height:158)
                    let card = PetPlacement.card(pet:pet,side:side,visible:screen)
                    for page in [nil, CGRect(x:side == .left ? 94:570,y:100,width:250,height:600)] {
                        let run = ToyRun.plan(key:key,kind:kind,pet:pet,card:card,visible:screen,obstacle:page)!
                        precondition(run.crosses == (page != nil))
                        let home = run.toyOrigin(run.sample(0))
                        let away = run.sample(run.duration * 0.49)
                        precondition(abs(run.toyOrigin(away).x-home.x) > 32)
                        precondition(abs(away.body) > 0 || run.crosses)
                        for number in [0, 1, 12, 100] {
                            for t in [0.0,0.187,0.246,0.49,0.59,0.68,0.92,1.0] {
                                let f = run.sample(run.duration * t)
                                let object = run.toyOrigin(f)
                                let label = run.badgeOrigin(f,count:number)
                                precondition(abs(label.x-object.x) <= 20 && (0...6).contains(object.y-label.y))
                                precondition(abs(object.y-home.y+f.bounce) <= 0.501)
                                if t == 0 || t == 1 {
                                    precondition(abs(label.x-home.x) < 0.001 && abs(label.y-home.y) < 0.001)
                                }
                            }
                        }
                        for i in 0...1000 {
                            let f = run.sample(Double(i)/1000*run.duration)
                            precondition(f.bounce >= 0 && f.lift >= 0 && f.tension >= 0 && f.tension <= 1)
                            if i < 187 || i >= 870 { precondition(abs(f.ball-run.distance) < 0.001) }
                            if i == 0 || i == 1000 { precondition(abs(f.body)+abs(f.spin)+abs(f.lift)<0.001) }
                            if i == 187 || i == 490 || i == 590 {
                                precondition(f.reach > 0.99 && abs(f.paw-f.ball) <= 16)
                            }
                        }
                    }
                }
            }
        }
        let suite = "local.linu.test."+UUID().uuidString
        let d = UserDefaults(suiteName:suite)!
        defer { d.removePersistentDomain(forName:suite) }
        let bag = (0..<8).compactMap { _ in
            PetSaying.make("变个魔术",motion:.hello,pet:"pixel/calico",defaults:d).charm
        }
        precondition(Set(bag).count == 8)
        print("PASS three contact beats, edge reversal, \(players.count) pets, moving counts and eight different surprises")
        var s = StrokeTracker()
        precondition(!s.move(x: 12, at: 1))
        precondition(!s.move(x: 70, at: 1.15))
        precondition(!s.move(x: 24, at: 1.25))
        precondition(s.move(x: 72, at: 1.43))
        precondition(!s.move(x: 24, at: 3))
        print("PASS play motion symmetry, pixel grid, contact, home, and strokes")
    }

    static func entrance() {
        var state = EntranceState()
        state.press(.pet)
        precondition(state.selected == .pet && state.isCheering && state.cheers == 1)
        state.press(.pet)
        precondition(state.selected == nil && !state.isCheering && state.cheers == 1)
        // The two entries take over from each other without closing in between.
        state.press(.pet)
        state.press(.card)
        precondition(state.selected == .card && !state.isCheering)
        state.press(.pet)
        precondition(state.selected == .pet && state.cheers == 3)
        // The close button and the look picker leave nothing selected, so the next click opens.
        state.close()
        state.press(.card)
        precondition(state.selected == .card)
        state.press(.card)
        precondition(state.selected == nil)
        // A notification opens or moves the panel and never closes it, nor does it cheer.
        state.reveal(.card)
        state.reveal(.card)
        precondition(state.selected == .card && !state.isCheering && state.cheers == 3)
        state.press(.pet)
        state.reveal(.pet)
        precondition(state.isCheering)
    }

    static func clicks() {
        // A double-click on a closed panel: open at once, then pinned, never closed in between.
        var state = EntranceState()
        precondition(state.click(.pet, count: 1) == .opened && state.selected == .pet && !state.isPinned)
        precondition(state.click(.pet, count: 2) == .pinned && state.selected == .pet && state.isPinned)
        precondition(state.cheers == 1 && state.delights == 1 && state.isCheering)
        // Further clicks in the same row change nothing.
        let settled = state
        precondition(state.click(.pet, count: 3) == .ignored && state.click(.pet, count: 4) == .ignored && state == settled)
        // On an open panel the first click only announces the closing.
        state = EntranceState()
        _ = state.click(.pet, count: 1)
        precondition(state.click(.pet, count: 1) == .closesUnlessDoubled && state.selected == .pet)
        precondition(state.click(.pet, count: 2) == .pinned && state.isPinned && state.cheers == 1 && state.delights == 1)
        // A pinned panel closes by hand, and the next opening is not pinned.
        precondition(state.click(.pet, count: 1) == .closesUnlessDoubled)
        state.close()
        precondition(state.selected == nil && !state.isPinned && !state.isCheering)
        precondition(state.click(.pet, count: 1) == .opened && !state.isPinned)
        // The card takes a pinned panel over and keeps it, then closes it.
        state.pin()
        precondition(state.click(.card, count: 1) == .opened && state.selected == .card && state.isPinned)
        state.reveal(.pet)
        precondition(state.isPinned)
        precondition(state.click(.card, count: 1) == .opened && state.click(.card, count: 1) == .closed && !state.isPinned)
        // From the card, a double-click on the pet moves the panel over and pins it.
        _ = state.click(.card, count: 1)
        precondition(state.click(.pet, count: 1) == .opened && state.click(.pet, count: 2) == .pinned)
        // Accessibility: one press is still a whole toggle.
        state.press(.pet)
        precondition(state.selected == nil && !state.isPinned)
    }

    static func counting() {
        var counter = ClickCounter()
        precondition([1, 2, 3].map { counter.down($0) } == [1, 2, 3] && counter.down(1) == 1)
        counter.interrupt()
        precondition(counter.down(2) == 1 && counter.down(3) == 2)
    }

    static func staying() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var stay = PanelStay()
        func check(_ visit: Int, _ seconds: Double, inside: Bool = false, held: Bool = false, limit: TimeInterval? = 30) -> Bool {
            stay.check(visit, at: start.addingTimeInterval(seconds), inside: inside, held: held, limit: limit)
        }
        let first = stay.open()
        // No time runs while the pointer is there, however long.
        precondition(!check(first, 0, inside: true) && !check(first, 900, inside: true) && stay.leftAt == nil)
        precondition(!check(first, 901) && !check(first, 930.9) && check(first, 931))
        // Coming back starts it afresh, also when only the entry itself was noticed.
        precondition(!check(first, 932, inside: true) && !check(first, 940) && !check(first, 969))
        stay.touch()
        precondition(!check(first, 970) && !check(first, 999.9) && check(first, 1000))
        // So does anything that holds the panel.
        precondition(!check(first, 1001, held: true) && !check(first, 1100, held: true))
        precondition(!check(first, 1101) && !check(first, 1130) && check(first, 1131))
        // Pinned, or never.
        precondition(!check(first, 5000, limit: nil) && stay.leftAt == nil && StayLimit.never.seconds == nil)
        // A shorter limit.
        precondition(!check(first, 5001, limit: 10) && !check(first, 5010, limit: 10) && check(first, 5011, limit: 10))
        // Closed by hand and opened again: the old check is void, the new visit has its own time.
        stay.close()
        precondition(!check(first, 9000))
        let second = stay.open()
        precondition(second != first && !check(first, 9000, inside: true) && !check(first, 9999))
        // Nobody has been at the new panel yet, as after a notification, so it waits.
        precondition(!check(second, 9000) && !check(second, 99_000) && stay.leftAt == nil)
        precondition(!check(second, 99_001, inside: true) && !check(second, 99_002) && check(second, 99_032))
        // Asking for an open panel again keeps the visit and restarts the time.
        precondition(stay.open() == second && stay.leftAt == nil)
        // A clock set back does not close anything early.
        precondition(!check(second, 99_100) && !check(second, 50) && !check(second, 79) && check(second, 80))

        // The three windows and the gaps between them are one place.
        let pet = CGRect(x: 600, y: 100, width: 124, height: 158), visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let card = PetPlacement.card(pet: pet, side: .left, visible: visible)
        let panel = PetPlacement.window(size: CGSize(width: 418, height: 566), anchor: pet, avoiding: [card],
                                        order: [.right, .left, .above, .below], visible: visible)
        for x in stride(from: card.midX, through: panel.midX, by: 1) {
            precondition(PetPlacement.isNear(CGPoint(x: x, y: card.midY), [pet, card, panel]))
        }
        precondition(!PetPlacement.isNear(CGPoint(x: panel.maxX + 20, y: panel.midY), [pet, card, panel]))
        precondition(!PetPlacement.isNear(CGPoint(x: pet.midX, y: pet.maxY + 60), [pet, card]))
    }

    static func preference() {
        let suite = "agent-pet-test-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(StayPreference(defaults: defaults).limit == .halfMinute)
        for limit in StayLimit.allCases {
            StayPreference(defaults: defaults).choose(limit)
            precondition(StayPreference(defaults: defaults).limit == limit)
        }
        for bad in [7, -30, "abc", [30], 30.5] as [Any] {
            defaults.set(bad, forKey: StayPreference.key)
            precondition(StayPreference(defaults: defaults).limit == .halfMinute, "\(bad)")
        }
    }

    /// The choices fit their buttons and the row fits the picker, in every way the panels write text.
    static func stayLabels() {
        for style in [PanelTheme.Style.pixel, .ink, .pencil, .honey, .jade, .tech] {
            let theme = PanelTheme(id: "test", name: "合成", style: style, colors: PanelTheme.pixel.colors, pets: PanelTheme.pixel.pets)
            func width(_ text: String) -> CGFloat {
                NSHostingView(rootView: PanelText(text, bold: true, limit: 1).fixedSize().environment(\.panelTheme, theme)).fittingSize.width
            }
            let widest = StayLimit.allCases.map { width($0.title) }.max()!
            precondition(widest <= 58, "\(style) \(widest)")
            precondition(width("离开后收起") + 8 + 5 * 62 + 5 * 6 + 44 <= LookPicker.size.width - 12, "\(style)")
        }
    }

    private struct Fields: View {
        let text: String
        var body: some View {
            VStack {
                Text("普通文字")
                TextField("", text: .constant(text), prompt: Text("随手记"), axis: .vertical).textFieldStyle(.plain)
            }.frame(width: 200, height: 80)
        }
    }

    /// The look picker, which also holds the time, leaves a pinned panel alone.
    static func picker() {
        var state = EntranceState()
        _ = state.click(.pet, count: 1)
        precondition(!state.makeWayForPicker() && state.selected == nil)
        _ = state.click(.pet, count: 1)
        _ = state.click(.pet, count: 2)
        let pinned = state
        precondition(state.makeWayForPicker() && state.makeWayForPicker() && state == pinned)
        // Another entry only changes the page, and the picker still leaves it alone.
        precondition(state.click(.card, count: 1) == .opened && state.makeWayForPicker() && state.isPinned && state.selected == .card)
        // Closing by hand ends it, so the picker takes the panel's place again.
        precondition(state.click(.card, count: 1) == .closed && !state.isPinned)
        _ = state.click(.pet, count: 1)
        precondition(!state.makeWayForPicker() && state.selected == nil)

        // On a common screen the picker finds room beside the pinned panel or covers as little as it can, always whole.
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1055), pet = CGRect(x: 1768, y: 28, width: 124, height: 158)
        let card = PetPlacement.card(pet: pet, side: .left, visible: screen)
        let panel = PetPlacement.window(size: CGSize(width: 418, height: 566), anchor: pet, avoiding: [card],
                                        order: [.right, .left, .above, .below], visible: screen)
        let picker = PetPlacement.window(size: LookPicker.size, anchor: pet, avoiding: [card, panel],
                                         order: [.left, .right, .above, .below], visible: screen)
        precondition(screen.contains(picker) && !picker.intersects(panel) && !picker.intersects(pet))
    }

    static func pickerVisibility() {
        let name = "agent-pet-menu-\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: name)!
        defer { prefs.removePersistentDomain(forName: name) }

        // Reuse existing artwork. The identifiers, preferences and theme list are synthetic.
        func theme(_ id: String) -> PanelTheme {
            PanelTheme(id: id, name: id, style: .ink, colors: PanelTheme.pixel.colors,
                       pets: Array(PanelTheme.pixel.pets.prefix(2)))
        }
        let all = [PanelTheme.pixel, theme("line"), theme("pencil"), theme("pictures/line")]
        prefs.set("line", forKey: "theme")
        prefs.set(["line": all[1].pets[1].id], forKey: "petByTheme")
        let look = PetLook(defaults: prefs, loadThemes: { all })
        let initial = look.key
        // Retired quick-menu preferences must neither remove a status-bar tab nor be rewritten.
        prefs.set(all.map(\.id), forKey: "hiddenMenuStyles")
        precondition(look.themes.map(\.id) == all.map(\.id))
        precondition(look.key == initial && LookPicker.size(for: look.theme).height == 474)
        for page in look.themes {
            look.choose(page)
            precondition(look.theme.id == page.id)
            look.choose(page.pets[0], in: page)
            precondition(look.pet.id == page.pets[0].id)
        }
        precondition(prefs.stringArray(forKey: "hiddenMenuStyles") == all.map(\.id))
        let reopened = PetLook(defaults: prefs, loadThemes: { all })
        precondition(reopened.key == look.key && reopened.themes.count == all.count)

        var performed = [PetTrick.Kind]()
        for (theme, pet, toy, move) in [("pixel","cream","拨毛线球",PetTrick.Kind.peek),
                                         ("pixel","puppy","追皮球",.hop),
                                         ("line","jellyfish","推贝壳",.drift),
                                         ("pencil","penguin","抛毛帽",.wiggle),
                                         ("nai","nai","晃晃布丁",.wiggle),
                                         ("otto","otto","推滚木",.wiggle)] {
            let menu = PetActionItem.menu(theme: theme, pet: pet, motion: true) { performed.append($0) }
            precondition(menu.items.count == 4 && menu.items[0].title == toy)
            precondition(menu.items.allSatisfy { $0.isEnabled && $0.action != nil && $0.submenu == nil })
            let n = performed.count
            menu.performActionForItem(at: 1)
            precondition(performed.count == n+1 && performed.last == move)
        }
        let still = PetTrick.actions(theme: "line", pet: "dog", motion: false)
        precondition(still.map(\.kind) == [.nuzzle,.snooze])
        for choice in still {
            let trick = PetTrick(kind: choice.kind, start: 0, onLeft: true, still: true)
            let frame = trick.sample(0.5, pixel:false)
            precondition(!trick.hasToy && frame.dx == 0 && frame.lean == 0 && frame.rise == 0)
            precondition(frame.heart > 0 || frame.rest)
        }
        print("PASS status-bar themes, remembered skin, five action menus, reduced motion")
    }

    static func textInUse() {
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 80), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        func show(_ view: NSView) { window.contentView = view; view.layoutSubtreeIfNeeded() }
        // The panel's own kind of field, empty and with a draft.
        show(NSHostingView(rootView: Fields(text: "")))
        precondition(!TextInUse.isFound(in: window))
        show(NSHostingView(rootView: Fields(text: "草稿")))
        precondition(TextInUse.isFound(in: window))
        // A click in the panel can leave the cursor in an empty field. That alone never keeps the panel.
        func field(_ view: NSView) -> NSTextField? { (view as? NSTextField) ?? view.subviews.lazy.compactMap(field).first }
        for (text, stays) in [("", false), ("草稿", true)] {
            show(NSHostingView(rootView: Fields(text: text)))
            let input = field(window.contentView!)!
            precondition(window.makeFirstResponder(input) && input.currentEditor() != nil)
            var stay = PanelStay()
            let visit = stay.open(), left = Date(timeIntervalSince1970: 1_800_000_000)
            stay.touch()
            _ = stay.check(visit, at: left, inside: false, held: TextInUse.isFound(in: window), limit: 30)
            let closes = stay.check(visit, at: left.addingTimeInterval(31), inside: false, held: TextInUse.isFound(in: window), limit: 30)
            precondition(closes != stays)
        }
        // Letters an input method has not turned into text yet.
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
        show(editor)
        precondition(!TextInUse.isFound(in: window))
        window.makeFirstResponder(editor)
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(editor.hasMarkedText() && TextInUse.isFound(in: window))
        editor.unmarkText()
        editor.string = ""
        precondition(!TextInUse.isFound(in: window) && !window.isVisible)
    }

    static func presses() {
        let start = CGPoint(x: 100, y: 100)
        var press = PressTracker(at: start)
        precondition(press.move(to: start) == nil && press.move(to: CGPoint(x: 102, y: 103)) == nil && !press.isDragging)
        precondition(press.move(to: CGPoint(x: 100, y: 96)) == CGVector(dx: 0, dy: -4) && press.isDragging)
        // Back at the start it is still a drag.
        precondition(press.move(to: start) == .zero && press.isDragging)
        press = PressTracker(at: start)
        precondition(press.move(to: CGPoint(x: 103.9, y: 100)) == nil)
        precondition(press.move(to: CGPoint(x: 103, y: 103)) != nil)
    }

    static func preview() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var gate = PreviewGate()
        precondition(!gate.isOpen(at: now, blocked: false))
        gate.enter(at: now)
        precondition(!gate.isOpen(at: now.addingTimeInterval(0.19), blocked: false))
        precondition(gate.isOpen(at: now.addingTimeInterval(0.2), blocked: false))
        precondition(!gate.isOpen(at: now.addingTimeInterval(5), blocked: true))
        // After a click, a drag or an exit it takes a new visit.
        gate.reset()
        precondition(!gate.isOpen(at: now.addingTimeInterval(9), blocked: false))
        gate.enter(at: now.addingTimeInterval(10))
        precondition(!gate.isOpen(at: now.addingTimeInterval(10.1), blocked: false))
        precondition(gate.isOpen(at: now.addingTimeInterval(10.3), blocked: false))
    }

    static func bounce() {
        for phase in [0.0, 1, 7] { precondition(PetBounce.height(at: phase) == 0) }
        let heights = stride(from: 0.0, through: 1, by: 0.01).map(PetBounce.height)
        // It stays above the ground and within the room above the counts.
        precondition(heights.allSatisfy { $0 > -0.001 && $0 < 20 } && heights.max()! > 10)
        for phase in [0.0, 1, 7] { precondition(PetBounce.delight(at: phase) == 0) }
        let delight = stride(from: 0.0, through: 1, by: 0.01).map(PetBounce.delight)
        precondition(delight.allSatisfy { $0 > -0.001 && $0 < 20 } && delight.max()! > heights.max()!)
    }

    static func placement() {
        let panel = CGSize(width: 418, height: 566), glance = CGSize(width: 304, height: 208)
        let screens = [CGRect(x: 0, y: 0, width: 1440, height: 875), CGRect(x: -1920, y: 200, width: 1920, height: 1055),
                       CGRect(x: 0, y: 70, width: 1280, height: 700), CGRect(x: 1440, y: -600, width: 1080, height: 1895)]
        for screen in screens {
            var side = PetPlacement.Side.left
            for x in stride(from: screen.minX, through: screen.maxX - 124, by: 23) {
                for y in stride(from: screen.minY, through: screen.maxY - 158, by: 31) {
                    let pet = CGRect(x: x, y: y, width: 124, height: 158)
                    side = PetPlacement.cardSide(pet: pet, visible: screen, current: side)
                    let card = PetPlacement.card(pet: pet, side: side, visible: screen)
                    precondition(card.size == PetPlacement.cardSize && screen.contains(card) && !card.intersects(pet))
                    let shown = PetPlacement.window(size: panel, anchor: pet, avoiding: [card],
                                                    order: [.right, .left, .above, .below], visible: screen)
                    precondition(shown.size == panel && screen.contains(shown))
                    precondition(!shown.intersects(pet) && !shown.intersects(card))
                    let other: PetPlacement.Side = side == .left ? .right : .left
                    let look = PetPlacement.window(size: glance, anchor: card, avoiding: [pet],
                                                   order: [side, .above, other, .below], visible: screen)
                    precondition(screen.contains(look) && !look.intersects(pet) && !look.intersects(card))
                }
            }
        }
        let screen = screens[0]
        func side(_ x: CGFloat, _ current: PetPlacement.Side) -> PetPlacement.Side {
            PetPlacement.cardSide(pet: CGRect(x: x, y: 100, width: 124, height: 158), visible: screen, current: current)
        }
        // It changes sides only when it runs out of room.
        precondition(side(600, .left) == .left && side(600, .right) == .right)
        precondition(side(10, .left) == .right && side(1300, .right) == .left)
        // A screen too small for everything still shows the whole panel.
        let small = CGRect(x: 0, y: 0, width: 700, height: 600)
        let pet = CGRect(x: 300, y: 200, width: 124, height: 158)
        let card = PetPlacement.card(pet: pet, side: .left, visible: small)
        precondition(small.contains(PetPlacement.window(size: panel, anchor: pet, avoiding: [card], order: [.right, .left], visible: small)))
    }

    // MARK: What the card is given

    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-pet-test-\(UUID().uuidString)")

    static func task(_ id: String, title: String, label: String? = nil, lane: Lane?) -> AgentTask {
        AgentTask(id: id, source: id.hasPrefix("codex") ? "Codex" : "Claude Code", familyId: id, family: id, title: title, topicLabel: label,
                  status: lane == .running ? "working" : "idle", updatedAt: "2027-01-15T08:00:00Z", detail: nil, completed: nil,
                  total: nil, url: nil, answerRevision: nil, lane: lane, reason: nil, needsYou: nil)
    }

    static func brief() {
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func work(_ id: String, _ state: String, _ day: Int, of total: Int? = nil, in chats: [String] = []) -> [String: Any] {
            ["id": id, "number": NSNull(), "project": "合成", "title": "任务 \(id)", "owner": NSNull(), "state": state, "stage": "阶段 \(id)",
             "completed": total == nil ? NSNull() : 2 as Any, "total": total ?? NSNull() as Any, "updated_at": "2027-01-\(day)T08:00:00Z",
             "conversations": chats.map { ["id": $0, "source": "Codex", "title": "旧标题 \($0)", "url": NSNull()] as [String: Any] }]
        }
        func event(_ id: String, _ kind: String, _ work: String, in chat: String?) -> [String: Any] {
            ["id": id, "kind": kind, "reason": "合成", "at": "2027-01-15T08:00:00Z", "works": [work], "conversation": chat ?? NSNull()]
        }
        func write(_ works: [[String: Any]], _ events: [[String: Any]], stamp: Double) {
            let url = folder.appendingPathComponent("work.json")
            try! JSONSerialization.data(withJSONObject: ["works": works, "events": events]).write(to: url)
            try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: stamp)], ofItemAtPath: url.path)
        }
        let store = WorkStore(directory: folder), inbox = AnswerInbox()
        let resolutions = ManualResolutionStore(fileURL: folder.appendingPathComponent("resolved.json"))
        let start = TimeText.date("2027-01-14T00:00:00Z")!
        write([], [], stamp: 1)
        _ = store.refresh(now: start)
        write([work("done", "done", 19), work("rest", "open", 18), work("run", "running", 12, of: 5, in: ["codex:a", "codex:b", "claude-code:c", "codex:d"]),
               work("newer", "running", 13, of: 0), work("ready", "running", 10), work("ask", "running", 11), work("rest 2", "open", 17)],
              [event("e1", "ready", "ready", in: nil), event("e2", "question", "ask", in: nil)], stamp: 2)
        precondition(store.refresh(now: start.addingTimeInterval(86_400 * 2)).count == 2)
        let tasks = [task("claude-code:c", title: "很长的原题", label: "短标题", lane: .running), task("codex:b", title: "有原题", lane: .answers)]
        var brief = TaskBrief(tasks: tasks, work: store, inbox: inbox, resolutions: resolutions)
        precondition(brief.unread == 1 && brief.attention == 1 && brief.running == 1)
        // Requests, results, then running with the newest first. Finished work stays away and four are enough.
        precondition(brief.entries.map(\.id) == ["ask", "ready", "newer", "run"])
        precondition(brief.entries.map(\.lane) == [.attention, .answers, .running, .running])
        let run = brief.entries[3]
        precondition(run.fraction == 0.4 && run.ratio == "2/5" && run.stage == "阶段 run")
        precondition(brief.entries[2].fraction == nil && brief.entries[2].ratio == nil)
        // Short titles where they are known, and the running conversation first.
        precondition(run.chats.map(\.title) == ["短标题", "旧标题 codex:a", "有原题"] && run.chatCount == 4)
        precondition(run.chats.map(\.lane) == [.running, nil, nil])

        store.markRead(store.pending)
        brief = TaskBrief(tasks: tasks, work: store, inbox: inbox, resolutions: resolutions)
        precondition(brief.unread == 0 && brief.attention == 0 && !brief.entries.contains { $0.lane == .attention })

        let size = NSHostingView(rootView: TaskPreview(theme: .pixel, brief: brief)).fittingSize
        precondition(size.width == 346 && size.height > 60 && size.height < 450)
    }

    // MARK: Real events in a window that never comes on screen

    static func events() {
        let window = NSPanel(contentRect: NSRect(x: 200, y: 200, width: 44, height: 48),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        var pressed = 0, dropped = 0, menus = 0, spoken = 0
        var moved: [CGVector] = []
        let view = EntryView(rootView: Color.red.frame(width: 44, height: 48)
            .accessibilityElement(children: .ignore).accessibilityLabel("合成").accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) { spoken += 1 })
        var counts: [Int] = [], downs: [Int] = []
        view.onPress = { pressed += 1; counts.append($0) }
        view.onDown = { downs.append($0) }
        view.onDrag = { moved.append($0) }
        view.onDrop = { dropped += 1 }
        view.onMenu = { menus += 1 }
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ flags: NSEvent.ModifierFlags = [], clicks: Int = 1) {
            let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: flags, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
            switch type {
            case .leftMouseDown: view.mouseDown(with: event)
            case .leftMouseDragged: view.mouseDragged(with: event)
            case .leftMouseUp: view.mouseUp(with: event)
            default: view.rightMouseDown(with: event)
            }
        }
        send(.leftMouseDown, 20, 20)
        send(.leftMouseDragged, 22, 21)
        send(.leftMouseUp, 22, 22)
        precondition(pressed == 1 && moved.isEmpty && dropped == 0)
        send(.leftMouseDown, 20, 20)
        send(.leftMouseDragged, 30, 20)
        precondition(moved == [CGVector(dx: 10, dy: 0)])
        send(.leftMouseUp, 20, 20)
        precondition(pressed == 1 && dropped == 1)
        send(.rightMouseDown, 20, 20)
        send(.leftMouseDown, 20, 20, .control)
        send(.leftMouseUp, 20, 20, .control)
        precondition(pressed == 1 && menus == 2 && dropped == 1)
        let control = NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x:15,y:15),
                                         modifierFlags:.control, timestamp: 1, windowNumber:window.windowNumber,
                                         context:nil, eventNumber:2, clickCount:1, pressure:1)!
        _ = view.menu(for: control)
        view.mouseDown(with: control)
        send(.leftMouseUp, 20, 20, .control)
        precondition(pressed == 1 && menus == 3 && dropped == 1)
        // Three clicks in a row, then a drag that the system still counts as part of the row.
        counts = []
        downs = []
        for count in 1...3 {
            send(.leftMouseDown, 20, 20, clicks: count)
            send(.leftMouseUp, 20, 20, clicks: count)
        }
        precondition(counts == [1, 2, 3] && downs == counts)
        send(.leftMouseDown, 20, 20)
        send(.leftMouseDragged, 40, 20)
        send(.leftMouseUp, 20, 20)
        send(.leftMouseDown, 20, 20, clicks: 2)
        send(.leftMouseUp, 20, 20, clicks: 2)
        precondition(counts == [1, 2, 3, 1] && dropped == 2)
        precondition(view.hitTest(NSPoint(x: 20, y: 20)) === view && !window.isVisible)

        let button = (view.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }.first { $0.accessibilityLabel() == "合成" }
        if let button {
            precondition(button.accessibilityRole() == .button && button.accessibilityPerformPress() && spoken == 1)
            print("Accessibility press checked")
        } else {
            print("Accessibility press not checked: no element without a visible window")
        }
    }
}
