import Foundation

/// Which installable edition this process belongs to. Experimental tvOS builds install beside the
/// stable app, so everything the system shares between apps (App Group, keychain items, links)
/// must carry the edition's own name.
///
/// Read from `KyroEdition` in Info.plist rather than the bundle identifier, because signing tools
/// can rewrite the latter. The app and its Top Shelf extension are stamped with the same value.
struct AppEdition: Equatable, Sendable {
    let appGroup: String
    let keychainService: String
    let keychainGroup: String
    let urlScheme: String
    /// Only the stable edition inherits links and keychain items from builds before the rename.
    let inheritsLegacyData: Bool

    static let stable = AppEdition(
        appGroup: "group.com.cubbiestream.kyro",
        keychainService: "com.cubbiestream.kyro",
        keychainGroup: "com.cubbiestream.kyro.shared",
        urlScheme: "kyro",
        inheritsLegacyData: true
    )

    static let marqueeTV = AppEdition(
        appGroup: "group.com.cubbiestream.kyro.tvos.marquee",
        keychainService: "com.cubbiestream.kyro.tvos.marquee",
        keychainGroup: "com.cubbiestream.kyro.tvos.marquee.shared",
        urlScheme: "kyro-marquee-tv",
        inheritsLegacyData: false
    )

    static func named(_ name: String?) -> AppEdition {
        name == "marquee-tv" ? marqueeTV : stable
    }

    static let current = named(Bundle.main.object(forInfoDictionaryKey: "KyroEdition") as? String)
}
