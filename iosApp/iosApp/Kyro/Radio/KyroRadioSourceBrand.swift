#if os(tvOS) || KYRO_STANDALONE_TESTS
// Marquee Experimental 4: ported from kyro/ios a0bca123 (iPhone). Keep behavior in step with the iPhone copy.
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
