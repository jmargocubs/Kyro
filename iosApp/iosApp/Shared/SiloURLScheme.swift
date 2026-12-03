import Foundation

/// Preserve the Labs namespace if a sideload signer remaps the bundle ID.
enum KyroInstallationIdentity {
    static let labsBundle = "com.cubbiestream.kyro.labs"
    static func isLabsBundle(_ identifier: String?) -> Bool {
        identifier == labsBundle || identifier?.hasPrefix(labsBundle + ".") == true
    }
    static let isLabs = (Bundle.main.object(forInfoDictionaryKey: "KyroInstallationClass") as? String) == "Labs"
        || isLabsBundle(Bundle.main.bundleIdentifier)
    static let keychainService = isLabs ? "com.cubbiestream.kyrolabs" : "com.cubbiestream.kyro"
    static let appGroup = "group." + keychainService
    static let keychainSuffix = keychainService + ".shared"
}

/// The app's custom URL scheme, shared with the Android clients and the
/// server's web pages.
///
/// Silo servers are self-hosted on arbitrary domains, so universal links
/// cannot reach the app; `kyro://` is the one route in that works for every
/// deployment. Links that name a server carry it as a `server` query item.
///
/// Builds before the rename emitted `continuum://`, and the system may still
/// hold such links (Top Shelf items, delivered notifications, Live
/// Activities), so that scheme stays registered and is accepted as an alias.
enum SiloURLScheme {
    static let current = KyroInstallationIdentity.isLabs ? "kyrolabs" : "kyro"
    static let legacy = "silo"

    static func isAppURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == current || (!KyroInstallationIdentity.isLabs && scheme == legacy)
    }
}
