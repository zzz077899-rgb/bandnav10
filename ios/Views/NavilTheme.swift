import SwiftUI
import UIKit

/// Colours taken from Taiwan's roads: guide-sign green, lane-marking yellow, asphalt and concrete.
extension Color {
    static let signGreen = Color(uiColor: .hex(0x00623A))
    static let laneYellow = Color(uiColor: .hex(0xF6BA1A))
    static let ground = Color(light: 0xE8ECE9, dark: 0x1D2225)
    static let panel = Color(light: 0xFFFFFF, dark: 0x2A3034)
    static let well = Color(light: 0xE8ECE9, dark: 0x1D2225)
    static let ink = Color(light: 0x14201A, dark: 0xF4F6F5)
    static let quiet = Color(light: 0x57645D, dark: 0xA8B3AD)
    /// Sign green as text or an icon, lightened on asphalt so it stays readable.
    static let signTint = Color(light: 0x00623A, dark: 0x5CCB95)
    static let hairline = Color(light: 0xD3DAD6, dark: 0x3B4348)
    static let warning = Color(light: 0xB3261E, dark: 0xFF8A80)

    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .hex(dark) : .hex(light) })
    }
}

extension UIColor {
    static func hex(_ value: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension Font {
    /// Narrow and heavy like road-sign numerals; digits keep one width so distances do not jitter.
    static func sign(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight).width(.condensed).monospacedDigit()
    }
}

enum AppSettings {
    static let darkModeKey = "app_dark_mode"
}

/// The one filled action on a screen.
struct MainButtonStyle: ButtonStyle {
    var fill: Color = .signGreen
    var label: Color = .white
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(label)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct QuietButtonStyle: ButtonStyle {
    var fill: Color = .well
    var label: Color = .ink

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(label)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
