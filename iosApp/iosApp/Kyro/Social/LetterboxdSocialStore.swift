#if os(tvOS) || KYRO_STANDALONE_TESTS
// Marquee Experimental 4: ported from kyro/ios a0bca123 (iPhone). Keep behavior in step with the iPhone copy.
import Foundation
import Observation

struct LetterboxdScope: Equatable, Sendable {
    var serverID: String? = nil
    var accountID: String? = nil
    var profileID: String? = nil
    /// The server's own ID once verified. Not part of the storage key; it lets a backup find the
    /// same profile on another installation, where the server entry and account IDs differ.
    var verifiedServerID: String? = nil
    var isTransient = false

    static let guest = Self()
    static let unavailable = Self(isTransient: true)

    var storageSuffix: String {
        if self == .guest { return "guest" }
        return [serverID, accountID, profileID].map { value in
            value.map { Data($0.utf8).base64EncodedString() } ?? "-"
        }.joined(separator: ".")
    }
}

struct LetterboxdSettings: Codable, Equatable, Sendable {
    var enabled = false
    var members: [String] = []
    var ownUsername: String?
    /// When the user last changed these choices here. Older saves have none. A restore never
    /// replaces choices changed after the backup was made.
    var modified: Date? = nil
}

enum LetterboxdFeedStatus: Equatable, Sendable {
    case loaded
    case unavailable
    case moved(String)
    case temporaryError

    var message: String {
        switch self {
        case .loaded: "Public feed loaded."
        case .unavailable: "No public feed. Check the username or whether activity is public."
        case .moved(let replacement): "This feed moved. Replace this username with @\(replacement)."
        case .temporaryError: "Could not load the Letterboxd feed. Try refreshing later."
        }
    }
}

@MainActor @Observable
final class LetterboxdSocialStore {
    typealias FeedLoader = @Sendable (String) async throws -> [LetterboxdActivity]
    static let shared = LetterboxdSocialStore()

    private(set) var scope: LetterboxdScope
    private(set) var settings: LetterboxdSettings
    var members: [String] { Array(Set(settings.members + [settings.ownUsername].compactMap { $0 })).sorted() }
    private(set) var activity: [LetterboxdActivity] = []
    private(set) var posterFallbacks: [String: URL] = [:]
    private(set) var issues: [String: String] = [:]
    private(set) var feedStatus: [String: LetterboxdFeedStatus] = [:]
    private(set) var isRefreshing = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let loader: FeedLoader
    @ObservationIgnored private var loadedRoster: [String]?
    @ObservationIgnored private var refreshRevision = 0
    @ObservationIgnored private var activeLoad: Task<[Result], Never>?
    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private let now: () -> Date
    /// Feeds change a few times a day at most.
    static let reuseWindow: TimeInterval = 30 * 60

    init(defaults: UserDefaults = .standard, scope: LetterboxdScope = .guest,
         now: @escaping () -> Date = Date.init,
         source: any LetterboxdActivitySource = LetterboxdRSSSource(), loader: FeedLoader? = nil) {
        self.defaults = defaults
        self.scope = scope
        self.now = now
        self.loader = loader ?? { try await source.activity(for: $0) }
        settings = Self.read(defaults, scope)
    }

    private static func key(_ scope: LetterboxdScope) -> String {
        "kyro.social.letterboxd.v2.\(scope.storageSuffix)"
    }

    /// Where the first Letterboxd builds (a4a9871) kept one copy per build configuration. Those
    /// builds also stored sidebar and tab placement, which decoding ignores.
    nonisolated static let legacyVariants = ["personal", "public", "development"]

    static func legacyKey(_ variant: String, _ scope: LetterboxdScope) -> String {
        "kyro.social.letterboxd.\(variant).v2.\(scope.storageSuffix)"
    }

    private static func read(_ defaults: UserDefaults, _ scope: LetterboxdScope) -> LetterboxdSettings {
        guard !scope.isTransient else { return .init() }
        func decode(_ key: String) -> LetterboxdSettings? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(LetterboxdSettings.self, from: $0) }
        }
        var settings: LetterboxdSettings?
        if defaults.object(forKey: key(scope)) != nil {
            settings = decode(key(scope)) ?? .init()
        } else {
            // Adopt an earlier build's choices once, and leave its copy where it is.
            for variant in legacyVariants {
                guard let legacy = decode(legacyKey(variant, scope)) else { continue }
                if let data = try? JSONEncoder().encode(legacy) { defaults.set(data, forKey: key(scope)) }
                settings = legacy
                break
            }
        }
        // A migration from another installation waits until its profile opens here.
        if let restored = LetterboxdBackup.adoptPending(into: settings, owners: scope.owners, defaults: defaults) {
            if let data = try? JSONEncoder().encode(restored) { defaults.set(data, forKey: key(scope)) }
            settings = restored
        }
        return settings ?? .init()
    }

    func selectScope(_ scope: LetterboxdScope) {
        guard self.scope != scope else { return }
        clearSnapshot()
        self.scope = scope
        settings = Self.read(defaults, scope)
    }

    func update(_ edit: (inout LetterboxdSettings) -> Void) {
        guard !scope.isTransient else { return }
        var next = settings
        edit(&next)
        guard next != settings else { return }
        next.modified = now()
        replace(with: next)
    }

    /// Writes restored choices for the open profile as they are, keeping their change date.
    /// Returns false when no profile is open.
    @discardableResult
    func restore(_ restored: LetterboxdSettings) -> Bool {
        guard !scope.isTransient else { return false }
        replace(with: restored)
        return true
    }

    private func replace(with next: LetterboxdSettings) {
        let oldMembers = members
        settings = next
        if !settings.enabled { clearSnapshot() }
        if oldMembers != members {
            cancelRefresh()
            let allowed = Set(members)
            activity.removeAll { !allowed.contains($0.member) }
            issues = issues.filter { allowed.contains($0.key) }
            feedStatus = feedStatus.filter { allowed.contains($0.key) }
            loadedRoster = nil
            indexPosters()
        }
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Self.key(scope)) }
    }

    func add(_ input: String) -> String? {
        let tokens = input.split { $0.isWhitespace || $0 == "," || $0 == ";" }
        guard !tokens.isEmpty, tokens.allSatisfy({ LetterboxdFeed.profileName(String($0)) != nil }) else {
            return "Use usernames or public Letterboxd profile URLs, separated by spaces, commas, or new lines."
        }
        let names = Set(tokens.compactMap { LetterboxdFeed.profileName(String($0)) })
        let roster = Set(settings.members).union(names)
        guard roster != Set(settings.members) else { return "These members are already selected." }
        guard roster.union([settings.ownUsername].compactMap { $0 }).count <= LetterboxdFeed.memberLimit else {
            return "You can select up to 24 members, including your own username."
        }
        update { $0.members = roster.sorted() }
        return nil
    }

    func setOwnUsername(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = LetterboxdFeed.profileName(value)
        guard value.isEmpty || name != nil else { return "Enter a username or public profile URL." }
        guard Set(settings.members + [name].compactMap { $0 }).count <= LetterboxdFeed.memberLimit else {
            return "Remove a selected member before adding your username."
        }
        update { $0.ownUsername = name }
        return nil
    }

    func remove(_ name: String) { update { $0.members.removeAll { $0 == name } } }

    /// Whether anything of Letterboxd shows at all. Off until the user turns it on and picks members.
    var isInUse: Bool { settings.enabled && !members.isEmpty }

    /// For a page that shows activity. Does nothing while the last load is recent.
    func refreshIfNeeded() async {
        guard isInUse else { return }
        if loadedRoster == members, let loadedAt, now().timeIntervalSince(loadedAt) < Self.reuseWindow { return }
        await refresh()
    }

    /// Ratings and reviews of one film, newest first, one per member.
    func opinions(onMovie tmdbID: Int) -> [LetterboxdActivity] {
        guard settings.enabled else { return [] }
        var seen: Set<String> = []
        return activity.filter {
            $0.tmdbID == tmdbID && ($0.review != nil || $0.rating != nil) && seen.insert($0.member).inserted
        }
    }

    /// Each film once, as last logged.
    func recentFilms(limit: Int) -> [LetterboxdActivity] {
        guard settings.enabled else { return [] }
        var seen: Set<String> = []
        return Array(activity.filter { seen.insert($0.filmKey).inserted }.prefix(limit))
    }

    private func clearSnapshot() {
        feedStatus = [:]
        cancelRefresh()
        activity.removeAll()
        posterFallbacks.removeAll()
        issues.removeAll()
        loadedRoster = nil
        loadedAt = nil
    }

    private func cancelRefresh() {
        refreshRevision += 1
        activeLoad?.cancel()
        activeLoad = nil
        isRefreshing = false
    }

    private func indexPosters() {
        posterFallbacks = Dictionary(activity.compactMap { entry in
            entry.poster.map { (entry.filmKey, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    func refresh() async {
        guard settings.enabled, !isRefreshing else { return }
        isRefreshing = true
        let snapshot = members
        let revision = refreshRevision
        let loader = self.loader
        let load = Task { await Self.load(snapshot, loader: loader) }
        activeLoad = load
        let results = await load.value
        // The shared snapshot can finish after the initiating view disappears,
        // but never after disabling or switching owners/rosters.
        guard revision == refreshRevision else { return }
        activeLoad = nil
        isRefreshing = false
        activity = LetterboxdActivity.timeline(results.flatMap(\.activity))
        indexPosters()
        issues = Dictionary(uniqueKeysWithValues: results.compactMap { result in
            result.status == .loaded ? nil : (result.member, result.status.message)
        })
        feedStatus = Dictionary(uniqueKeysWithValues: results.map { ($0.member, $0.status) })
        loadedRoster = snapshot
        loadedAt = now()
    }

    private struct Result: Sendable {
        let member: String
        let activity: [LetterboxdActivity]
        let status: LetterboxdFeedStatus
    }

    private nonisolated static func load(_ members: [String], loader: @escaping FeedLoader) async -> [Result] {
        await withTaskGroup(of: Result.self) { group in
            var pending = members.makeIterator()
            for _ in 0..<3 {
                if let name = pending.next() { _ = group.addTaskUnlessCancelled { await fetch(name, loader: loader) } }
            }
            var results: [Result] = []
            while let result = await group.next() {
                results.append(result)
                if let name = pending.next() { _ = group.addTaskUnlessCancelled { await fetch(name, loader: loader) } }
            }
            return results
        }
    }

    private nonisolated static func fetch(_ name: String, loader: FeedLoader) async -> Result {
        do {
            return Result(member: name, activity: try await loader(name), status: .loaded)
        } catch {
            let status: LetterboxdFeedStatus
            switch error {
            case LetterboxdFeedError.unavailable: status = .unavailable
            case LetterboxdFeedError.renamed(let replacement): status = .moved(replacement)
            default: status = .temporaryError
            }
            return Result(member: name, activity: [], status: status)
        }
    }
}
#endif
