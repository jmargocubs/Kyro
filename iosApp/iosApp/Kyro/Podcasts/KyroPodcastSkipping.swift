#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import CryptoKit
import Foundation
import Observation

// Build 145: opt-in segment skipping during playback. Audio files, durations,
// chapters and saved positions are never changed; Kyro only seeks.
//
// Sources, in order of trust:
// 1. Chapters inside the audio file (they travel with that exact audio).
// 2. Podcasting 2.0 chapters JSON from the feed, only when every chapter fits
//    inside the episode's actual duration.
// 3. Segments the listener marked. Build 146: skipped automatically only on
//    audio known to be the same: the identical downloaded file, or the playback
//    they were marked in. A matching duration alone only offers a Skip button,
//    because replaced dynamic ads can keep the length.
// Plus per-show intro and outro lengths.

enum PodcastSegmentKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case ad, sponsor, promotion
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ad: "Advertisements"
        case .sponsor: "Sponsor Reads"
        case .promotion: "Promotions"
        }
    }
    var noticeTitle: String {
        switch self {
        case .ad: "Ad"
        case .sponsor: "Sponsor"
        case .promotion: "Promotion"
        }
    }
}

enum PodcastSegmentSource: String, Codable, Sendable { case embeddedChapter, feedChapter, manual }

struct PodcastSkipSegment: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var start: Double
    var end: Double
    var kind: PodcastSegmentKind
    var source: PodcastSegmentSource
    var title: String

    var length: Double { end - start }
    func contains(_ position: Double) -> Bool { position >= start && position < end }
}

// MARK: - Chapter classification

enum PodcastChapterClassifier {
    static let minimumLength = 5.0
    static let maximumLength = 600.0

    /// A chapter title's segment kind, by whole words. "Adam" or "Bad Blood"
    /// never match; "Ad Break", "Sponsor", "Sponsored by", "Promo" do.
    static func kind(title: String) -> PodcastSegmentKind? {
        let words = title.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let set = Set(words)
        if !set.isDisjoint(with: ["sponsor", "sponsors", "sponsored", "sponsorship"]) { return .sponsor }
        if !set.isDisjoint(with: ["ad", "ads", "advert", "adverts", "advertisement", "advertisements", "advertising",
                                  "commercial", "commercials", "midroll", "preroll", "postroll"]) { return .ad }
        if words.joined(separator: " ").contains("mid roll") || words.joined(separator: " ").contains("pre roll") { return .ad }
        if !set.isDisjoint(with: ["promo", "promos", "promotion", "promotions", "promotional"]) { return .promotion }
        return nil
    }

    struct Chapter: Equatable, Sendable {
        var start: Double
        var title: String
        var end: Double?
    }

    /// Skippable segments with trustworthy boundaries: a start and an end
    /// (explicit, or the next chapter's start), 5 s to 10 min long, inside
    /// the episode. Feed chapters are rejected entirely when any chapter falls
    /// outside the actual duration, a sign of a different audio version.
    static func segments(_ chapters: [Chapter], duration: Double, source: PodcastSegmentSource) -> [PodcastSkipSegment] {
        guard duration > 0, duration.isFinite else { return [] }
        let sorted = chapters.filter { $0.start.isFinite && $0.start >= 0 }.sorted { $0.start < $1.start }
        if source == .feedChapter, sorted.contains(where: { $0.start >= duration || ($0.end ?? 0) > duration + 1 }) { return [] }
        var result: [PodcastSkipSegment] = []
        for (index, chapter) in sorted.enumerated() {
            guard let kind = kind(title: chapter.title) else { continue }
            let nextStart = index + 1 < sorted.count ? sorted[index + 1].start : nil
            guard let end = chapter.end ?? nextStart else { continue }
            let clipped = min(end, duration)
            let length = clipped - chapter.start
            guard (minimumLength...maximumLength).contains(length) else { continue }
            result.append(.init(id: "\(source.rawValue):\(Int(chapter.start * 10))", start: chapter.start, end: clipped,
                                kind: kind, source: source, title: chapter.title))
        }
        return result
    }
}

// MARK: - Skip decisions

enum PodcastSkipAction: Equatable, Sendable {
    case none
    case skip(PodcastSkipSegment)
    case finish
}

struct PodcastSkipPolicy: Equatable, Sendable {
    var segmentsEnabled = false
    var kinds: Set<PodcastSegmentKind> = [.ad, .sponsor]
    var intro: Double = 0
    var outro: Double = 0

    /// Intro and outro apply only to episodes long enough to have both and a
    /// minute of content.
    func trimsEnds(duration: Double) -> Bool { duration > intro + outro + 60 }

    /// Where a fresh start should begin: past the intro, unless resuming later.
    func startPosition(resume: Double, duration: Double) -> Double? {
        guard intro > 0, duration > 0, trimsEnds(duration: duration), resume < intro else { return nil }
        return intro
    }

    /// The action at `position`. `suppressed` segments are ones the listener
    /// returned to (Undo or a manual seek); `outroSuppressed` after seeking
    /// into the outro on purpose.
    func action(at position: Double, duration: Double, segments: [PodcastSkipSegment],
                suppressed: Set<String>, outroSuppressed: Bool) -> PodcastSkipAction {
        if segmentsEnabled, let segment = segments.first(where: {
            kinds.contains($0.kind) && !suppressed.contains($0.id) && $0.contains(position) && $0.end - position > 1
        }) { return .skip(segment) }
        if outro > 0, !outroSuppressed, duration > 0, trimsEnds(duration: duration), position >= duration - outro,
           position < duration - 0.5 { return .finish }
        return .none
    }

    /// Segments to suppress when the listener seeks to `position` by hand.
    static func suppressedBySeek(to position: Double, segments: [PodcastSkipSegment]) -> Set<String> {
        Set(segments.filter { $0.contains(position) }.map(\.id))
    }
}

/// "Skipped Ad · Undo", shown briefly after a skip.
struct PodcastSkipNotice: Equatable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    /// Where Undo returns to.
    var undo: Double
    var segmentID: String?
    /// Media seconds skipped.
    var saved: Double
    /// An unverified mark: nothing was skipped, and the button skips to `undo`.
    var offer = false
}

/// Ad, sponsor and promotion segments skipped since Kyro opened.
struct PodcastSkipTally: Equatable, Sendable {
    var chapters = 0
    var marked = 0
    var undone = 0

    mutating func skipped(_ source: PodcastSegmentSource) {
        if source == .manual { marked += 1 } else { chapters += 1 }
    }
}

// MARK: - Manual segments

enum PodcastMarkTrust: Equatable, Sendable { case verified, unverified, otherVersion }

enum PodcastAudioIdentity {
    /// SHA-256 of a downloaded file, read in 1 MB pieces. Call off the main thread.
    static func fingerprint(file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        do {
            while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
        } catch { return nil }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

struct PodcastMarkedSegment: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var start: Double
    var end: Double
    var kind: PodcastSegmentKind = .ad
    /// The duration of the audio version the segment was marked on.
    var versionDuration: Double
    /// Content fingerprint of the downloaded file it was marked or confirmed
    /// on; nil for marks made on a stream and for Build 145 marks.
    var audioID: String?

    static let versionTolerance = 1.5

    /// Same length: necessary, but not proof of the same audio.
    func matches(duration: Double) -> Bool {
        duration > 0 && abs(duration - versionDuration) <= Self.versionTolerance
    }

    /// Whether this mark may be applied to the playing audio. `current` is the
    /// playing file's fingerprint (nil for streams); `session` holds marks made
    /// during this playback.
    func trust(duration: Double, current: String?, session: Set<UUID>) -> PodcastMarkTrust {
        guard matches(duration: duration) else { return .otherVersion }
        if session.contains(id) { return .verified }
        guard let audioID, let current else { return .unverified }
        return audioID == current ? .verified : .otherVersion
    }

    var segment: PodcastSkipSegment {
        .init(id: "manual:\(id.uuidString)", start: start, end: end, kind: kind, source: .manual, title: "Marked \(kind.noticeTitle)")
    }
}

@MainActor @Observable
final class KyroPodcastSegmentStore {
    static let shared = KyroPodcastSegmentStore()
    static let key = "kyrox.podcasts.segments.v1"
    static let maxEpisodes = 500
    static let maxPerEpisode = 20

    private(set) var marked: [String: [PodcastMarkedSegment]]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        marked = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: [PodcastMarkedSegment]].self, from: $0) } ?? [:]
    }

    /// Marks made on audio of this length. Only `trust` says which may skip.
    func segments(for episodeID: String, duration: Double) -> [PodcastMarkedSegment] {
        (marked[episodeID] ?? []).filter { $0.matches(duration: duration) }
    }

    /// Marks made on audio of a different length (counted, never skipped).
    func otherVersions(for episodeID: String, duration: Double) -> [PodcastMarkedSegment] {
        (marked[episodeID] ?? []).filter { !$0.matches(duration: duration) }
    }

    @discardableResult
    func add(episodeID: String, start: Double, end: Double, duration: Double, kind: PodcastSegmentKind = .ad,
             id: UUID = UUID(), audioID: String? = nil) -> Bool {
        let lower = max(0, min(start, end)), upper = min(duration, max(start, end))
        guard duration > 0, upper - lower >= 2, upper - lower <= PodcastChapterClassifier.maximumLength,
              (marked[episodeID]?.count ?? 0) < Self.maxPerEpisode else { return false }
        if marked[episodeID] == nil, marked.count >= Self.maxEpisodes, let any = marked.keys.sorted().first { marked[any] = nil }
        marked[episodeID, default: []].append(.init(id: id, start: lower, end: upper, kind: kind,
                                                    versionDuration: duration, audioID: audioID))
        marked[episodeID]?.sort { $0.start < $1.start }
        persist()
        return true
    }

    /// Ties a mark to a downloaded file the listener marked or confirmed it on.
    func verify(episodeID: String, id: UUID, audioID: String) {
        guard let index = marked[episodeID]?.firstIndex(where: { $0.id == id }),
              marked[episodeID]?[index].audioID != audioID else { return }
        marked[episodeID]?[index].audioID = audioID
        persist()
    }

    func update(episodeID: String, id: UUID, start: Double, end: Double) {
        guard var list = marked[episodeID], let index = list.firstIndex(where: { $0.id == id }) else { return }
        let limit = list[index].versionDuration
        let lower = max(0, min(start, end)), upper = min(limit, max(start, end))
        guard upper - lower >= 2 else { return }
        list[index].start = lower
        list[index].end = upper
        marked[episodeID] = list.sorted { $0.start < $1.start }
        persist()
    }

    func remove(episodeID: String, id: UUID) {
        marked[episodeID]?.removeAll { $0.id == id }
        if marked[episodeID]?.isEmpty == true { marked[episodeID] = nil }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(marked) { defaults.set(data, forKey: Self.key) }
    }
}
#endif
