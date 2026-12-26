import AppKit

// No window, no saved preferences, no user themes. Run from the project root in zsh.
// swiftc -parse-as-library native/{AnswerInbox,Claude*,Dashboard,DeskArt,DispatchSummary,L*,Manual*,P*,SkinLibrary,TaskStore,ThoughtStore,Work*,test_task_icons}.swift -o /tmp/test_task_icons && /tmp/test_task_icons
@main
@MainActor
struct TaskIconTests {
    /// At rest, running, a new result and a request.
    static let events = [TaskIcon.quiet, .active, .answers, .attention]

    static func main() {
        func check(_ running: Int, _ unread: Int, _ attention: Int, _ fresh: Bool, _ expected: TaskIcon) {
            let actual = TaskIcon.current(running: running, answers: unread, attention: attention, showingNewAnswer: fresh)
            precondition(actual == expected, "Expected \(expected), got \(actual)")
        }
        check(0, 0, 0, false, .quiet)
        check(0, 7, 0, false, .quiet)
        check(1, 7, 0, false, .active)
        check(1, 7, 2, false, .attention)
        check(0, 7, 2, false, .attention)
        check(1, 7, 2, true, .answers)
        check(1, 0, 2, true, .attention)

        let folder = URL(fileURLWithPath: "skins/nai/family", isDirectory: true)
        guard let icons = TaskIcons(folder: folder, bounds: nil) else { fatalError("Missing task icons") }
        for status in [TaskIcon.active, .attention, .answers] {
            let bitmap = icons.animation(for: status)?.representations.first as? NSBitmapImageRep
            let count = bitmap?.value(forProperty: .frameCount) as? Int
            precondition((count ?? 0) > 1, "Missing frames for \(status)")
        }
        precondition(icons.animation(for: .quiet) == nil)
        precondition(icons[.active].tiffRepresentation != icons[.attention].tiffRepresentation)

        let ottoFolder = URL(fileURLWithPath: "skins/otto/family", isDirectory: true)
        guard let otto = TaskIcons(folder: ottoFolder, bounds: nil, isOtto: true),
              let idle = otto.animation(for: .quiet),
              let sound = NSSound(contentsOf: ottoFolder.appendingPathComponent("suona.wav"), byReference: false)
        else { fatalError("Missing OTTO pictures or cue") }
        precondition(otto[.active] === otto[.quiet] && idle === otto.animation(for: .active))
        precondition(otto.animation(for: .answers) == nil && otto.animation(for: .attention) == nil)
        precondition(otto[.answers] !== otto[.attention] && otto[.attention] !== otto[.quiet])
        precondition(sound.duration > 0 && sound.duration < 3 && !sound.loops)

        precondition(icons.options == [.active, .attention, .answers, .quiet])
        precondition(otto.options == [.quiet, .answers, .attention, .chestnut])
        for family in [icons, otto] {
            var pet = Pet(id: "family", name: "demo", art: .status(family))
            precondition(pet.chosenIcon == nil)
            precondition(events.map { pet.displayIcon(for: $0) } == [.quiet, family.isOtto ? .quiet : .active, .answers, .attention])
            for choice in family.options {
                pet.chosenIcon = choice
                precondition(events.allSatisfy { pet.displayIcon(for: $0) == choice })
            }
        }
        keeping(icons, otto)
        print("Task icon tests passed")
    }

    /// Each picture of Nai can be chosen from automatic, and outlives a reload, another theme and a restart.
    static func keeping(_ nai: TaskIcons, _ otto: TaskIcons) {
        func theme(_ id: String, _ icons: TaskIcons) -> PanelTheme {
            PanelTheme(id: id, name: id, style: .honey, colors: PanelTheme.pixel.colors,
                       pets: [Pet(id: "family", name: id, art: .status(icons))])
        }
        let themes = [PanelTheme.pixel, theme("nai", nai), theme("otto", otto)]
        let saved = MemoryDefaults(suiteName: nil)!
        func launch() -> PetLook { PetLook(defaults: saved, loadThemes: { themes }) }

        // The keys and values the app has been using, so an earlier choice counts.
        saved.set("nai", forKey: "theme")
        saved.set(["nai": "active"], forKey: "defaultIconByTheme")
        var look = launch()
        /// The gallery marks this picture and the desktop shows it, whatever happens.
        func keeps(_ choice: TaskIcon) -> Bool {
            look.theme.id == "nai" && look.pet.chosenIcon == choice
                && events.allSatisfy { look.pet.displayIcon(for: $0) == choice }
        }
        precondition(keeps(.active))

        for choice in nai.options {
            look.resetDefault()
            precondition(look.pet.chosenIcon == nil && events.map { look.pet.displayIcon(for: $0) } == events)
            look.chooseDefault(choice)
            precondition(keeps(choice))
            precondition(saved.dictionary(forKey: "defaultIconByTheme")?["nai"] as? String == choice.rawValue)
            look.reloadThemes()
            precondition(keeps(choice))
            look.choose(themes[0])
            look.choose(themes[1])
            precondition(keeps(choice))
            look = launch()
            precondition(keeps(choice))
        }

        // Automatic is remembered too, and OTTO keeps a choice of its own.
        look.choose(themes[2])
        look.chooseDefault(.chestnut)
        look.choose(themes[1])
        look.resetDefault()
        look = launch()
        precondition(look.theme.id == "nai" && look.pet.chosenIcon == nil)
        look.choose(themes[2])
        precondition(look.pet.chosenIcon == .chestnut)
        for choice in otto.options {
            look.chooseDefault(choice)
            look.reloadThemes()
            look = launch()
            precondition(look.pet.chosenIcon == choice && events.allSatisfy { look.pet.displayIcon(for: $0) == choice })
            look.choose(themes[1])
            precondition(look.pet.chosenIcon == nil)
            look.choose(themes[2])
            precondition(look.pet.chosenIcon == choice)
        }
        look.resetDefault()
        look = launch()
        precondition(look.pet.chosenIcon == nil)
        precondition(events.map { look.pet.displayIcon(for: $0) } == [.quiet, .quiet, .answers, .attention])
    }
}

/// Holds what a test saves in memory. No preferences are read or written.
private final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
}
