#if os(iOS) || KYRO_WIDGET_HOST_TESTS
import Foundation
import CryptoKit

enum KyroWidgetKind: String, CaseIterable {
    case continueListening, newReleases, upNext, statistics, favorites, recentRadio, radio
    /// Build 153: navigation only, like the Radio Launcher. No personal data.
    case podcastLauncher

    /// Launchers never read the shared snapshot.
    var isLauncher: Bool { self == .radio || self == .podcastLauncher }

    var title: String {
        switch self {
        case .continueListening: "Continue Listening"
        case .newReleases: "New Releases"
        case .upNext: "Up Next"
        case .statistics: "Listening Statistics"
        case .favorites: "Favorite Stations"
        case .recentRadio: "Recently Played"
        case .radio: "Radio Launcher"
        case .podcastLauncher: "Podcast Launcher"
        }
    }

    var symbol: String {
        switch self {
        case .continueListening: "headphones"
        case .newReleases: "sparkles"
        case .upNext: "list.bullet"
        case .statistics: "chart.bar"
        case .favorites: "heart"
        case .recentRadio: "clock"
        case .radio: "radio"
        case .podcastLauncher: "headphones"
        }
    }
}
/// Widget URLs carry only fixed commands and hashed identifiers, never media URLs.
enum KyroWidgetRoute: Equatable {
    case open(KyroWidgetKind), episode(String), resume(String), station(String), collection(String)
    /// Build 153: Podcast Launcher sections.
    case podcasts(KyroWidgetPodcastSection)
    /// Build 154: Widget Settings. Carries no personal data.
    case settings

    static func token(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var url: URL {
        let path: String
        switch self {
        case .open(let kind): path = "open/" + kind.rawValue
        case .episode(let id): path = "episode/" + id
        case .resume(let id): path = "resume/" + id
        case .station(let id): path = "station/" + id
        case .collection(let value): path = "collection/" + value
        case .podcasts(let section): path = "podcasts/" + section.rawValue
        case .settings: path = "settings/widgets"
        }
        return URL(string: "\(SiloURLScheme.current)://widget/v1/" + path)!
    }

    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == SiloURLScheme.current, parts.host == "widget", parts.port == nil, parts.user == nil,
              parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        let path = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        guard path.count == 4, path[0].isEmpty, path[1] == "v1" else { return nil }
        let value = String(path[3])
        if path[2] == "open", let kind = KyroWidgetKind(rawValue: value) { self = .open(kind); return }
        if path[2] == "podcasts", let section = KyroWidgetPodcastSection(rawValue: value) { self = .podcasts(section); return }
        if path[2] == "settings", value == "widgets" { self = .settings; return }
        if path[2] == "collection", (1...40).contains(value.count),
           value.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) {
            self = .collection(value); return
        }
        guard value.utf8.count == 64, value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        switch path[2] {
        case "episode": self = .episode(value)
        case "resume": self = .resume(value)
        case "station": self = .station(value)
        default: return nil
        }
    }
}

enum KyroWidgetPodcastSection: String, CaseIterable {
    case discover, library, upNext
    var title: String {
        switch self {
        case .discover: "Discover"
        case .library: "Library"
        case .upNext: "Up Next"
        }
    }
    var symbol: String {
        switch self {
        case .discover: "sparkle.magnifyingglass"
        case .library: "books.vertical"
        case .upNext: "list.bullet"
        }
    }
}

/// Build 153: why personal widgets have no data, without any personal data.
/// The app writes it beside the snapshot; the widget reads it to explain an
/// empty state honestly.
struct KyroWidgetStatus: Codable, Equatable {
    enum Sharing: String, Codable { case off, needsProfile, on }
    var sharing: Sharing
    var date: Date

    static func url(in directory: URL) -> URL { directory.appendingPathComponent("KyroWidgetStatus-v1.json") }

    static func read(from directory: URL) -> Self? {
        guard let data = try? Data(contentsOf: url(in: directory)), data.count < 4_096 else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func write(to directory: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.url(in: directory), options: .atomic)
    }
}

/// What a personal widget shows when it has no snapshot to draw.
enum KyroWidgetDiagnosis: Equatable {
    case containerUnavailable, sharingOff, needsProfile, waiting, stale, ready

    static func resolve(containerAvailable: Bool, status: KyroWidgetStatus?, snapshotDate: Date?, readable: Bool,
                        now: Date) -> Self {
        guard containerAvailable else { return .containerUnavailable }
        if readable { return .ready }
        switch status?.sharing {
        case .off?: return .sharingOff
        case .needsProfile?: return .needsProfile
        default:
            if let snapshotDate, now.timeIntervalSince(snapshotDate) >= KyroWidgetSnapshot.life { return .stale }
            return .waiting
        }
    }

    /// One line, sized for a small widget.
    var label: String {
        switch self {
        case .containerUnavailable: "Sharing Unavailable"
        case .sharingOff: "Sharing Disabled"
        case .needsProfile: "Sign In Required"
        case .waiting: "Waiting for Data"
        case .stale: "Data Out of Date"
        case .ready: "Personal Data Available"
        }
    }

    var message: String { label }
    var title: String { label }

    var symbol: String {
        switch self {
        case .containerUnavailable: "externaldrive.badge.xmark"
        case .sharingOff: "lock"
        case .needsProfile: "person.crop.circle.badge.questionmark"
        case .waiting: "hourglass"
        case .stale: "clock.arrow.circlepath"
        case .ready: "checkmark.circle"
        }
    }

    /// Sharing problems open Widget Settings. Every other empty state opens Kyro.
    var opensSettings: Bool { self == .containerUnavailable || self == .sharingOff }
    var actionTitle: String { opensSettings ? "Widget Settings" : "Open Kyro" }
}

/// Build 154: the shared container follows the group this process was actually
/// signed for. Feather and other re-signers replace the unsigned binary's
/// entitlements with the provisioning profile's. A remapped Kyro group still
/// works; a profile that authorizes no Kyro group cannot be repaired in the app.
enum KyroWidgetContainer {
    static let canonical = KyroInstallationIdentity.appGroup
    static let entitlementKey = "com.apple.security.application-groups"

    static func isKyroGroup(_ value: String) -> Bool {
        if KyroInstallationIdentity.isLabs { return value == canonical }
        guard value == canonical || value.contains("com.cubbiestream.kyro") else { return false }
        guard value.hasPrefix("group."), (12...160).contains(value.count), !value.contains("..") else { return false }
        return value.unicodeScalars.allSatisfy { groupID.contains($0) }
    }

    /// Groups to try, canonical first. `signature` is nil when the binary has
    /// no code signature to read; an empty array means it was signed without
    /// a Kyro App Group.
    static func candidateGroups(profile: [String], signature: [String]?) -> [String] {
        let profileGroups = unique(profile.filter(isKyroGroup))
        let alternates: [String]
        if let signature {
            let signed = unique(signature.filter(isKyroGroup))
            if signed.isEmpty { alternates = [] }
            else if profileGroups.isEmpty { alternates = signed }
            else { alternates = signed.filter { profileGroups.contains($0) } }
        } else {
            alternates = profileGroups
        }
        return unique([canonical] + alternates)
    }

    static func groups(inProvisioningProfile data: Data) -> [String] {
        guard let plist = plistDictionary(in: data),
              let entitlements = plist["Entitlements"] as? [String: Any] else { return [] }
        return groupValues(entitlements[entitlementKey]).filter(isKyroGroup)
    }

    static func groups(inEntitlementsBlob data: Data) -> [String] {
        if let plist = plistDictionary(in: data), !plist.isEmpty {
            let values = groupValues(plist[entitlementKey])
            if !values.isEmpty || plist[entitlementKey] != nil { return values.filter(isKyroGroup) }
        }
        return utf8Groups(in: data).filter(isKyroGroup)
    }

    /// Nil when the executable has no code signature. Empty when it is signed
    /// without a Kyro App Group.
    static func signedEntitlementGroups(at url: URL) -> [String]? {
        guard let blob = entitlementsBlob(at: url) else { return nil }
        return groups(inEntitlementsBlob: blob)
    }

    static func entitlementsBlob(inExecutable data: Data) -> Data? {
        guard let range = entitlementsRange(in: data) else { return nil }
        return data.subdata(in: range)
    }

    private static let groupID = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private static func groupValues(_ raw: Any?) -> [String] {
        if let list = raw as? [String] { return list }
        if let list = raw as? [Any] { return list.compactMap { $0 as? String } }
        if let one = raw as? String { return [one] }
        return []
    }

    private static func plistDictionary(in data: Data) -> [String: Any]? {
        guard let start = data.range(of: Data("<plist".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let slice = data.subdata(in: start.lowerBound..<end.upperBound)
        return try? PropertyListSerialization.propertyList(from: slice, options: [], format: nil) as? [String: Any]
    }

    private static func utf8Groups(in data: Data) -> [String] {
        let bytes = [UInt8](data)
        let prefix = Array("group.".utf8)
        var found: [String] = []
        var index = 0
        while index + prefix.count < bytes.count {
            if Array(bytes[index..<index + prefix.count]) == prefix {
                var end = index + prefix.count
                while end < bytes.count, let scalar = UnicodeScalar(UInt32(bytes[end])), groupID.contains(scalar) { end += 1 }
                if end - index <= 160, let text = String(bytes: bytes[index..<end], encoding: .utf8) { found.append(text) }
                index = max(end, index + 1)
            } else { index += 1 }
        }
        return found
    }

    private static func entitlementsBlob(at url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let magicData = try? handle.read(upToCount: 4), magicData.count == 4, let magic = u32(magicData, 0) else { return nil }
        let slice: UInt64
        if magic == 0xBEBAFECA {
            guard let countData = try? handle.read(upToCount: 4), countData.count == 4,
                  let count = u32BE(countData, 0), count > 0, count < 8,
                  let fat = try? handle.read(upToCount: Int(count) * 20), fat.count == Int(count) * 20 else { return nil }
            var chosen: UInt32?
            for index in 0..<Int(count) {
                let cpu = u32BE(fat, index * 20) ?? 0
                let offset = u32BE(fat, index * 20 + 8) ?? 0
                if cpu == 0x0100000C { chosen = offset; break }
                if chosen == nil { chosen = offset }
            }
            guard let chosen else { return nil }
            slice = UInt64(chosen)
        } else if magic == 0xFEEDFACF {
            slice = 0
        } else { return nil }
        try? handle.seek(toOffset: slice)
        guard let mach = try? handle.read(upToCount: 32), mach.count == 32, u32(mach, 0) == 0xFEEDFACF,
              let ncmds = u32(mach, 16), let sizeofcmds = u32(mach, 20),
              ncmds < 512, sizeofcmds < 262_144, sizeofcmds >= 8,
              let commands = try? handle.read(upToCount: Int(sizeofcmds)), commands.count == Int(sizeofcmds) else { return nil }
        var cursor = 0
        var dataoff: UInt32?
        var datasize: UInt32?
        for _ in 0..<ncmds {
            guard let cmd = u32(commands, cursor), let cmdsize = u32(commands, cursor + 4), cmdsize >= 8,
                  cursor + Int(cmdsize) <= commands.count else { return nil }
            if cmd == 0x1D, cmdsize >= 16 {
                dataoff = u32(commands, cursor + 8)
                datasize = u32(commands, cursor + 12)
                break
            }
            cursor += Int(cmdsize)
        }
        guard let dataoff, let datasize, datasize >= 12, datasize < 8_000_000 else { return nil }
        try? handle.seek(toOffset: slice + UInt64(dataoff))
        guard let superHeader = try? handle.read(upToCount: 12), superHeader.count == 12,
              u32BE(superHeader, 0) == 0xFADE0CC0, let count = u32BE(superHeader, 8), count > 0, count < 32,
              let index = try? handle.read(upToCount: Int(count) * 8), index.count == Int(count) * 8 else { return nil }
        var blobOffset: UInt32?
        for slot in [5, 7] {
            for entry in 0..<Int(count) {
                if u32BE(index, entry * 8) == UInt32(slot) {
                    blobOffset = u32BE(index, entry * 8 + 4)
                    break
                }
            }
            if blobOffset != nil { break }
        }
        guard let blobOffset, blobOffset >= 12, blobOffset < datasize else { return nil }
        try? handle.seek(toOffset: slice + UInt64(dataoff) + UInt64(blobOffset))
        guard let blobHeader = try? handle.read(upToCount: 8), blobHeader.count == 8,
              let length = u32BE(blobHeader, 4), length >= 8, length <= 65_536, length <= datasize - blobOffset else { return nil }
        let rest = Int(length) - 8
        let payload = rest > 0 ? ((try? handle.read(upToCount: rest)) ?? Data()) : Data()
        guard payload.count == rest else { return nil }
        return blobHeader + payload
    }

    private static func entitlementsRange(in data: Data) -> Range<Int>? {
        guard let blob = signedBlobRange(in: data) else { return nil }
        return blob
    }

    private static func signedBlobRange(in data: Data) -> Range<Int>? {
        let slice: Int
        if u32(data, 0) == 0xBEBAFECA {
            guard let count = u32BE(data, 4), count > 0, count < 8 else { return nil }
            var chosen: Int?
            for index in 0..<Int(count) {
                let base = 8 + index * 20
                let cpu = u32BE(data, base) ?? 0
                let offset = Int(u32BE(data, base + 8) ?? 0)
                if cpu == 0x0100000C { chosen = offset; break }
                if chosen == nil { chosen = offset }
            }
            guard let chosen else { return nil }
            slice = chosen
        } else if u32(data, 0) == 0xFEEDFACF {
            slice = 0
        } else { return nil }
        guard u32(data, slice) == 0xFEEDFACF, let ncmds = u32(data, slice + 16), let sizeofcmds = u32(data, slice + 20),
              ncmds < 512, sizeofcmds < 262_144 else { return nil }
        var cursor = slice + 32
        let end = cursor + Int(sizeofcmds)
        guard end <= data.count else { return nil }
        var dataoff: Int?
        var datasize: Int?
        for _ in 0..<ncmds {
            guard let cmd = u32(data, cursor), let cmdsize = u32(data, cursor + 4), cmdsize >= 8,
                  cursor + Int(cmdsize) <= end else { return nil }
            if cmd == 0x1D, cmdsize >= 16 {
                dataoff = Int(u32(data, cursor + 8) ?? 0)
                datasize = Int(u32(data, cursor + 12) ?? 0)
                break
            }
            cursor += Int(cmdsize)
        }
        guard let dataoff, let datasize, datasize >= 12, slice + dataoff + datasize <= data.count else { return nil }
        let start = slice + dataoff
        guard u32BE(data, start) == 0xFADE0CC0, let count = u32BE(data, start + 8), count > 0, count < 32,
              start + 12 + Int(count) * 8 <= data.count else { return nil }
        var blobOffset: Int?
        for slot in [5, 7] {
            for entry in 0..<Int(count) {
                if u32BE(data, start + 12 + entry * 8) == UInt32(slot) {
                    blobOffset = Int(u32BE(data, start + 12 + entry * 8 + 4) ?? 0)
                    break
                }
            }
            if blobOffset != nil { break }
        }
        guard let blobOffset, blobOffset >= 12, blobOffset < datasize else { return nil }
        let blob = start + blobOffset
        guard let length = u32BE(data, blob + 4), length >= 8, blob + Int(length) <= start + datasize else { return nil }
        return blob..<blob + Int(length)
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return data.subdata(in: offset..<offset + 4).reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    private static func u32BE(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return data.subdata(in: offset..<offset + 4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
}

struct KyroWidgetSnapshot: Codable, Equatable {
    struct Item: Codable, Equatable, Identifiable {
        let id: String
        let title: String
        let subtitle: String
        var badge: String? = nil
        var artwork: Data? = nil
        var progress: Double? = nil
        var remaining: Double? = nil
    }
    struct Week: Codable, Equatable {
        let listening: Double
        let completed: Int
        let saved: Double
        let days: [Double]
        let ends: Date
    }
    var date = Date()
    var continuing: Item?
    var releases: [Item] = []
    var releaseCount = 0
    var queue: [Item] = []
    var favorites: [Item] = []
    var recent: [Item] = []
    var week: Week?

    static let group = KyroWidgetContainer.canonical
    static let life: TimeInterval = 6 * 3600
    static let minimumPublishInterval: TimeInterval = 60
    static let minimumReloadInterval: TimeInterval = 15 * 60
    static let maximumBytes = 512 * 1024

    static func url(in directory: URL) -> URL { directory.appendingPathComponent("KyroWidgetSnapshot-v1.json") }

    static func read(from directory: URL, now: Date = Date()) -> Self? {
        let file = url(in: directory)
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= maximumBytes, let data = try? Data(contentsOf: file), data.count <= maximumBytes,
              var value = try? JSONDecoder().decode(Self.self, from: data),
              (0..<life).contains(now.timeIntervalSince(value.date)) else { return nil }
        if let week = value.week, now >= week.ends { value.week = nil }
        return value
    }

    /// Build 153: when the stored snapshot was written, even if it has expired.
    static func storedDate(in directory: URL) -> Date? {
        struct Stamp: Decodable { let date: Date }
        let file = url(in: directory)
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maximumBytes,
              let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONDecoder().decode(Stamp.self, from: data))?.date
    }

    func write(to directory: URL) throws {
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        var file = Self.url(in: directory)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }

    #if os(iOS)
    /// The first Kyro App Group this process can actually open. Nil when
    /// signing removed the entitlement; that is not treated as success.
    static var container: URL? = {
        let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
            .flatMap { try? Data(contentsOf: $0, options: [.mappedIfSafe]) }
        let profileGroups = profile.map(KyroWidgetContainer.groups(inProvisioningProfile:)) ?? []
        let signature = Bundle.main.executableURL.flatMap(KyroWidgetContainer.signedEntitlementGroups(at:))
        for group in KyroWidgetContainer.candidateGroups(profile: profileGroups, signature: signature) {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
                return url
            }
        }
        return nil
    }()
    #endif
}
#endif
