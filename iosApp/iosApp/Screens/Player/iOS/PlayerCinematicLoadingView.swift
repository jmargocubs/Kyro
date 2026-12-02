#if os(iOS)
import Nuke
import SwiftUI
import UIKit

/// Build 163: the cinematic screen a movie or episode shows until its first video frame.
///
/// Full-screen backdrop, the title logo (or the title), season and episode, an indeterminate
/// spinner and an always-visible way out. It reflects the player's state and never delays it:
/// when the first frame renders the screen fades away over the video. Artwork comes from the
/// shared pipeline: a decode already in memory paints immediately, and anything else loads at low
/// priority from the disk cache (shared by every decode size) before the network, so it never
/// competes with the stream for bandwidth. A load the player outlives is cancelled with the view.
struct PlayerCinematicLoadingView: View {
    let content: PlayerCinematicContent
    let phase: PlayerCinematicPhase
    /// Build 164: while a landscape start is still turning the screen, only Kyro's dark finish
    /// shows; artwork and title fade in once the screen is landscape.
    var holdsArtwork = false
    let onCancel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var loadedBackdrop: UIImage?
    @State private var loadedLogo: UIImage?
    @State private var logoFailed = false
    @State private var lookedUpLogoURL: String?
    @State private var isSlow = false
    @State private var drift = false

    private struct LogoTaskID: Equatable {
        let url: String?
        let lookupId: String?
    }

    /// After this long the screen says so, without guessing at progress.
    static let slowStartNotice: Duration = .seconds(8)

    var body: some View {
        ZStack {
            // Artwork and scrim reach the screen edges; text and controls stay in the safe area.
            if holdsArtwork {
                Color.black.ignoresSafeArea()
            } else {
                GeometryReader { proxy in
                    backdrop(size: proxy.size)
                }
                .ignoresSafeArea()
                .transition(.opacity)
                scrim
                    .ignoresSafeArea()
                if phase == .preparing {
                    GeometryReader { proxy in
                        titleBlock(size: proxy.size, isLandscape: proxy.size.width > proxy.size.height)
                    }
                    .transition(.opacity)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: holdsArtwork)
        .overlay(alignment: .topLeading) {
            if phase == .preparing { cancelButton }
        }
        .task(id: content.backdropURL) { await loadBackdrop() }
        .task(id: LogoTaskID(url: content.logoURL, lookupId: content.logoLookupId)) { await loadLogo() }
        .task(id: phase) {
            isSlow = false
            guard phase == .preparing else { return }
            try? await Task.sleep(for: Self.slowStartNotice)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { isSlow = true }
        }
        .onAppear { if !reduceMotion { drift = true } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.cinematicLoading")
    }

    // MARK: Artwork

    @ViewBuilder
    private func backdrop(size: CGSize) -> some View {
        if let image = loadedBackdrop ?? cachedBackdrop(for: size) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size.width, height: size.height)
                // A slow, slight drift, the only motion on screen; none with Reduce Motion.
                .scaleEffect(drift ? 1.06 : 1.0)
                .animation(reduceMotion ? nil : .easeOut(duration: 14), value: drift)
                .clipped()
                .accessibilityHidden(true)
                .transition(.opacity)
        } else {
            // No artwork: Kyro's own finish rather than an empty frame.
            KyroModernStyle.background
                .frame(width: size.width, height: size.height)
                .accessibilityHidden(true)
        }
    }

    private var scrim: some View {
        ZStack {
            Color.black.opacity(phase == .failed ? 0.72 : 0.28)
            LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0),
                                   .init(color: .clear, location: 0.3),
                                   .init(color: .clear, location: 0.5),
                                   .init(color: .black.opacity(0.85), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .accessibilityHidden(true)
    }

    private func titleBlock(size: CGSize, isLandscape: Bool) -> some View {
        // Build 164: the logo at the size the detail page drew it (its compact composition in
        // portrait, its wide one in landscape), so it does not jump between the two screens.
        let logoBox = isLandscape
            ? CGSize(width: min(size.width * 0.4, 430), height: Self.landscapeLogoHeight)
            : CGSize(width: max(size.width - 2 * PhoneDetailHeroLayout.compactTitleInset, 0),
                     height: Self.portraitLogoHeight)
        return VStack(spacing: 14) {
            Spacer(minLength: 0)
            if let logo = loadedLogo ?? cachedLogo {
                Image(uiImage: logo)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: logoBox.width, maxHeight: logoBox.height)
                    .shadow(color: .black.opacity(0.5), radius: 12)
                    .accessibilityLabel(content.title)
                    .transition(.opacity)
            } else {
                fallbackTitle(isLandscape: isLandscape)
            }
            if let detail = content.detail {
                Text(detail)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 32)
            }
            VStack(spacing: 10) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .controlSize(.regular)
                if isSlow {
                    Text("Still connecting…")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .transition(.opacity)
                }
            }
            .frame(minHeight: 56, alignment: .top)
            .padding(.top, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isSlow ? "Still connecting" : "Loading")
            Spacer(minLength: 0)
                .frame(maxHeight: isLandscape ? .infinity : size.height * 0.08)
        }
        .foregroundStyle(.white)
        .frame(width: size.width, height: size.height)
        .animation(.easeOut(duration: 0.25), value: loadedLogo != nil)
    }

    /// The detail page's compact logo height at its largest, and its wide-pane height.
    static let portraitLogoHeight: CGFloat = 138
    static let landscapeLogoHeight: CGFloat = 122

    /// Build 164: a title without an official logo, in the detail page's own title type (a heavy
    /// title with its subtitle in small capitals) and a short crimson rule, rather than plain text.
    private func fallbackTitle(isLandscape: Bool) -> some View {
        let parts = PhoneHeroMetadata.splitTitle(content.title)
        return VStack(spacing: 8) {
            Text(parts.primary)
                .siloScaledFont(size: isLandscape ? 36 : 32, weight: .heavy, relativeTo: .largeTitle)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            if let subtitle = parts.subtitle {
                Text(subtitle.uppercased())
                    .siloScaledFont(size: 13, weight: .heavy, relativeTo: .footnote)
                    .tracking(1.2)
                    .foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            Capsule()
                .fill(LinearGradient(colors: [KyroSignature.crimson, KyroSignature.crimsonDeep],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: 44, height: 3)
                .padding(.top, 2)
                .accessibilityHidden(true)
        }
        .shadow(color: .black.opacity(0.6), radius: 10)
        .frame(maxWidth: isLandscape ? 520 : .infinity)
        .padding(.horizontal, 32)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .combine)
    }

    private var cancelButton: some View {
        Button(action: onCancel) {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: SiloTheme.topBarIconHitSize, height: SiloTheme.topBarIconHitSize)
        }
        .buttonStyle(MobilePlayerGlassButtonStyle())
        .accessibilityLabel("Cancel playback")
        .accessibilityIdentifier("player.cinematicCancel")
        .padding(.horizontal)
        .padding(.top)
    }

    // MARK: Loading

    private func backdropRequest(for size: CGSize) -> ImageRequest? {
        guard let value = content.backdropURL, let url = URL(string: value) else { return nil }
        return PosterImageCache.displayRequest(url: url, pointSize: size, scale: displayScale, priority: .low)
    }

    /// A decode of the backdrop already in memory (the detail hero's, a card's): the closest at
    /// least `size`, else the largest smaller one, which stands in while the full one loads.
    private func cachedBackdropVariant(for size: CGSize) -> (image: UIImage, isSufficient: Bool)? {
        guard let value = content.backdropURL, let url = URL(string: value) else { return nil }
        let pixels = CGSize(width: size.width * displayScale, height: size.height * displayScale)
        return PosterImageCache.cachedVariant(of: url, for: pixels)
    }

    private func cachedBackdrop(for size: CGSize) -> UIImage? { cachedBackdropVariant(for: size)?.image }

    /// The box a logo decodes to: the largest the screen draws it, in either orientation.
    private static let logoPointBox = CGSize(width: 400, height: 180)

    /// A decode of the logo already in memory (the detail page or a marquee drew it).
    private var cachedLogo: UIImage? {
        guard !logoFailed, let value = logoURL, let url = URL(string: value) else { return nil }
        let box = Self.logoPointBox
        return PosterImageCache.cachedVariant(
            of: url, for: CGSize(width: box.width * displayScale, height: box.height * displayScale))?.image
    }

    private func loadBackdrop() async {
        loadedBackdrop = nil
        let screen = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds.size }.first ?? CGSize(width: 430, height: 932)
        if let cached = cachedBackdropVariant(for: screen) {
            loadedBackdrop = cached.image
            if cached.isSufficient { return }
        }
        // Disk cache first (any earlier decode size), the network only for art never fetched.
        guard let request = backdropRequest(for: screen),
              let image = try? await ImagePipeline.shared.image(for: request),
              !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) { loadedBackdrop = image }
    }

    /// The logo the opening screen passed, else the one looked up for this item (Build 164).
    private var logoURL: String? { content.logoURL ?? lookedUpLogoURL }

    private func loadLogo() async {
        loadedLogo = nil
        logoFailed = false
        lookedUpLogoURL = nil
        if content.logoURL == nil, let lookupId = content.logoLookupId {
            // One metadata read (shared with any other screen asking for the same item), after
            // playback has already been asked to start. No logo means the title text stays.
            guard let found = await Self.lookUpLogo(contentId: lookupId), !Task.isCancelled else { return }
            lookedUpLogoURL = found
        }
        guard let value = logoURL, let url = URL(string: value) else { return }
        if let cached = cachedLogo {
            loadedLogo = cached
            return
        }
        guard let request = PosterImageCache.displayRequest(url: url, pointSize: Self.logoPointBox,
                                                            scale: displayScale, priority: .low) else { return }
        do {
            let image = try await ImagePipeline.shared.image(for: request)
            guard !Task.isCancelled else { return }
            loadedLogo = image
        } catch {
            // The title text stands in for a missing or broken logo.
            logoFailed = true
        }
    }

    /// The item's official logo, or for an episode without one, its series' logo.
    private static func lookUpLogo(contentId: String) async -> String? {
        guard let detail = try? await MetadataRequestPool.shared.itemDetail(contentId: contentId) else { return nil }
        if let logo = detail.logoUrl, !logo.isEmpty { return logo }
        guard SiloMediaType.isEpisode(detail.type), let seriesId = detail.seriesId, !seriesId.isEmpty,
              seriesId != contentId,
              let series = try? await MetadataRequestPool.shared.itemDetail(contentId: seriesId),
              let logo = series.logoUrl, !logo.isEmpty else { return nil }
        return logo
    }
}
#endif
