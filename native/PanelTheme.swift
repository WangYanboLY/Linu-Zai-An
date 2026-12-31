import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

extension Color: Decodable {
    /// Reads "#RRGGBB".
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard text.hasPrefix("#"), text.count == 7, let hex = UInt32(text.dropFirst(), radix: 16) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a color: \(text)")
        }
        self.init(hex: hex)
    }
}

/// Per-pet decoration shared by the two desktop apps. A missing catalog leaves
/// the original title and frame intact.
struct PetFrame: Decodable {
    let theme: String
    let pet: String
    let desk: Color
    let accent: Color
    let motif: String

    private struct Catalog: Decodable {
        struct Glyph: Decodable {
            let id: String
            let rows: [String]
        }
        let frames: [PetFrame]
        let glyphs: [Glyph]
    }

    private static let catalog: Catalog? = {
        guard let file = Bundle.main.resourceURL?.appendingPathComponent("skins/frames.json"),
              let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Catalog.self, from: data)
    }()

    static func find(theme: String, pet: String) -> PetFrame? {
        guard theme == "pixel" || theme == "line" || theme == "pencil" else { return nil }
        return catalog?.frames.first { $0.theme == theme && $0.pet == pet }
    }

    var glyph: [String]? {
        guard let rows = Self.catalog?.glyphs.first(where: { $0.id == motif })?.rows,
              rows.count == 9, rows.allSatisfy({ $0.count == 9 }) else { return nil }
        return rows
    }
}

/// A drawing style for the panel together with the pets that belong to it.
struct PanelTheme: Identifiable {
    enum Style: String, Decodable { case pixel, ink, pencil, honey, jade, tech }

    let id: String
    let name: String
    let style: Style
    private(set) var colors: Colors
    let pets: [Pet]
    private(set) var frame: PetFrame?

    struct Colors: Decodable {
        var desk: Color
        let paper: Color
        let card: Color
        let ink: Color
        let muted: Color
        /// The lanes, used for the circles above the pet and everything that belongs to them.
        let running: Color
        let answers: Color
        let attention: Color
        let laneInk: Color
    }

    /// Soften large surfaces without changing the pet's colours in the picker.
    var stationery: Self {
        guard id != "otto" else { return self }
        var panel = self
        // Let each pet tint the frame and the paper, keeping a neutral reading surface.
        let desk = Self.mix(colors.desk, 0xF0EEE9, by: 0.35)
        let ink = Self.mix(desk, 0x181D26, by: 0.91)
        panel.colors = Colors(desk: desk,
            paper: Self.mix(desk, 0xFCFBF8, by: 0.87), card: Color(hex: 0xFFFEFB),
            ink: ink, muted: Self.mix(desk, 0x303844, by: 0.75),
            running: Self.mix(desk, 0x94B594, by: 0.68),
            answers: Self.mix(desk, 0xEDC775, by: 0.78),
            attention: Self.mix(desk, 0xDF7E66, by: 0.79), laneInk: ink)
        return panel
    }

    static func mix(_ base: Color, _ other: UInt32, by fraction: CGFloat) -> Color {
        let rgb = NSColor(base).usingColorSpace(.sRGB)
        let tint = NSColor(Color(hex: other)).usingColorSpace(.sRGB)!
        return Color(nsColor: rgb?.blended(withFraction: fraction, of: tint) ?? tint)
    }

    var mark: Color {
        id == "otto" ? colors.ink : Self.mix(colors.desk, 0x224B5E, by: 0.67)
    }

    func framed(for pet: Pet) -> Self {
        guard let frame = PetFrame.find(theme: id, pet: pet.id) else { return self }
        var panel = self
        panel.colors.desk = frame.desk
        panel.frame = frame
        return panel
    }

    func color(_ lane: Lane) -> Color {
        switch lane {
        case .running: return colors.running
        case .answers: return colors.answers
        case .attention: return colors.attention
        }
    }

    /// All 24 pixel pets, drawn in code.
    static let pixel = PanelTheme(
        id: "pixel", name: "像素", style: .pixel,
        colors: Colors(desk: Color(hex: 0xC8B3F7), paper: Color(hex: 0xF1EADA), card: Color(hex: 0xFFFCF4),
                       ink: Color(hex: 0x1C1B17), muted: Color(hex: 0x5F5848), running: Color(hex: 0xCDED72),
                       answers: Color(hex: 0xF8CE5E), attention: Color(hex: 0xFF7350), laneInk: Color(hex: 0x1C1B17)),
        pets: PetSkin.all.map { Pet(id: $0.id, name: $0.name, art: .pixel($0)) })

    /// The pixel theme, the drawn ones and any the user has added.
    static func all() -> [PanelTheme] { [pixel] + SkinLibrary.bundled + SkinLibrary.added() }

    func font(bold: Bool, scale: CGFloat) -> Font {
        style == .pixel ? PixelFont.input : .custom(bold ? "STYuanti-SC-Bold" : "STYuanti-SC-Regular", size: 13.5 * scale)
    }
}

private struct PanelThemeKey: EnvironmentKey {
    static let defaultValue = PanelTheme.pixel
}

extension EnvironmentValues {
    var panelTheme: PanelTheme {
        get { self[PanelThemeKey.self] }
        set { self[PanelThemeKey.self] = newValue }
    }
}
