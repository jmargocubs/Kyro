#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import Foundation
import Observation

@MainActor @Observable
final class KyroPodcastRecommendationControls {
    static let shared = KyroPodcastRecommendationControls()
    private(set) var dismissed: Set<String> = []
    private(set) var revision = 0
    var problem: String?
    @ObservationIgnored private var rows: [[String]] = []
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var didLoad = false

    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("KyroPodcastDiscoveryPrivacy", isDirectory: true)) {
        self.directory = directory
    }

    private var file: URL { directory.appendingPathComponent("Dismissed.json") }

    func loadIfNeeded() {
        guard !didLoad else { return }
        didLoad = true
        if let data = try? Data(contentsOf: file), data.count < 128_000,
           let loaded = try? JSONDecoder().decode([[String]].self, from: data) {
            rows = Array(loaded.suffix(512))
            dismissed = Set(rows.joined())
        }
    }

    func refresh() { revision = (revision + 1) % 10_000 }

    /// Build 153: the last result per region, in memory only, so Discover keeps
    /// its shelves while switching sections. Never written to disk.
    @ObservationIgnored private var latestResult: (region: String, result: PodcastRecommendationResult)?

    func latest(for region: String) -> PodcastRecommendationResult? {
        latestResult.flatMap { $0.region == region ? $0.result : nil }
    }

    func remember(_ result: PodcastRecommendationResult, region: String) { latestResult = (region, result) }

    func dismiss(_ candidate: PodcastRecommendationCandidate) {
        loadIfNeeded()
        guard dismissed.isDisjoint(with: candidate.dismissalKeys) else { return }
        save(Array((rows + [candidate.dismissalKeys.sorted()]).suffix(512)))
    }

    func reset() {
        loadIfNeeded()
        guard !dismissed.isEmpty else { return }
        save([])
    }

    private func save(_ value: [[String]]) {
        do {
            var folder = directory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var resources = URLResourceValues()
            resources.isExcludedFromBackup = true
            try folder.setResourceValues(resources)
            try JSONEncoder().encode(value).write(to: file, options: .atomic)
            rows = value
            dismissed = Set(value.joined())
            problem = nil
        } catch {
            problem = "Kyro couldn’t save your recommendation preferences on this device."
        }
    }
}

/// Private inputs and ranked outputs exist only in memory. Files maintained by
/// the catalogue contain only public Apple metadata.
actor PodcastRecommendationService {
    static let shared = PodcastRecommendationService()
    static let profileMaxAge: TimeInterval = 10 * 60

    private struct RankedKey: Equatable {
        let input: PodcastRecommendationInput
        let activity: [String: PodcastActivityAffinity]
        let visible: Set<PodcastDiscoverSection>
        let dismissed: Set<String>
        let pool: PodcastRecommendationCatalog.Snapshot
        let day: Int
        let revision: Int
    }

    private let catalog: PodcastRecommendationCatalog
    private let activity: PodcastActivityStore
    private var measured: [String: PodcastActivityAffinity] = [:]
    private var checked: Date?
    private var checkedRevision: Int?
    private var last: (RankedKey, PodcastRecommendationResult)?

    init(catalog: PodcastRecommendationCatalog = .shared, activity: PodcastActivityStore = .shared) {
        self.catalog = catalog
        self.activity = activity
    }

    static func sections(enabled: Bool, visible: [PodcastDiscoverSection]) -> Set<PodcastDiscoverSection> {
        enabled ? Set(visible.filter(\.personalized)) : []
    }

    func recommendations(country: String, input: PodcastRecommendationInput, active: Set<PodcastDiscoverSection>,
                         dismissed: Set<String>, revision: Int, now: Date = Date()) async throws -> PodcastRecommendationResult {
        guard !active.isEmpty else { return .init() }
        try Task.checkCancellation()
        if checkedRevision != revision || !PodcastRecommendationCatalog.fresh(checked, for: Self.profileMaxAge, now: now) {
            if let evidence = try? await activity.discoveryAffinity(now: now) { measured = evidence }
            try Task.checkCancellation()
            checked = now
            checkedRevision = revision
        }
        // Build 153: the strongest local genres steer which public charts are sampled.
        let interests = PodcastRecommendationRanker.interests(input: input, activity: measured, now: now)
        let pool = try await catalog.snapshot(country: country, allowRefresh: Self.needsCandidates(active, input: input, activity: measured),
                                              preferred: interests)
        try Task.checkCancellation()
        let key = RankedKey(input: input, activity: measured, visible: active, dismissed: dismissed, pool: pool,
                            day: Int(now.timeIntervalSince1970 / 86400), revision: revision)
        if let last, last.0 == key { return last.1 }
        let rankedPool: [PodcastRecommendationCandidate]
        if pool.candidates.isEmpty || revision == 0 {
            rankedPool = pool.candidates
        } else {
            let shift = revision % pool.candidates.count
            rankedPool = Array(pool.candidates[shift...] + pool.candidates[..<shift])
        }
        var ranked = PodcastRecommendationRanker.rank(rankedPool, input: input, activity: measured, active: active,
                                                      dismissed: dismissed, now: now, rotation: revision)
        ranked.offline = pool.offline
        ranked.candidatesUnavailable = pool.candidates.isEmpty
        last = (key, ranked)
        return ranked
    }

    static func needsCandidates(_ sections: Set<PodcastDiscoverSection>, input: PodcastRecommendationInput,
                                activity: [String: PodcastActivityAffinity]) -> Bool {
        if !sections.isDisjoint(with: [.recommended, .discoverNew]) { return true }
        guard !sections.isDisjoint(with: [.becauseYouListen, .favoriteNetworks]) else { return false }
        return activity.values.contains { $0.days >= 2 || $0.completions >= 2 }
            || Dictionary(grouping: input.history, by: { $0.episode.showID }).values.contains { $0.count >= 3 }
    }
}
#endif
