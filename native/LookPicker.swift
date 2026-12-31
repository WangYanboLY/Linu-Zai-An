import AppKit
import Combine
import SwiftUI

/// Themes along the top, the chosen theme's pets below.
struct LookPicker: View {
    static let size = NSSize(width: 536, height: 474)

    /// A single pet's status pictures stand in one row.
    static func size(for theme: PanelTheme) -> NSSize {
        let full = theme.taskIcons == nil ? size.height : 302
        return NSSize(width: size.width, height: full)
    }

    @ObservedObject var look: PetLook
    @ObservedObject var stay: StayPreference
    let onQuit: () -> Void

    private var theme: PanelTheme { look.panelTheme }

    var body: some View {
        PanelWindow(theme: theme) {
            VStack(spacing: 0) {
                titleBar
                themes
                Group {
                    if let icons = theme.taskIcons {
                        statusGallery(icons)
                    } else {
                        pets
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.colors.paper)
                .overlay(alignment: .top) { PanelRule() }
                stayBar
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: Self.size.width, height: Self.size(for: theme).height)
    }

    private var titleBar: some View {
        HStack {
            PanelText(look.pet.name, bold: true, scale: 2, limit: 1)
                .frame(maxWidth: theme.style == .honey ? 228 : nil, alignment: .leading)
                .foregroundStyle(theme.colors.ink)
                .padding(.horizontal, 10)
                .frame(maxHeight: .infinity)
                .background(theme.colors.desk)
            Spacer()
            Button(action: onQuit) { PanelIcon(.power).frame(width: 26, height: 26) }
                .buttonStyle(PanelButtonStyle())
                .help("退出 狸奴")
        }
        .padding(.leading, 12).padding(.trailing, 14)
        .padding(.top, theme.titleInset)
        .frame(height: 46)
        .background(PanelTitleBar())
        .overlay(alignment: .bottom) { PanelRule() }
    }

    private var themes: some View {
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(look.themes) { option in
                let selected = option.id == theme.id
                Button { look.choose(option) } label: {
                    PanelText(option.name, bold: true, limit: 1)
                        .foregroundStyle(theme.colors.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: selected ? 36 : 30)
                        .background(alignment: .top) { TabBackground(selected: selected) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, selected ? -2 : 0)
                .zIndex(selected ? 1 : 0)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 46, alignment: .bottom)
        .zIndex(1)
    }

    /// How long the panel stays once the pointer has left it.
    private var stayBar: some View {
        HStack(spacing: 6) {
            PanelText("离开后收起", bold: true, limit: 1).foregroundStyle(theme.colors.ink).fixedSize()
            Spacer(minLength: 8)
            ForEach(StayLimit.allCases) { option in
                let selected = option == stay.limit
                Button { stay.choose(option) } label: {
                    PanelText(option.title, bold: selected, limit: 1)
                        .frame(width: 62, height: 24)
                }
                .buttonStyle(PanelButtonStyle(fill: selected ? theme.colors.running : nil,
                                              ink: selected ? theme.colors.laneInk : nil, sunken: selected))
                .accessibilityLabel(option == .never ? "不自动收起" : "离开 \(option.title)后收起")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        // Clear of the folded corner and the curved lower rim.
        .padding(.leading, 20).padding(.trailing, 24).padding(.bottom, 4)
        .frame(height: 42)
        .overlay(alignment: .top) { PanelRule() }
    }

    private var pets: some View {
        let isCrowd = theme.pets.count > 9
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: isCrowd ? 6 : 3)
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(theme.pets) { pet in
                let selected = pet.id == look.pet.id
                Button { look.choose(pet, in: theme) } label: {
                    PetFigure(pet: pet, scale: isCrowd ? 0.5714 : 0.96)
                        .frame(maxWidth: .infinity)
                        .frame(height: isCrowd ? 66 : 94)
                }
                .buttonStyle(PetSpot(selected: selected))
                .help(pet.name)
                .accessibilityLabel(pet.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    /// The pictures alone. Their names are only read aloud.
    private func statusGallery(_ icons: TaskIcons) -> some View {
        let side: CGFloat = 90
        return HStack(spacing: 8) {
            ForEach(icons.options, id: \.self) { icon in
                let selected = look.pet.chosenIcon == icon
                Button { look.chooseDefault(icon) } label: {
                    TaskPicture(icons: icons, status: icon)
                        .frame(width: side, height: side)
                        .frame(maxWidth: .infinity)
                        .frame(height: 110)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PetSpot(selected: selected))
                .accessibilityLabel(icons.name(for: icon))
                .accessibilityHint("固定显示，右键可恢复自动切换")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .frame(height: 126)
        .contextMenu {
            Button("恢复自动切换") { look.resetDefault() }
                .disabled(look.pet.chosenIcon == nil)
        }
    }
}

private extension TaskIcons {
    func name(for icon: TaskIcon) -> String {
        switch icon {
        case .active: return "奶龙敲键盘"
        case .attention: return isOtto ? "滚木" : "奶龙举双爪"
        case .answers: return isOtto ? "吹唢呐" : "捧腹奶蛙"
        case .quiet: return isOtto ? "说的道理" : "绿眼奶蛋"
        case .chestnut: return "栗子头"
        }
    }
}

private extension PanelTheme {
    /// The pictures of a theme whose only pet follows the task counts.
    var taskIcons: TaskIcons? {
        guard pets.count == 1, case .status(let icons) = pets[0].art else { return nil }
        return icons
    }
}

/// The pets stand freely on the page; only the chosen one gets a spot of color.
private struct PetSpot: ButtonStyle {
    @Environment(\.panelTheme) private var theme
    let selected: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if selected {
                    SpotShape(theme: theme, color: theme.colors.running)
                } else if hovering {
                    SpotShape(theme: theme, color: theme.colors.desk.opacity(0.7), isHint: true)
                }
            }
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Each theme marks its selected pet.
private struct SpotShape: View {
    let theme: PanelTheme
    let color: Color
    var isHint = false

    var body: some View {
        switch theme.style {
        case .pixel:
            Color.clear.panelFrame(isHint ? color : theme.colors.desk)
        case .ink:
            let blob = PanelBox(.ink, .blob)
            blob.fill(theme.colors.desk.opacity(isHint ? 0.52 : 1))
                .overlay {
                    if !isHint {
                        blob.stroke(theme.frame?.accent ?? theme.colors.muted, lineWidth: 1.4)
                        blob.inset(by: 2.7).stroke(.white, lineWidth: 1.2)
                    }
                }
                .frame(width: 122, height: 88)
        case .pencil:
            let pigment = theme.frame?.accent ?? theme.colors.muted
            Ellipse().fill(theme.colors.desk.opacity(isHint ? 0.45 : 1))
                .frame(width: 112, height: 70)
                .overlay {
                    Scribble()
                        .stroke(pigment.opacity(isHint ? 0.12 : 0.33),
                                style: StrokeStyle(lineWidth: 3.3, lineCap: .round))
                        .frame(width: 112, height: 66)
                }
        case .honey where theme.id == "nai" || theme.id == "otto":
            Capsule()
                .fill(theme.colors.ink.opacity(isHint ? 0.32 : 1))
                .frame(width: 20, height: 4)
                .offset(y: 52)
        case .honey:
            let caramel = Color(hex: 0xCB914D)
            BiscuitSpot()
                .fill(Color(hex: 0xFFE39B).opacity(isHint ? 0.45 : 1))
                .overlay {
                    if !isHint {
                        BiscuitSpot().stroke(caramel, lineWidth: 1.3)
                        Ellipse().inset(by: 9)
                            .stroke(caramel, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [0.5, 4.5]))
                    }
                }
                .frame(width: 124, height: 84)
        case .jade:
            Circle().fill(color.opacity(isHint ? 1 : 0.6))
                .overlay { if !isHint { Circle().inset(by: 4).stroke(Color(hex: 0xD9BE7A), lineWidth: 1) } }
                .frame(width: 100, height: 100)
        case .tech:
            PanelBox(.tech).fill(color.opacity(isHint ? 1 : 0.45))
                .overlay(alignment: .bottom) {
                    if !isHint {
                        Capsule().fill(LinearGradient(colors: [theme.colors.running, theme.colors.answers, theme.colors.attention],
                                                      startPoint: .leading, endPoint: .trailing))
                            .frame(width: 74, height: 3)
                    }
                }
                .frame(width: 126, height: 96)
        }
    }
}

/// Short, slightly uneven strokes across a patch of paper.
private struct Scribble: Shape {
    func path(in rect: CGRect) -> Path {
        let strokes = 18
        return Path { path in
            for index in 0...strokes {
                let part = CGFloat(index) / CGFloat(strokes) * 2 - 1
                let reach = sqrt(1 - 0.88 * part * part) * rect.width / 2
                let y = rect.midY + part * rect.height / 2
                let tilt = reach * 0.09
                let left = rect.midX - reach + CGFloat(index * 5 % 9) - 4
                let right = rect.midX + reach + CGFloat(index * 7 % 11) - 5
                path.move(to: CGPoint(x: left, y: y + tilt))
                path.addQuadCurve(to: CGPoint(x: right, y: y - tilt),
                                  control: CGPoint(x: rect.midX, y: y + CGFloat(index * 3 % 5) - 2))
            }
        }
    }
}

private struct BiscuitSpot: Shape {
    func path(in rect: CGRect) -> Path {
        let step = 2 * CGFloat.pi / 14
        func point(_ angle: CGFloat, _ radius: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + cos(angle) * radius * rect.width / 2,
                    y: rect.midY + sin(angle) * radius * rect.height / 2)
        }
        return Path { path in
            path.move(to: point(0, 0.93))
            for i in 1...14 {
                let end = CGFloat(i) * step
                path.addQuadCurve(to: point(end, 0.93), control: point(end - step / 2, 1.09))
            }
            path.closeSubpath()
        }
    }
}

/// Owns the menu bar icon and shows the picker below it or beside the pet.
@MainActor
final class LookMenu: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let look: PetLook
    private let panel: NSPanel
    private var clickMonitors: [Any] = []
    private var themeChange: AnyCancellable?

    var isOpen: Bool { panel.isVisible }

    init(look: PetLook, stay: StayPreference, panel: NSPanel,
         onQuit: @escaping () -> Void) {
        self.look = look
        self.panel = panel
        super.init()
        panel.contentView = NSHostingView(rootView: LookPicker(look: look, stay: stay, onQuit: onQuit))
        item.button?.image = Self.icon
        item.button?.toolTip = "狸奴 · 换皮肤"
        item.button?.setAccessibilityLabel("狸奴 皮肤和主题")
        item.button?.target = self
        item.button?.action = #selector(toggleBelowIcon)
        // A shorter page ends higher up, so the tabs stay where they are.
        themeChange = look.$theme.sink { [weak self] page in
            guard let self, self.isOpen else { return }
            // Published values arrive just before the stored properties change.
            self.updateShadow(for: page)
            let size = LookPicker.size(for: page), frame = self.panel.frame
            guard size != frame.size else { return }
            self.place(at: NSPoint(x: frame.minX, y: frame.maxY - size.height), size: size, on: self.panel.screen)
        }
    }

    func showCPU(_ usage:Int?) {
        let text = usage.map { "狸奴 · CPU \($0)%" } ?? "狸奴 · 换皮肤"
        if item.button?.toolTip != text { item.button?.toolTip = text }
    }

    private var page: PanelTheme { look.theme }
    private var pickerSize: NSSize { LookPicker.size(for: page) }

    private func updateShadow(for page: PanelTheme) {
        panel.hasShadow = page.style != .pixel
        panel.invalidateShadow()
    }

    @objc private func toggleBelowIcon() {
        if isOpen { close(); return }
        guard let button = item.button, let window = button.window else { return }
        let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
        look.reloadThemes()
        let size = pickerSize
        open(at: NSPoint(x: icon.midX - size.width / 2, y: icon.minY - size.height - 4), on: window.screen)
    }

    private func open(at origin: NSPoint, on screen: NSScreen?) {
        place(at: origin, size: pickerSize, on: screen)
        updateShadow(for: page)
        panel.orderFrontRegardless()
        guard clickMonitors.isEmpty else { return }
        clickMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor in self?.close() }
            },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                guard let self else { return event }
                if event.type == .keyDown {
                    guard event.keyCode == 53 else { return event }
                    self.close()
                    return nil
                }
                if event.window !== self.panel,
                   event.window !== self.item.button?.window {
                    self.close()
                }
                return event
            }
        ].compactMap { $0 }
    }

    /// Keeps the whole picker on the screen.
    private func place(at origin: NSPoint, size: NSSize, on screen: NSScreen?) {
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? NSRect(origin: origin, size: size)
        panel.setFrame(NSRect(x: min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8).rounded(),
                              y: min(max(origin.y, visible.minY + 8), visible.maxY - size.height).rounded(),
                              width: size.width, height: size.height), display: false)
    }

    func close() {
        panel.orderOut(nil)
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors = []
    }

    /// A cat face that follows the menu bar's light or dark color.
    private static let icon: NSImage = {
        let rows = [
            "##..........##",
            "###........###",
            "####......####",
            "##############",
            "##############",
            "###..####..###",
            "###..####..###",
            "###..####..###",
            "##############",
            "######..######",
            ".############.",
            "..##########.."
        ]
        let size = NSSize(width: rows[0].count, height: rows.count)
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            for (y, row) in rows.enumerated() {
                for (x, cell) in row.enumerated() where cell == "#" {
                    NSRect(x: x, y: y, width: 1, height: 1).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }()
}
