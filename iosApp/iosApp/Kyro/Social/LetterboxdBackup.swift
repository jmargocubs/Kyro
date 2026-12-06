#if os(tvOS) || KYRO_STANDALONE_TESTS
// Marquee Experimental 4: ported from kyro/ios a0bca123 (iPhone). Keep behavior in step with the iPhone copy.
import CryptoKit
import Foundation

/// One profile's Letterboxd choices as they travel in a backup. Carries no device-local account
/// ID, activity, poster or avatar: only the roster, the user's own name and whether it is on.
struct LetterboxdBackupEntry: Codable, Equatable, Sendable {
    /// One-way fingerprints of the server and server profile that own these choices.
    var owners: [String]
    var settings: LetterboxdSettings
}

extension LetterboxdScope {
    /// Identifies this profile on any installation. Built from the server's verified ID (and its
    /// address-derived ID as a fallback) plus the server's profile ID, never the account UUID this
    /// device made up. Empty when no profile is open.
    var owners: [String] {
        guard !isTransient else { return [] }
        return LetterboxdBackup.owners(servers: [verifiedServerID, serverID], profile: profileID)
    }
}

enum LetterboxdBackup {
    static let keyPrefix = "kyro.social.letterboxd.v2."
    /// Migrated choices whose profile has not opened on this installation yet.
    static let pendingKey = "kyro.social.letterboxd.pendingRestore.v1"
    /// Profiles a migration may queue. Far above any real household.
    static let pendingLimit = 64

    static func owners(servers: [String?], profile: String?) -> [String] {
        guard let profile, !profile.isEmpty else { return [] }
        var seen = Set<String>()
        return servers.compactMap { $0 }.filter { !$0.isEmpty && seen.insert($0).inserted }.map { server in
            SHA256.hash(data: Data("kyro-letterboxd-owner-v1|\(server)|\(profile)".utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
    }

    static func isOwner(_ value: String) -> Bool {
        value.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func sameOwner(_ lhs: [String], _ rhs: [String]) -> Bool {
        !lhs.isEmpty && !Set(lhs).isDisjoint(with: rhs)
    }

    static func isBlank(_ settings: LetterboxdSettings) -> Bool {
        !settings.enabled && settings.members.isEmpty && settings.ownUsername == nil
    }

    // MARK: Merge

    /// Valid names only, each once, within the member limit. The user's own name keeps its slot.
    static func sanitized(_ settings: LetterboxdSettings) -> LetterboxdSettings {
        var result = settings
        result.ownUsername = settings.ownUsername.flatMap(LetterboxdFeed.username)
        result.members = limited(settings.members.compactMap(LetterboxdFeed.username), own: result.ownUsername)
        return result
    }

    /// Names in order of priority, deduplicated and cut at the limit counting the user's own name.
    static func limited(_ names: [String], own: String?) -> [String] {
        var roster = Set([own].compactMap { $0 })
        var seen = Set<String>()
        var kept: [String] = []
        for name in names where seen.insert(name).inserted {
            guard roster.contains(name) || roster.count < LetterboxdFeed.memberLimit else { continue }
            roster.insert(name)
            kept.append(name)
        }
        return kept.sorted()
    }

    /// What a restore leaves behind. A profile with nothing set takes the backup. Choices changed
    /// here after the backup was made are kept as they are. Otherwise the backup's on/off and own
    /// name win, and members are combined with the ones already here first, never past the limit.
    static func merge(local: LetterboxdSettings?, incoming: LetterboxdSettings) -> LetterboxdSettings {
        let incoming = sanitized(incoming)
        guard let local, !isBlank(local) else { return incoming }
        if let mine = local.modified, let theirs = incoming.modified, mine > theirs { return local }
        var result = local
        result.enabled = incoming.enabled
        result.ownUsername = incoming.ownUsername ?? local.ownUsername
        result.members = limited(local.members + incoming.members, own: result.ownUsername)
        result.modified = [local.modified, incoming.modified].compactMap { $0 }.max()
        return result
    }

    // MARK: Complete migration

    /// Every profile's choices on this installation, including any still waiting from an earlier
    /// migration. `verifiedServerID` maps a server entry ID to the server's own ID when known.
    static func exportAll(from defaults: UserDefaults,
                          verifiedServerID: (String) -> String? = { _ in nil }) -> [LetterboxdBackupEntry] {
        var current: [String: LetterboxdSettings] = [:]
        var legacy: [String: LetterboxdSettings] = [:]
        for (key, value) in defaults.dictionaryRepresentation() {
            guard let data = value as? Data,
                  let settings = try? JSONDecoder().decode(LetterboxdSettings.self, from: data) else { continue }
            if key.hasPrefix(keyPrefix) {
                current[String(key.dropFirst(keyPrefix.count))] = settings
            } else if let variant = LetterboxdSocialStore.legacyVariants.first(where: {
                key.hasPrefix("kyro.social.letterboxd.\($0).v2.")
            }) {
                let suffix = String(key.dropFirst("kyro.social.letterboxd.\(variant).v2.".count))
                if legacy[suffix] == nil { legacy[suffix] = settings }
            }
        }
        var entries: [LetterboxdBackupEntry] = []
        for (suffix, settings) in legacy.merging(current, uniquingKeysWith: { _, new in new }) {
            guard !isBlank(settings), var scope = scope(fromSuffix: suffix) else { continue }
            scope.verifiedServerID = scope.serverID.flatMap(verifiedServerID)
            guard !scope.owners.isEmpty else { continue }
            entries = adding(.init(owners: scope.owners, settings: sanitized(settings)), to: entries)
        }
        for waiting in pending(defaults) { entries = adding(waiting, to: entries) }
        return entries.sorted { $0.owners.first ?? "" < $1.owners.first ?? "" }
    }

    /// Queues the backup's choices; each profile adopts its own the next time it opens here, even
    /// if that profile has not signed in on this installation yet. Running it again changes nothing.
    static func stage(_ entries: [LetterboxdBackupEntry], into defaults: UserDefaults) {
        var queue = pending(defaults)
        for entry in entries {
            let owners = entry.owners.filter(isOwner)
            guard !owners.isEmpty else { continue }
            queue = adding(.init(owners: owners, settings: sanitized(entry.settings)), to: queue)
        }
        save(Array(queue.prefix(pendingLimit)), to: defaults)
    }

    /// Merges a waiting migration entry for these owners into the local choices and removes it
    /// from the queue. Nil when nothing waits for this profile.
    static func adoptPending(into local: LetterboxdSettings?, owners: [String],
                             defaults: UserDefaults) -> LetterboxdSettings? {
        guard !owners.isEmpty else { return nil }
        var queue = pending(defaults)
        guard let index = queue.firstIndex(where: { sameOwner($0.owners, owners) }) else { return nil }
        let entry = queue.remove(at: index)
        save(queue, to: defaults)
        return merge(local: local, incoming: entry.settings)
    }

    static func pending(_ defaults: UserDefaults) -> [LetterboxdBackupEntry] {
        defaults.data(forKey: pendingKey)
            .flatMap { try? JSONDecoder().decode([LetterboxdBackupEntry].self, from: $0) } ?? []
    }

    private static func save(_ queue: [LetterboxdBackupEntry], to defaults: UserDefaults) {
        if queue.isEmpty {
            defaults.removeObject(forKey: pendingKey)
        } else if let data = try? JSONEncoder().encode(queue) {
            defaults.set(data, forKey: pendingKey)
        }
    }

    /// One entry per profile: a second entry for the same owner merges into the first.
    private static func adding(_ entry: LetterboxdBackupEntry, to list: [LetterboxdBackupEntry]) -> [LetterboxdBackupEntry] {
        var list = list
        if let index = list.firstIndex(where: { sameOwner($0.owners, entry.owners) }) {
            list[index].settings = merge(local: list[index].settings, incoming: entry.settings)
            list[index].owners = Array(Set(list[index].owners + entry.owners)).sorted()
        } else {
            list.append(entry)
        }
        return list
    }

    /// Reverses `LetterboxdScope.storageSuffix`.
    static func scope(fromSuffix suffix: String) -> LetterboxdScope? {
        let parts = suffix.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return nil }
        var values: [String?] = []
        for part in parts {
            if part == "-" { values.append(nil); continue }
            guard let data = Data(base64Encoded: part), let text = String(data: data, encoding: .utf8) else { return nil }
            values.append(text)
        }
        return LetterboxdScope(serverID: values[0], accountID: values[1], profileID: values[2])
    }
}
#endif
