import Foundation

/// The chosen theme and the pet chosen within each theme, remembered between launches.
@MainActor
final class PetLook: ObservableObject {
    @Published private(set) var themes: [PanelTheme]
    @Published private(set) var theme: PanelTheme
    @Published private(set) var pet: Pet

    /// Themes may share pet names, so only both together say which pet it is.
    var key: String { theme.id + "/" + pet.id }
    var panelTheme: PanelTheme { theme.framed(for: pet) }

    private static let themeKey = "theme"
    private static let petsKey = "petByTheme"
    private static let defaultsKey = "defaultIconByTheme"
    /// Pets of the line theme that were redrawn as somebody else.
    private static let renamed = ["line/axolotl": "jellyfish", "line/seal": "jellyfish", "line/hamster": "mouse"]
    private let defaults: UserDefaults
    private let loadThemes: () -> [PanelTheme]

    /// Tests bring their own, which leaves the saved preferences and the user's themes alone.
    init(defaults: UserDefaults = .standard, loadThemes: @escaping () -> [PanelTheme] = PanelTheme.all) {
        let themes = loadThemes()
        let current = SkinLibrary.currentID(defaults.string(forKey: Self.themeKey))
        let theme = themes.first { $0.id == current } ?? themes[0]
        self.defaults = defaults
        self.loadThemes = loadThemes
        self.themes = themes
        self.theme = theme
        pet = Self.pet(in: theme, from: defaults)
    }

    func choose(_ theme: PanelTheme) {
        self.theme = theme
        pet = Self.pet(in: theme, from: defaults)
        defaults.set(theme.id, forKey: Self.themeKey)
    }

    /// Opening the quick picker can show a visible page without replacing a hidden active pet.
    func choose(_ pet: Pet, in page: PanelTheme? = nil) {
        if let page, page.id != theme.id {
            guard let target = themes.first(where: { $0.id == page.id }),
                  target.pets.contains(where: { $0.id == pet.id }) else { return }
            theme = target
            defaults.set(target.id, forKey: Self.themeKey)
        }
        self.pet = pet
        var chosen = defaults.dictionary(forKey: Self.petsKey) ?? [:]
        chosen[theme.id] = pet.id
        defaults.set(chosen, forKey: Self.petsKey)
    }

    /// A visual preference within the same pet, independent of the reaction timer.
    func chooseDefault(_ icon: TaskIcon) {
        guard case .status(let icons) = pet.art, icons.options.contains(icon),
              icon != pet.chosenIcon else { return }
        pet.chosenIcon = icon
        var chosen = defaults.dictionary(forKey: Self.defaultsKey) ?? [:]
        chosen[theme.id] = icon.rawValue
        defaults.set(chosen, forKey: Self.defaultsKey)
    }

    func resetDefault() {
        guard case .status = pet.art, pet.chosenIcon != nil else { return }
        pet.chosenIcon = nil
        var chosen = defaults.dictionary(forKey: Self.defaultsKey) ?? [:]
        chosen.removeValue(forKey: theme.id)
        defaults.set(chosen, forKey: Self.defaultsKey)
    }

    /// Picks up picture themes added while the app is running.
    func reloadThemes() {
        themes = loadThemes()
        let current = SkinLibrary.currentID(theme.id)
        theme = themes.first { $0.id == current } ?? themes[0]
        pet = Self.pet(in: theme, from: defaults)
    }

    private static func pet(in theme: PanelTheme, from defaults: UserDefaults) -> Pet {
        let saved = defaults.dictionary(forKey: petsKey)?[theme.id] as? String
        let chosen = saved.map { renamed[theme.id + "/" + $0] ?? $0 }
        var pet = theme.pets.first { $0.id == chosen } ?? theme.pets[0]
        if case .status(let icons) = pet.art,
           let value = defaults.dictionary(forKey: defaultsKey)?[theme.id] as? String,
           let icon = TaskIcon(rawValue: value), icons.options.contains(icon) {
            pet.chosenIcon = icon
        }
        return pet
    }
}
