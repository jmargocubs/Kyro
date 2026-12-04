#if os(tvOS)
import SwiftUI

/// Team colors used as full backgrounds. Every color is darkened until white text on it reaches a
/// 4.5:1 contrast ratio, so pale and yellow teams stay readable.
enum TVTeamColor {
    struct Components: Equatable { var red, green, blue: Double }

    /// White text reaches 4.5:1 at or below this relative luminance.
    static let maximumLuminance = 1.05 / 4.5 - 0.05

    static func components(_ hex: String?) -> Components? {
        guard let digits = hex?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), digits.count == 6,
              let value = UInt32(digits, radix: 16) else { return nil }
        var color = Components(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
                               blue: Double(value & 0xFF) / 255)
        while luminance(color) > maximumLuminance {
            color = Components(red: color.red * 0.94, green: color.green * 0.94, blue: color.blue * 0.94)
        }
        return color
    }

    static func luminance(_ color: Components) -> Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }

    /// The away and home backgrounds. The home side uses its second color when the first would
    /// blend into the away side.
    static func pair(away: KyroSportsTeam, home: KyroSportsTeam) -> (away: Color, home: Color) {
        let fallback = Components(red: 0.16, green: 0.16, blue: 0.19)
        let first = components(away.primaryColorHex) ?? components(away.alternateColorHex) ?? fallback
        let options = [components(home.primaryColorHex), components(home.alternateColorHex)].compactMap(\.self)
        let second = options.first { distance($0, first) > 0.18 } ?? options.first
            ?? Components(red: 0.10, green: 0.10, blue: 0.12)
        return (color(first), color(second))
    }

    static func solid(_ team: KyroSportsTeam) -> Color {
        components(team.primaryColorHex).map(color) ?? Color.siloSurfaceElevated
    }

    private static func distance(_ a: Components, _ b: Components) -> Double {
        abs(a.red - b.red) + abs(a.green - b.green) + abs(a.blue - b.blue)
    }

    private static func color(_ value: Components) -> Color {
        Color(red: value.red, green: value.green, blue: value.blue)
    }
}
#endif
