#if os(tvOS)
import SwiftUI

/// How Series pages are laid out on this Apple TV. Settings → Appearance changes it.
enum TVSeriesLayout: String, CaseIterable, Identifiable {
    case adaptive, cinematic, split

    static let storageKey = "kyro.tv.seriesDetailLayout"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .adaptive: "Adaptive"
        case .cinematic: "Cinematic"
        case .split: "Split Screen"
        }
    }

    var summary: String {
        switch self {
        case .adaptive: "Full-screen artwork. Select Episodes to open the full episode list beside it."
        case .cinematic: "Full-screen artwork with episodes in a row along the bottom."
        case .split: "Artwork and details on the left, every episode on the right."
        }
    }

    func showsSplit(isExpanded: Bool) -> Bool {
        self == .split || (self == .adaptive && isExpanded)
    }
}

/// Series artwork, always drawn from one full-screen image. Split Screen narrows the window onto it;
/// the other layouts show the whole picture. Gradients sit only behind text.
struct TVSeriesArtwork: View {
    let url: String?
    let thumbhash: String?
    let isSplit: Bool

    static let splitWidth: CGFloat = 760

    private var size: CGSize { TVScreenLayout.referenceScreen }

    var body: some View {
        AsyncImageView(url: url ?? "", thumbhash: thumbhash, targetSize: size, contentMode: .fill)
            .frame(width: size.width, height: size.height)
            .frame(width: isSplit ? Self.splitWidth : size.width, height: size.height)
            .clipped()
            .mask {
                LinearGradient(stops: [.init(color: .white, location: isSplit ? 0.8 : 1),
                                       .init(color: isSplit ? .clear : .white, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .overlay { shades }
            .frame(width: size.width, height: size.height, alignment: .leading)
            .accessibilityHidden(true)
    }

    private var shades: some View {
        ZStack {
            // Behind the episodes along the bottom.
            LinearGradient(stops: [.init(color: .clear, location: 0.5),
                                   .init(color: .black.opacity(0.82), location: 0.74),
                                   .init(color: .black.opacity(0.92), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .opacity(isSplit ? 0 : 1)
            // Behind the title and description. The right of the picture stays clear.
            RadialGradient(colors: [.black.opacity(0.86), .black.opacity(0.6), .clear],
                           center: UnitPoint(x: 0, y: 0.52), startRadius: 120, endRadius: 1_180)
                .opacity(isSplit ? 0 : 1)
            LinearGradient(stops: [.init(color: .black.opacity(0.05), location: 0.2),
                                   .init(color: .black.opacity(0.88), location: 0.72)],
                           startPoint: .top, endPoint: .bottom)
                .mask {
                    LinearGradient(stops: [.init(color: .white, location: 0.75), .init(color: .clear, location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                }
                .opacity(isSplit ? 1 : 0)
        }
    }
}

/// Keeps the episode row's shape while a season loads.
struct TVEpisodeRailPlaceholder: View {
    let cardWidth: CGFloat
    let spacing: CGFloat

    var body: some View {
        HStack(alignment: .top, spacing: spacing) {
            ForEach(0..<5, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 18) {
                    RoundedRectangle(cornerRadius: SiloTheme.cornerRadius).fill(.white.opacity(0.10))
                        .frame(width: cardWidth, height: cardWidth * 9 / 16)
                    RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.14)).frame(width: cardWidth * 0.6, height: 22)
                }
            }
        }
        .padding(.vertical, 12)
        .accessibilityElement()
        .accessibilityLabel("Loading episodes")
    }
}
#endif
