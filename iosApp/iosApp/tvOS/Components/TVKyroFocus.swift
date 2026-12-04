#if os(tvOS)
import SwiftUI

/// A disabled control cannot take focus on tvOS, so it must also look
/// unavailable: otherwise a row that Down skips reads as a broken remote.
/// Every custom tvOS button style applies this; `TVKyroChipStyle` uses the
/// same 0.45 opacity.
struct TVDisabledAppearance: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View {
        content.opacity(isEnabled ? 1 : 0.45)
    }
}

extension View {
    func tvDisabledAppearance() -> some View { modifier(TVDisabledAppearance()) }

    /// A read-only row that takes focus so the remote can scroll through it
    /// (statistics, news, loading text). Bare `.focusable()` draws nothing on
    /// tvOS, which reads as a remote that stopped responding. The ring sits
    /// outside the row's bounds, so layout does not change.
    func tvReadableRowFocus(cornerRadius: CGFloat = 14) -> some View {
        modifier(TVReadableRowFocus(cornerRadius: cornerRadius))
    }
}

struct TVReadableRowFocus: ViewModifier {
    let cornerRadius: CGFloat
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.white.opacity(isFocused ? 0.10 : 0))
                    .padding(-10)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(TVKyroFocus.ring, lineWidth: TVKyroFocus.ringWidth)
                    .padding(-10)
                    .opacity(isFocused ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: TVKyroFocus.duration), value: isFocused)
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
    }
}

/// Kyro X's Siri Remote focus treatment, shared by every page.
///
/// Focus is always white: cards get a ring held off the artwork by a small gap, plus a lift and a
/// shadow; buttons and chips turn solid white with dark text. Selected items use a quiet fill and
/// an outline; the playing item has a labelled badge. Red never marks focus, so the three states
/// stay distinguishable without color.
enum TVKyroFocus {
    static let ring = Color.white
    static let ringWidth: CGFloat = 5
    /// Space between the artwork's edge and the ring.
    static let ringGap: CGFloat = 4
    static let keyline = Color.black.opacity(0.85)
    static let keylineWidth: CGFloat = 2
    static let selectedFill = KyroTheme.selectedFill
    /// Text and icons on a focused (white) control.
    static let focusedInk = Color(hex: "#0B0B0C")
    static let duration: Double = 0.12

    enum Role: Equatable {
        case card
        case chip
    }

    /// Lift for each role, kept small so dense grids do not overlap their neighbours.
    static func scale(for role: Role, focused: Bool, reduceMotion: Bool) -> CGFloat {
        guard focused, !reduceMotion else { return 1 }
        switch role {
        case .card: return 1.04
        case .chip: return 1.06
        }
    }
}

/// The ring itself, drawn on top of the content so it is never clipped by the content's own shape.
/// `isInset` keeps it inside the bounds for cells that touch their neighbours (the TV guide).
struct TVKyroFocusRing: View {
    let cornerRadius: CGFloat
    let isFocused: Bool
    var isInset = false

    private var outset: CGFloat { isInset ? 0 : TVKyroFocus.ringWidth + TVKyroFocus.ringGap }

    var body: some View {
        if isFocused {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius + outset, style: .continuous)
                    .strokeBorder(TVKyroFocus.ring, lineWidth: TVKyroFocus.ringWidth)
                    .padding(-outset)
                if isInset {
                    RoundedRectangle(cornerRadius: max(cornerRadius - TVKyroFocus.ringWidth, 0), style: .continuous)
                        .strokeBorder(TVKyroFocus.keyline, lineWidth: TVKyroFocus.keylineWidth)
                        .padding(TVKyroFocus.ringWidth)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Cards, program cells, channel rows and list rows. The label supplies its own background.
struct TVKyroCardFocusStyle: ButtonStyle {
    var cornerRadius: CGFloat = 16
    var ringIsInset = false

    func makeBody(configuration: Configuration) -> some View {
        StyledBody(configuration: configuration, cornerRadius: cornerRadius, ringIsInset: ringIsInset)
    }

    private struct StyledBody: View {
        let configuration: ButtonStyleConfiguration
        let cornerRadius: CGFloat
        let ringIsInset: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .overlay { TVKyroFocusRing(cornerRadius: cornerRadius, isFocused: isFocused, isInset: ringIsInset) }
                .scaleEffect(TVKyroFocus.scale(for: .card, focused: isFocused, reduceMotion: reduceMotion)
                             * (configuration.isPressed ? 0.98 : 1))
                .shadow(color: .black.opacity(isFocused ? 0.55 : 0.25), radius: isFocused ? 18 : 6, y: isFocused ? 8 : 3)
                .zIndex(isFocused ? 1 : 0)
                .focusEffectDisabled()
                .animation(.easeOut(duration: TVKyroFocus.duration), value: isFocused)
        }
    }
}

/// Filters, sections, tabs and toolbar-style buttons: a capsule with text and an optional icon.
/// Focus turns it solid white. `isSelected` keeps a quiet fill and an outline, so a selected chip
/// reads differently from a focused one even in grayscale.
struct TVKyroChipStyle: ButtonStyle {
    var isSelected = false
    var isDestructive = false
    var fontSize: CGFloat = 25
    var minHeight: CGFloat = 58
    var horizontalPadding: CGFloat = 24
    /// False for a chip that is disabled only to keep it out of the focus graph (Live TV's control
    /// row while focus is in the content), which must not look unavailable.
    var dimsWhenDisabled = true

    func makeBody(configuration: Configuration) -> some View {
        StyledBody(configuration: configuration, isSelected: isSelected, isDestructive: isDestructive,
                   fontSize: fontSize, minHeight: minHeight, horizontalPadding: horizontalPadding,
                   dimsWhenDisabled: dimsWhenDisabled)
    }

    private struct StyledBody: View {
        let configuration: ButtonStyleConfiguration
        let isSelected: Bool
        let isDestructive: Bool
        let fontSize: CGFloat
        let minHeight: CGFloat
        let horizontalPadding: CGFloat
        let dimsWhenDisabled: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: minHeight)
            .background(background, in: Capsule())
            .overlay {
                if isSelected, !isFocused {
                    Capsule().strokeBorder(KyroTheme.selectedBorder, lineWidth: 2)
                }
            }
            .opacity(isEnabled || !dimsWhenDisabled ? 1 : 0.45)
            .scaleEffect(TVKyroFocus.scale(for: .chip, focused: isFocused, reduceMotion: reduceMotion)
                         * (configuration.isPressed ? 0.97 : 1))
            .shadow(color: .black.opacity(isFocused ? 0.5 : 0), radius: 12, y: 6)
            .zIndex(isFocused ? 1 : 0)
            .focusEffectDisabled()
            .animation(.easeOut(duration: TVKyroFocus.duration), value: isFocused)
        }

        private var foreground: Color {
            if isFocused { return isDestructive ? .white : TVKyroFocus.focusedInk }
            if isDestructive { return KyroTheme.accentInk }
            return isSelected ? .white : KyroTheme.textSecondary
        }

        private var background: Color {
            if isFocused { return isDestructive ? KyroTheme.accent : .white }
            return isSelected ? TVKyroFocus.selectedFill : Color.white.opacity(0.08)
        }
    }
}

/// The large action buttons on heroes and details pages. Focus turns every one of them solid
/// white, so the primary action is marked by its position and its brighter resting fill.
struct TVKyroActionStyle: ButtonStyle {
    var isPrimary = false

    func makeBody(configuration: Configuration) -> some View {
        StyledBody(configuration: configuration, isPrimary: isPrimary)
    }

    private struct StyledBody: View {
        let configuration: ButtonStyleConfiguration
        let isPrimary: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .font(.system(size: 29, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(isFocused ? TVKyroFocus.focusedInk : .white)
                .padding(.horizontal, 36)
                .frame(minHeight: 74)
                .background(isFocused ? Color.white : Color.white.opacity(isPrimary ? 0.28 : 0.15),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .scaleEffect(TVKyroFocus.scale(for: .chip, focused: isFocused, reduceMotion: reduceMotion)
                             * (configuration.isPressed ? 0.97 : 1))
                .shadow(color: .black.opacity(isFocused ? 0.5 : 0), radius: 16, y: 8)
                .zIndex(isFocused ? 1 : 0)
                .focusEffectDisabled()
                .tvDisabledAppearance()
                .animation(.easeOut(duration: TVKyroFocus.duration), value: isFocused)
        }
    }
}

/// A labelled "PLAYING" badge for whatever the shared player is tuned to. Text plus an icon, so
/// it never relies on color.
struct TVKyroPlayingBadge: View {
    var body: some View {
        Label("PLAYING", systemImage: "play.fill")
            .font(.system(size: 23, weight: .bold))
            .foregroundStyle(.black)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.white, in: Capsule())
            .accessibilityLabel("Now playing")
    }
}
#endif
