#if os(iOS) || KYRO_STANDALONE_TESTS
import Foundation

/// Build 159: one identity per Radio source, used by the Music Sources cards,
/// source page headers and station artwork fallbacks. Official logos are
/// bundled in `ThirdPartyLogos.xcassets` (provenance in its README); a
/// source without one shows its own logo address, or initials.
enum KyroRadioSourceBrand: Equatable, Sendable {
    case internetRadio
    case iHeartRadio
    case music(KyroMusicCollection)
    /// A custom M3U source without a recognised brand.
    case custom(name: String, logo: URL?)

    /// Recognises iHeartRadio by the source's name or feed address; nothing else
    /// is guessed. Any other source keeps the name and logo it was given.
    static func custom(name: String, playlist: URL?, logo: URL?) -> Self {
        let feed = ((playlist?.host ?? "") + (playlist?.path ?? "")).lowercased()
        let folded = name.lowercased().replacingOccurrences(of: " ", with: "")
        if folded.contains("iheart") || feed.contains("iheart") { return .iHeartRadio }
        return .custom(name: name, logo: logo)
    }

    /// The bundled logo, if the brand has one.
    var assetName: String? {
        switch self {
        case .internetRadio: "RadioLogoRadioBrowser"
        case .iHeartRadio: "RadioLogoIHeartRadio"
        case .music(.siriusXM): "RadioLogoSiriusXM"
        case .music(.musicChoice): "RadioLogoMusicChoice"
        case .music, .custom: nil
        }
    }

    var title: String {
        switch self {
        case .internetRadio: "Internet Radio"
        case .iHeartRadio: "iHeartRadio"
        case .music(let collection): collection.title
        case .custom(let name, _): name
        }
    }

    /// Up to two letters for a source with no logo.
    var initials: String {
        let words = title.split { !$0.isLetter && !$0.isNumber }
        let letters = words.prefix(2).compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? "R" : letters.uppercased()
    }

    /// A white plate behind logos drawn for light backgrounds.
    var usesLightPlate: Bool {
        switch self {
        case .iHeartRadio, .music(.siriusXM): true
        default: false
        }
    }
}
#endif

#if os(iOS)
import NukeUI
import SwiftUI

/// A Music Sources card: the existing rounded square, with the provider's own
/// logo in place of a symbol.
struct KyroRadioSourceCover: View {
    let brand: KyroRadioSourceBrand
    var size: CGFloat = 132

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size / 6, style: .continuous)
        ZStack {
            if brand.usesLightPlate {
                shape.fill(Color.white)
            } else {
                KyroMusicSourceCover(style: style, showsSymbol: false, size: size)
            }
            logo
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(KyroSignature.border))
        .accessibilityHidden(true)
    }

    private var style: KyroMusicSourceArtwork {
        switch brand {
        case .internetRadio, .custom: .style(for: nil)
        case .iHeartRadio: .init(highlight: 0xC6002B, shadow: 0x3A0010, accent: 0xFFB3C1, symbol: "heart")
        case .music(let collection): .style(for: collection)
        }
    }

    @ViewBuilder
    private var logo: some View {
        if let asset = brand.assetName {
            if brand == .internetRadio {
                Image(asset).resizable().scaledToFit()
                    .padding(size * 0.12)
                    .background(Color.white, in: Circle())
                    .frame(width: size * 0.66, height: size * 0.66)
            } else {
                Image(asset).resizable().scaledToFit()
                    .padding(.horizontal, size * 0.11)
                    .frame(width: size, height: size * 0.6)
            }
        } else if case .custom(_, let url?) = brand {
            LazyImage(url: url) { state in
                if let image = state.image { image.resizable().scaledToFit().padding(size * 0.14) } else { initials }
            }
        } else if case .music(let collection) = brand {
            Image(systemName: collection.symbol)
                .font(.system(size: size * 0.32, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
        } else {
            initials
        }
    }

    private var initials: some View {
        Text(brand.initials)
            .font(.system(size: size * 0.3, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size * 0.6, height: size * 0.6)
            .background(.black.opacity(0.22), in: .circle)
    }
}

/// The same identity small, for source page headers.
struct KyroRadioSourceBadge: View {
    let brand: KyroRadioSourceBrand
    var size: CGFloat = 56

    var body: some View {
        KyroRadioSourceCover(brand: brand, size: size)
    }
}
#endif
