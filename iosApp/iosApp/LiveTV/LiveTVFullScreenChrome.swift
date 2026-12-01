#if os(iOS)
import SwiftUI

/// Build 162: the full-screen Live TV and Sports player's controls.
///
/// One hierarchy for both: a top bar (leave, what is playing, playback settings), the transport in
/// the centre, and the context's actions along the bottom. Dark scrims sit only at the edges so the
/// picture stays clear; everything here fades together when the controls hide. Status (connecting,
/// buffering, failure) is drawn by the player outside this view, so it never hides.
enum LiveTVPlayerChromeMetrics {
    static let button: CGFloat = 44
    static let step: CGFloat = 52
    static let transport: CGFloat = 68
    static let topScrim: CGFloat = 150
    static let bottomScrim: CGFloat = 170
}

/// A round player control: dark glass, a hairline rim, a white glyph.
struct LiveTVPlayerCircle: View {
    let symbol: String
    var diameter: CGFloat = LiveTVPlayerChromeMetrics.button
    var font: Font = .body.weight(.semibold)

    var body: some View {
        Image(systemName: symbol)
            .font(font)
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(Color.black.opacity(0.32)))
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
            .environment(\.colorScheme, .dark)
            .contentShape(Circle())
    }
}

/// LIVE, in Live TV's reserved colour.
struct LiveTVPlayerLiveBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(.white).frame(width: 5, height: 5)
            Text("LIVE").font(.caption2.weight(.heavy)).tracking(0.6)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(LiveTVAccent.live, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live")
    }
}

/// A labelled action along the bottom edge.
struct LiveTVPlayerActionPill: View {
    let title: String
    let symbol: String
    var identifier: String?
    var isCompact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if isCompact {
                    LiveTVPlayerCircle(symbol: symbol)
                } else {
                    Label(title, systemImage: symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .frame(height: LiveTVPlayerChromeMetrics.button)
                        .background(Capsule().fill(Color.black.opacity(0.32)))
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                        .environment(\.colorScheme, .dark)
                        .contentShape(Capsule())
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier ?? title)
    }
}

struct LiveTVFullScreenChrome<Leading: View, TopTrailing: View, Bottom: View>: View {
    let title: String
    let subtitle: String?
    let badges: [LiveTVQualityBadge]
    let isVisible: Bool
    let transport: LiveTVTransportControl?
    let showsChannelStep: Bool
    let onTransport: () -> Void
    let onStep: (Int) -> Void
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let topTrailing: () -> TopTrailing
    /// Receives whether the row must fall back to icon-only buttons.
    @ViewBuilder let bottom: (_ isCompact: Bool) -> Bottom

    var body: some View {
        ZStack {
            scrims
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 12)
                centre
                Spacer(minLength: 12)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { bottom(false) }
                    HStack(spacing: 12) { bottom(true) }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 14)
        }
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible)
        .accessibilityHidden(!isVisible)
    }

    private var scrims: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0.72), .black.opacity(0.28), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: LiveTVPlayerChromeMetrics.topScrim)
            Spacer(minLength: 0)
            LinearGradient(colors: [.clear, .black.opacity(0.3), .black.opacity(0.75)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: LiveTVPlayerChromeMetrics.bottomScrim)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 12) {
            leading()
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    LiveTVPlayerLiveBadge()
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    }
                    // Only the stream's own facts; technical detail stays in Stream Info.
                    ForEach(badges.prefix(2)) { badge in
                        Text(badge.text)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.4), lineWidth: 0.75))
                            .accessibilityLabel(badge.accessibilityLabel)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) { topTrailing() }
        }
    }

    private var centre: some View {
        HStack(spacing: 36) {
            if showsChannelStep {
                Button { onStep(-1) } label: {
                    LiveTVPlayerCircle(symbol: "backward.end.fill", diameter: LiveTVPlayerChromeMetrics.step,
                                       font: .title3.weight(.semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Previous channel")
                .accessibilityIdentifier("liveTVPlayerPreviousChannel")
            }
            if let transport {
                Button(action: onTransport) {
                    LiveTVPlayerCircle(symbol: transport.symbol, diameter: LiveTVPlayerChromeMetrics.transport,
                                       font: .title.weight(.bold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(transport.accessibilityLabel)
                .accessibilityHint("Temporary live-stream pause; the provider may not retain paused video.")
                .accessibilityIdentifier("liveTVPlayerTransport")
            }
            if showsChannelStep {
                Button { onStep(1) } label: {
                    LiveTVPlayerCircle(symbol: "forward.end.fill", diameter: LiveTVPlayerChromeMetrics.step,
                                       font: .title3.weight(.semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next channel")
                .accessibilityIdentifier("liveTVPlayerNextChannel")
            }
        }
    }
}
#endif
