import Foundation
import Observation

@MainActor @Observable
final class LetterboxdSocialStore {
    typealias FeedLoader = @Sendable (String) async throws -> [LetterboxdActivity]
    static let shared = LetterboxdSocialStore()

    private nonisolated static var rosterKey: String {
        #if KYRO_PERSONAL_BUILD
        "kyro.social.letterboxd.personal.members"
        #elseif KYRO_PUBLIC_BUILD
        "kyro.social.letterboxd.public.members"
        #else
        "kyro.social.letterboxd.development.members"
        #endif
    }

    private(set) var members: [String]
    private(set) var activity: [LetterboxdActivity] = []
    private(set) var issues: [String: String] = [:]
    private(set) var isRefreshing = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let loader: FeedLoader
    @ObservationIgnored private var loadedRoster: [String]?
    @ObservationIgnored private var refreshRevision = 0
    @ObservationIgnored private var activeLoad: Task<[Result], Never>?
    private(set) var isBackgrounded = false

    init(defaults: UserDefaults = .standard, loader: @escaping FeedLoader = { try await LetterboxdFeed.fetch($0) }) {
        self.defaults = defaults
        self.loader = loader
        members = Array(Set((defaults.stringArray(forKey: Self.rosterKey) ?? [])
            .compactMap(LetterboxdFeed.username)).sorted().prefix(LetterboxdFeed.memberLimit))
    }

    func add(_ input: String) -> String? {
        guard let name = LetterboxdFeed.username(input) else {
            return "Enter a Letterboxd username, not a profile URL."
        }
        guard !members.contains(name) else { return "@\(name) is already selected." }
        guard members.count < LetterboxdFeed.memberLimit else { return "You can select up to 24 members." }
        members = (members + [name]).sorted()
        save()
        return nil
    }

    func remove(_ name: String) {
        members.removeAll { $0 == name }
        activity.removeAll { $0.member == name }
        issues[name] = nil
        save()
    }

    private func save() { defaults.set(members, forKey: Self.rosterKey) }

    func refreshIfNeeded() async {
        guard loadedRoster != members else { return }
        await refresh()
    }

    func setBackgrounded(_ backgrounded: Bool) {
        isBackgrounded = backgrounded
        guard backgrounded else { return }
        refreshRevision += 1
        activeLoad?.cancel()
        activity.removeAll()
        issues.removeAll()
        loadedRoster = nil
    }

    func refresh() async {
        // Roster changes discard superseded results. If one happens during a
        // refresh, the running caller takes the new snapshot on completion.
        guard !isBackgrounded, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        repeat {
            let snapshot = members
            let revision = refreshRevision
            let loader = self.loader
            let load = Task { await Self.load(snapshot, loader: loader) }
            activeLoad = load
            let results = await withTaskCancellationHandler {
                await load.value
            } onCancel: {
                load.cancel()
            }
            activeLoad = nil
            guard !Task.isCancelled, !isBackgrounded else { return }
            if snapshot != members || revision != refreshRevision { continue }
            activity = LetterboxdActivity.timeline(results.flatMap(\.activity))
            issues = Dictionary(uniqueKeysWithValues: results.compactMap { result in
                result.issue.map { (result.member, $0) }
            })
            loadedRoster = snapshot
            return
        } while !Task.isCancelled
    }

    private struct Result: Sendable {
        let member: String
        let activity: [LetterboxdActivity]
        let issue: String?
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
            return Result(member: name, activity: try await loader(name), issue: nil)
        } catch {
            let message: String
            switch error {
            case LetterboxdFeedError.unavailable:
                message = "No public feed. Check the username or whether activity is public."
            case LetterboxdFeedError.renamed(let replacement):
                message = "This feed moved. Replace this username with @\(replacement)."
            case LetterboxdFeedError.invalidFeed:
                message = "Letterboxd did not return a readable feed."
            default:
                message = "Could not reach Letterboxd. Try refreshing later."
            }
            return Result(member: name, activity: [], issue: message)
        }
    }
}
