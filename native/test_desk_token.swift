import AppKit
import SwiftUI

// Offscreen only: no window, no saved preferences, no user themes. Everything is written to the folder given.
//   test_desk_token otto <folder>    every OTTO state as raw RGBA, to compare before and after a change
//   test_desk_token check <folder>   the checks and the contact sheets
//   test_desk_token map <case> [on]  one object as text
// The executable needs the skins folder (or a link to it) beside it. From the project root in zsh:
// swiftc -parse-as-library -target $(uname -m)-apple-macosx13.0 native/{AnswerInbox,Claude*,Dashboard,DeskArt,DispatchSummary,L*,Manual*,P*,SkinLibrary,TaskStore,ThoughtStore,Work*,test_desk_token}.swift -o /tmp/token/test_desk_token
@main
@MainActor
struct DeskTokenTests {
    struct Case {
        let name: String
        let theme: PanelTheme
        let pet: Pet?
    }

    struct Raster {
        let width: Int, height: Int
        let bytes: [UInt8]
        func alpha(_ x: Int, _ y: Int) -> Int { Int(bytes[(y * width + x) * 4 + 3]) }
        func rgb(_ x: Int, _ y: Int) -> UInt32 {
            let i = (y * width + x) * 4
            return UInt32(bytes[i]) << 16 | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2])
        }
    }

    private struct Manifest: Decodable {
        struct Entry: Decodable { let id: String; let name: String; let statusIcons: Bool?; let iconBounds: [String: [Int]]? }
        struct Theme: Decodable {
            let id: String, name: String
            let shape: PanelTheme.Style
            let colors: PanelTheme.Colors
            let pets: [Entry]
        }
        let customColors: PanelTheme.Colors
        let themes: [Theme]
    }

    static let states: [(name: String, hover: Bool, pinned: Bool)] = [
        ("rest", false, false), ("hover", true, false), ("pinned", false, true), ("both", true, true)]
    /// Nil is the object without a number. The checks of the art look at that, because 0 has a badge too.
    static let counts: [Int?] = [nil, 0, 1, 9, 12, 100]
    static func label(_ count: Int?) -> String { count.map { "\($0)" } ?? "bare" }
    static var failures = 0

    static func main() throws {
        let words = CommandLine.arguments
        guard words.count > 2 else { fatalError("mode and folder") }
        let cases = try load()
        switch words[1] {
        case "otto": try saveOtto(cases, to: URL(fileURLWithPath: words[2]))
        case "check":
            check(cases)
            try sheets(cases, to: URL(fileURLWithPath: words[2]))
            print(failures == 0 ? "PASS" : "FAIL \(failures)")
            exit(failures == 0 ? 0 : 1)
        default: map(cases, words[2], on: words.count > 3)
        }
    }

    /// Every theme in the manifest, the hidden ones too, and a stand-in for one the user added.
    static func load() throws -> [Case] {
        let folder = Bundle.main.resourceURL!.appendingPathComponent("skins")
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: folder.appendingPathComponent("skins.json")))
        var cases = PanelTheme.pixel.pets.map { Case(name: "pixel/" + $0.id, theme: PanelTheme.pixel.framed(for: $0), pet: $0) }
        for theme in manifest.themes {
            for entry in theme.pets {
                let path = folder.appendingPathComponent(theme.id).appendingPathComponent(entry.id)
                let art: Pet.Art? = entry.statusIcons == true
                    ? TaskIcons(folder: path, bounds: entry.iconBounds, isOtto: theme.id == "otto").map { .status($0) }
                    : PetPictures(folder: path).map { .pictures($0) }
                let pet = Pet(id: entry.id, name: entry.name, art: art!)
                let bare = PanelTheme(id: theme.id, name: theme.name, style: theme.shape, colors: theme.colors, pets: [pet])
                cases.append(Case(name: theme.id + "/" + entry.id, theme: bare.framed(for: pet), pet: pet))
            }
        }
        for (name, style) in [("custom", PanelTheme.Style.honey), ("noframe-pixel", .pixel), ("noframe-line", .ink), ("noframe-pencil", .pencil)] {
            cases.append(Case(name: name, theme: PanelTheme(id: "pictures/" + name, name: name, style: style,
                                                          colors: manifest.customColors, pets: []), pet: nil))
        }
        return cases
    }

    static func image<V: View>(_ view: V, _ scale: CGFloat) -> CGImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        return renderer.cgImage!
    }

    static func raster(_ item: Case, _ count: Int? = nil, hover: Bool = false, pinned: Bool = false, still: Bool = false, scale: CGFloat = 1) -> Raster {
        let view = DeskToken(theme: item.theme, count: count, hovering: hover, pinned: pinned)
            .environment(\._accessibilityReduceMotion, still).environment(\.displayScale, scale)
        let image = image(view, scale)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Raster(width: image.width, height: image.height, bytes: bytes)
    }

    static func saveOtto(_ cases: [Case], to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let otto = cases.first { $0.theme.id == "otto" }!
        for scale in [1, 2] {
            for still in [false, true] {
                for state in states {
                    for count in counts {
                        let r = raster(otto, count, hover: state.hover, pinned: state.pinned, still: still, scale: CGFloat(scale))
                        try Data(r.bytes).write(to: folder.appendingPathComponent("\(scale)x-\(still ? "still" : "moves")-\(state.name)-\(label(count)).rgba"))
                    }
                }
            }
        }
    }

    static func expect(_ good: Bool, _ text: String) {
        if !good { failures += 1; print("  fail:", text) }
    }

    /// Clear cells that cannot be reached from the border.
    static func holes(_ r: Raster) -> Int {
        var seen = Array(repeating: false, count: r.width * r.height)
        var queue: [(Int, Int)] = []
        func visit(_ x: Int, _ y: Int) {
            guard x >= 0, y >= 0, x < r.width, y < r.height, !seen[y * r.width + x], r.alpha(x, y) < 128 else { return }
            seen[y * r.width + x] = true
            queue.append((x, y))
        }
        for x in 0..<r.width { visit(x, 0); visit(x, r.height - 1) }
        for y in 0..<r.height { visit(0, y); visit(r.width - 1, y) }
        while let (x, y) = queue.popLast() { visit(x + 1, y); visit(x - 1, y); visit(x, y + 1); visit(x, y - 1) }
        return (0..<r.width * r.height).filter { !seen[$0] && r.alpha($0 % r.width, $0 / r.width) < 128 }.count
    }

    static func check(_ cases: [Case]) {
        var clipped = 0, rendered = 0
        for item in cases {
            for scale in [1, 2] as [CGFloat] {
                for state in states {
                    for count in counts {
                        let r = raster(item, count, hover: state.hover, pinned: state.pinned, scale: scale)
                        rendered += 1
                        expect(r.width == Int(44 * scale) && r.height == Int(48 * scale), "\(item.name) size \(r.width)x\(r.height)")
                        // A solid pixel on the border means that something continues beyond it.
                        let rim = (0..<r.width).flatMap { [r.alpha($0, 0), r.alpha($0, r.height - 1)] }
                            + (0..<r.height).flatMap { [r.alpha(0, $0), r.alpha(r.width - 1, $0)] }
                        // The pixel badge has its pale rim on the last point.
                        let limit = item.theme.style == .pixel && count != nil ? 255 : 40
                        if rim.max()! > limit { clipped += 1; expect(false, "\(item.name) \(state.name) \(label(count)) reaches the border: \(rim.max()!)") }
                        if count == nil, item.theme.id != "otto" {
                            expect(holes(r) == 0, "\(item.name) \(state.name) \(scale)x has \(holes(r)) clear pixels inside")
                        }
                    }
                }
            }
        }
        print("rendered \(rendered), clipped \(clipped)")

        // Pixel objects: whole points only, nothing translucent, the same drawing at both scales.
        for item in cases where item.theme.style == .pixel {
            for state in states {
                for count in counts {
                    let one = raster(item, count, hover: state.hover, pinned: state.pinned)
                    let two = raster(item, count, hover: state.hover, pinned: state.pinned, scale: 2)
                    let soft = stride(from: 3, to: one.bytes.count, by: 4).filter { one.bytes[$0] != 0 && one.bytes[$0] != 255 }.count
                        + stride(from: 3, to: two.bytes.count, by: 4).filter { two.bytes[$0] != 0 && two.bytes[$0] != 255 }.count
                    expect(soft == 0, "\(item.name) has \(soft) translucent pixels")
                    var off = 0
                    for y in 0..<two.height { for x in 0..<two.width where two.rgb(x, y) != one.rgb(x / 2, y / 2) { off += 1 } }
                    expect(off == 0, "\(item.name) leaves the grid at \(off) pixels")
                    if count == nil {
                        // The art itself sits on two-point cells, inside a one-point rim.
                        var cells = 0
                        for y in stride(from: 0, to: 48, by: 2) { for x in stride(from: 0, to: 44, by: 2) {
                            let four = Set([one.rgb(x, y), one.rgb(x + 1, y), one.rgb(x, y + 1), one.rgb(x + 1, y + 1)])
                            if four.count > 1 && four.contains(0x1C1B17) { cells += 1 }
                        } }
                        expect(cells == 0, "\(item.name) \(state.name) has \(cells) split outline cells")
                    }
                }
            }
        }

        // Outlines, compared after a shift to the same corner. The share of the joined area that differs.
        var closest: (Double, String) = (1, "")
        let shapes = cases.filter { !$0.name.hasPrefix("noframe") }.map { ($0.name, outline(raster($0))) }
        for i in shapes.indices { for j in shapes.indices where j > i {
            let a = shapes[i].1, b = shapes[j].1
            // Themes whose pets are not known here share one object, as OTTO does.
            if ["jade", "tech"].contains(where: { shapes[i].0.hasPrefix($0) && shapes[j].0.hasPrefix($0) }) { continue }
            let share = Double(a.symmetricDifference(b).count) / Double(a.union(b).count)
            if share < closest.0 { closest = (share, shapes[i].0 + " and " + shapes[j].0) }
            expect(share >= 0.04, "\(shapes[i].0) and \(shapes[j].0) look alike: \(share)")
        } }
        print(String(format: "closest outlines differ by %.1f%%:", closest.0 * 100), closest.1)

        // Numbers: every label changes the picture, and digits stand out from the badge.
        var lowest = 99.0
        for item in cases {
            let pictures = counts.map { raster(item, $0, scale: 2) }
            for i in counts.indices { for j in counts.indices where j > i {
                expect(pictures[i].bytes != pictures[j].bytes, "\(item.name) \(label(counts[i])) and \(label(counts[j])) are the same")
            } }
            for i in 1..<counts.count {
                let region = changed(pictures[0], pictures[i])
                let bright = region.map { luminance($0) }.max() ?? 0
                let badge = Dictionary(grouping: region, by: { $0 }).max { $0.value.count < $1.value.count }!.key
                lowest = min(lowest, (bright + 0.05) / (luminance(badge) + 0.05))
            }
        }
        expect(lowest >= 4.5, "badge contrast \(lowest)")
        print(String(format: "lowest badge contrast %.1f:1", lowest))

        // Grain: many tones of a colour, where the line pets have flat ones.
        func tones(_ item: Case) -> Int { let r = raster(item, scale: 2); return Set((0..<r.width * r.height).map { r.rgb($0 % r.width, $0 / r.width) }).count }
        let grainy = cases.filter { $0.theme.style == .pencil }.map(tones).min()!, flat = cases.filter { $0.theme.style == .ink }.map(tones).max()!
        expect(grainy > flat, "grain is missing: \(grainy) and \(flat) tones")
        print("tones: crayon at least \(grainy), line at most \(flat)")

        // Repeat draws and reduced motion.
        for item in cases where item.theme.id != "otto" {
            expect(raster(item).bytes == raster(item).bytes, "\(item.name) changes between draws")
            let rest = raster(item), hover = raster(item, hover: true), still = raster(item, hover: true, still: true)
            expect(rest.bytes != hover.bytes, "\(item.name) does not answer the pointer")
            expect(outline(rest, anchored: false) == outline(still, anchored: false), "\(item.name) moves with reduced motion")
        }
    }

    static func outline(_ r: Raster, anchored: Bool = true) -> Set<Int> {
        var points: [(Int, Int)] = []
        for y in 0..<r.height { for x in 0..<r.width where r.alpha(x, y) >= 128 { points.append((x, y)) } }
        let left = anchored ? points.map(\.0).min()! : 0, top = anchored ? points.map(\.1).min()! : 0
        return Set(points.map { ($0.1 - top) * 100 + $0.0 - left })
    }

    static func changed(_ a: Raster, _ b: Raster) -> [UInt32] {
        var result: [UInt32] = []
        for y in 0..<a.height { for x in 0..<a.width where a.rgb(x, y) != b.rgb(x, y) && b.alpha(x, y) == 255 { result.append(b.rgb(x, y)) } }
        return result
    }

    static func luminance(_ rgb: UInt32) -> Double {
        func part(_ shift: UInt32) -> Double {
            let v = Double(rgb >> shift & 255) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * part(16) + 0.7152 * part(8) + 0.0722 * part(0)
    }

    // MARK: To look at

    struct Cell: View {
        let item: Case
        let dark: Bool
        var body: some View {
            HStack(alignment: .bottom, spacing: 3) {
                if let pet = item.pet {
                    PetFigure(pet: pet, scale: 0.8).padding(.trailing, 2)
                }
                DeskToken(theme: item.theme, count: 0, hovering: false, pinned: false)
                DeskToken(theme: item.theme, count: 1, hovering: true, pinned: false)
                DeskToken(theme: item.theme, count: 12, hovering: false, pinned: true)
                DeskToken(theme: item.theme, count: 100, hovering: false, pinned: false)
            }
            .frame(width: 292, height: 78)
            .background(dark ? Color(hex: 0x24262B) : Color(hex: 0xF2F2F0))
        }
    }

    static func sheets(_ cases: [Case], to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let groups = Dictionary(grouping: cases) { $0.pet == nil ? "fallback" : String($0.name.prefix { $0 != "/" }) }
        for (name, items) in groups {
            let page = VStack(spacing: 0) {
                ForEach(0..<items.count, id: \.self) { i in
                    HStack(spacing: 0) { Cell(item: items[i], dark: false); Cell(item: items[i], dark: true) }
                }
            }
            let picture = NSBitmapImageRep(cgImage: image(page, 2))
            try picture.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("对照-\(name).png"))
        }
    }

    /// One letter per colour, darkest first.
    static func map(_ cases: [Case], _ name: String, on: Bool) {
        let item = cases.first { $0.name == name }!
        let r = raster(item, on ? 100 : nil, hover: on)
        let step = item.theme.style == .pixel && !on ? 2 : 1
        for y in stride(from: 0, to: r.height, by: step) {
            print(String(stride(from: 0, to: r.width, by: step).map { x -> Character in
                if r.alpha(x, y) < 128 { return r.alpha(x, y) > 12 ? "," : " " }
                let rgb = r.rgb(x, y), v = [rgb >> 16 & 255, rgb >> 8 & 255, rgb & 255].map(Double.init)
                let top = v.max()!, low = v.min()!
                if top - low < 45 { return Array("#%=-.")[min(4, Int(top / 52))] }
                let hue = top == v[0] ? (v[1] > (top + low) / 2 ? "y" : (v[1] - low > (top - low) * 0.25 ? "o" : "r"))
                    : (top == v[1] ? "g" : (v[0] > v[1] ? "v" : "b"))
                return Character(top < 150 ? hue.uppercased() : hue)
            }))
        }
    }
}
