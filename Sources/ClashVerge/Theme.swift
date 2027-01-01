import AppKit
import SwiftUI
import ClashVergeCore

extension Color {
    init?(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let number = UInt64(value, radix: 16) else { return nil }
        let red = Double((number >> 16) & 0xFF) / 255.0
        let green = Double((number >> 8) & 0xFF) / 255.0
        let blue = Double(number & 0xFF) / 255.0
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: 1)
    }

    static func adaptive(light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let r = CGFloat((hex >> 16) & 0xFF) / 255
            let g = CGFloat((hex >> 8) & 0xFF) / 255
            let b = CGFloat(hex & 0xFF) / 255
            return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
        })
    }

    static let vergeCanvas = Color.adaptive(light: 0xF3F4F6, dark: 0x15161A)
    static let vergeCard = Color.adaptive(light: 0xFFFFFF, dark: 0x1E2025)
    static let vergeCardHover = Color.adaptive(light: 0xF8F9FB, dark: 0x25282E)
    static let vergeInset = Color.adaptive(light: 0xF0F2F5, dark: 0x17191D)
    static let vergeSidebar = Color.adaptive(light: 0xECEEF2, dark: 0x1A1C20)
    static var vergeAccent: Color { AccentColorResolver.currentColor }
    static let vergeSuccess = Color.adaptive(light: 0x1E9E55, dark: 0x3ACB74)
    static let vergeWarning = Color.adaptive(light: 0xC77A0A, dark: 0xF3B341)
    static let vergeDanger = Color.adaptive(light: 0xD13B3B, dark: 0xF06A6A)
    static let vergePurple = Color.adaptive(light: 0x7455D6, dark: 0xA58BFF)
    static let vergeTeal = Color.adaptive(light: 0x0E8F94, dark: 0x3CC7CC)

    static let vergeBorder = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? NSColor(white: 1, alpha: 0.085) : NSColor(white: 0, alpha: 0.075)
    })

    static let vergeBorderStrong = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? NSColor(white: 1, alpha: 0.16) : NSColor(white: 0, alpha: 0.13)
    })

    static let vergeFillSubtle = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? NSColor(white: 1, alpha: 0.055) : NSColor(white: 0, alpha: 0.04)
    })

    static let vergeTextSecondary = Color(nsColor: .secondaryLabelColor)
    static let vergeTextTertiary = Color(nsColor: .tertiaryLabelColor)
}

enum AccentColorResolver {
    static let defaultColor = Color(red: 0.18, green: 0.47, blue: 0.94)
    static private(set) var currentColor: Color = defaultColor

    @MainActor
    static func apply(hex: String?) {
        if let hex, let custom = Color(hex: hex) {
            currentColor = custom
        } else {
            currentColor = defaultColor
        }
    }

    static func color(from hex: String) -> Color? {
        Color(hex: hex)
    }
}

extension ThemeMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var titleKey: String {
        switch self {
        case .system: return "settings.sections.appearance.system"
        case .light: return "settings.sections.appearance.light"
        case .dark: return "settings.sections.appearance.dark"
        }
    }

    var systemImage: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
}

struct CardModifier: ViewModifier {
    var padding: CGFloat = 16
    var radius: CGFloat = 14

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.vergeCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.vergeBorder, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.035), radius: 8, x: 0, y: 2)
    }
}

extension View {
    func vergeCard(padding: CGFloat = 16, radius: CGFloat = 14) -> some View {
        modifier(CardModifier(padding: padding, radius: radius))
    }

    func vergeShadow() -> some View {
        shadow(color: Color.black.opacity(0.12), radius: 14, x: 0, y: 6)
    }
}

struct PressableButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var tint: Color = .vergeAccent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(prominent ? tint.opacity(configuration.isPressed ? 0.8 : 1) : Color.vergeFillSubtle.opacity(configuration.isPressed ? 1.5 : 1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(prominent ? Color.clear : Color.vergeBorder, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableButtonStyle {
    static func verge(prominent: Bool = false, tint: Color = .vergeAccent) -> PressableButtonStyle {
        PressableButtonStyle(prominent: prominent, tint: tint)
    }
}
