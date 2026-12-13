import SwiftUI

import AppKit

// Forest green, mint paper and lime highlights; dark mode is a deep forest inversion. They follow the system appearance.
extension Color {
    static let paper = Color(light: 0xF6F8F4, dark: 0x1C2B27)
    static let card = Color(light: 0xE9EFE6, dark: 0x263732)
    static let surface = Color(light: 0xFFFFFF, dark: 0x31443E) // selected segments, buttons
    static let panel = Color(light: 0xF0F4ED, dark: 0x21312C) // editor's export panel
    static let divider = Color(light: 0xE2E9DF, dark: 0x2E403A)
    static let line = Color(light: 0xD3DDD0, dark: 0x3F534C) // button outline, slider track
    static let highlight = Color(light: 0xF3FBCF, dark: 0x34401F)
    static let lime = Color(light: 0xD9EE6A, dark: 0xCFE36A) // lime: hover / trim border
    static let stripDim = Color(light: 0x9DA8A2, dark: 0x0D1513) // filmstrip outside the trim
    static let accent = Color(light: 0x2F8A4F, dark: 0x3F9D5E)
    static let ink = Color(light: 0x1F2F2B, dark: 0xEEF3EC)
    static let muted = Color(light: 0x7D8A85, dark: 0x93A39C)

    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            NSColor(hex: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
    }
}

/// The raised "key cap" from docs/design/Editor-Elevated-buttons.png: a fill, a border and a solid
/// bottom edge in a darker tone, and a soft shadow. Pressed, the cap sinks onto its edge.
struct Raised: ViewModifier {
    enum Kind { case plain, selected, primary, dark, soft }
    var kind = Kind.plain
    var radius: CGFloat = 8
    var pressed = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular) // true circles when radius = half the size
        let (fill, edge, text): (Color, Color, Color) = switch kind {
        case .plain: (.surface, Color(light: 0xCBD6C8, dark: 0x121C19), .ink)
        case .selected: (Color(light: 0xEAF98F, dark: 0xDDF07C), Color(light: 0x1F2F2B, dark: 0x0F1A17), Color(light: 0x1F2F2B, dark: 0x1F2F2B))
        case .primary: (.accent, Color(light: 0x1F6538, dark: 0x2B7444), .white)
        case .dark: (.ink, Color(light: 0x000000, dark: 0xB5B0A6), .paper)
        case .soft: (.highlight, .lime, .ink)
        }
        content
            .foregroundStyle(text)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(edge, lineWidth: 1))
            .offset(y: pressed ? 2 : 0)
            .background(edge, in: shape.offset(y: 2))
            .shadow(color: .black.opacity(0.08), radius: 3, y: 2)
    }
}

/// A button drawn as a `Raised` key cap.
struct RaisedButtonStyle: ButtonStyle {
    var kind = Raised.Kind.plain
    var radius: CGFloat = 8
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .modifier(Raised(kind: kind, radius: radius, pressed: configuration.isPressed))
            .opacity(isEnabled ? 1 : 0.5)
    }
}

/// The design's switch: dark track with an accent knob when on.
struct RaisedSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule().fill(configuration.isOn ? Color.ink : Color.line)
                .frame(width: 34, height: 20)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(configuration.isOn ? Color.accent : Color.surface).padding(3)
                        .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
                }
                .animation(.snappy(duration: 0.15), value: configuration.isOn)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Toggle"))
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

/// Applies the System / Light / Dark choice from the menu bar cog. Every window follows NSApp.appearance.
@MainActor func applyAppearance() {
    NSApp.appearance = switch UserDefaults.standard.string(forKey: "appearance") {
    case "light": NSAppearance(named: .aqua)
    case "dark": NSAppearance(named: .darkAqua)
    default: nil // follow the system
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Font {
    /// Instrument Serif, bundled in Reel/Fonts and registered via ATSApplicationFontsPath.
    static func serif(_ size: CGFloat) -> Font { .custom("InstrumentSerif-Regular", fixedSize: size) }
    static func serifItalic(_ size: CGFloat) -> Font { .custom("InstrumentSerif-Italic", fixedSize: size) }
}
