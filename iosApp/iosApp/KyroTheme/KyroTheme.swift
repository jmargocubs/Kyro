import SwiftUI

/// Kyro's C3 "Cinematic Halo" palette as semantic roles. Live TV, Kyro's
/// floating navigation and glass, and the iPhone app shell all draw from
/// here, so Media Server and Live TV read as one app.
///
/// Kyro-owned and platform-neutral (it sits outside `Kyro/`, which only the
/// iOS target builds), because Live TV also compiles for tvOS and macOS.
/// The brand values match Silo's `siloBrand*` samples; they are not new
/// upstream tokens. Artwork, channel logos and provider branding are never
/// tinted with these, and the warning, error and success colours stay Silo's.
enum KyroTheme {
    // MARK: Brand values

    /// Electric blue: filled controls with white content (white on it 7.3:1).
    #if os(tvOS)
    /// Kyro X crimson, as on iPhone: brand, live and progress only. Focus is white.
    static let accent = Color(hex: "#E6243B")
    #else
    static let accent = Color(hex: "#0034FB")
    #endif
    /// Electric blue lifted toward white for text, icons, tints and thin
    /// indicators on black (7.1:1 on black, 4.7:1 on #2C2C2E). `accent`
    /// itself is only 2.9:1 on black.
    #if os(tvOS)
    /// iPhone's Crimson Noir highlight for small text and thin indicators (7:1 on the page).
    static let accentInk = Color(hex: "#F06A7C")
    #else
    static let accentInk = Color(hex: "#738FFD")
    #endif
    /// Deep blue for glass depth and glows.
    #if os(tvOS)
    static let depth = Color(hex: "#4A1424")
    #else
    static let depth = Color(hex: "#010D9F")
    #endif
    /// Pink-red, reserved for LIVE.
    #if os(tvOS)
    static let live = Color(hex: "#E6243B")
    #else
    static let live = Color(hex: "#F50B4F")
    #endif
    /// Orange, a restrained secondary highlight (favorites). Never navigation.
    static let highlight = Color(hex: "#FD7403")

    // MARK: Surfaces

    /// Cinematic black.
    #if os(tvOS)
    static let background = Color(hex: "#0A0406")
    #else
    static let background = Color(hex: "#000000")
    #endif
    /// Opaque glass for Reduce Transparency: deep blue-black.
    #if os(tvOS)
    static let glassOpaque = Color(hex: "#1F0E14")
    #else
    static let glassOpaque = Color(hex: "#0A0E22")
    #endif
    /// The blue cast laid over clear-glass material.
    #if os(tvOS)
    static let glassTint = Color(hex: "#1F0E14").opacity(0.8)
    #else
    static let glassTint = depth.opacity(0.42)
    #endif
    /// Metallic silver rim shared by every Kyro glass edge.
    static let glassRim = LinearGradient(colors: [Color.white.opacity(0.42), Color.white.opacity(0.08),
                                                  accentInk.opacity(0.3)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)

    // MARK: Text

    /// Primary text and icons: white.
    static let textPrimary = Color.white
    /// Cool gray for secondary text (9.6:1 on black).
    #if os(tvOS)
    static let textSecondary = Color(hex: "#CDBFC2")
    #else
    static let textSecondary = Color(hex: "#A7B0C2")
    #endif
    /// Metallic silver for brand marks and resting icons.
    static let silver = Color(hex: "#E4E8F0")

    // MARK: Selection

    /// Fill behind a selected chip or pill.
    #if os(tvOS)
    static let selectedFill = Color(hex: "#5A1F2C")
    #else
    static let selectedFill = accent.opacity(0.30)
    #endif
    /// Border of a selected chip or pill.
    #if os(tvOS)
    static let selectedBorder = accentInk.opacity(0.55)
    #else
    static let selectedBorder = accentInk.opacity(0.55)
    #endif
    /// The active destination's gradient in Kyro's navigation.
    static let activeGradient = LinearGradient(colors: [accent, depth], startPoint: .top, endPoint: .bottom)

    /// The interactive tint for Kyro's app shells. Mac keeps the neutral tint.
    static var shellTint: Color {
        #if os(iOS)
        accentInk
        #else
        Color.siloOnSurface
        #endif
    }
}
