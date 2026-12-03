#if !os(tvOS)
import Foundation
import XCTest
@testable import Silo

final class LetterboxdSocialTests: XCTestCase {
    func testPublicFeedNormalizationAndResourceIsolation() throws {
        let markup = """
        <p><img src="https://a.ltrbxd.com/resized/film-poster/example.jpg?v=2&amp;size=small"/></p>
        <p>It&#039;s good.<br>Second line &amp; more.</p>
        <script>alert(1)</script><img src="https://example.test/tracker.png"/>
        <p>&lt;img src="https://example.test/other.png"&gt;</p>
        """
        let entries = try parse(
            item(id: "older", day: 1) +
            item(id: "newer", day: 2, description: markup) +
            item(id: "older", day: 1) +
            item(id: "bad", day: 3, link: "https://letterboxd.com.example.test/sample_member/film/example/") +
            "<item><title>A list, not a film</title></item>"
        )
        XCTAssertEqual(entries.map(\.id), ["sample_member:letterboxd-review-newer", "sample_member:letterboxd-review-older"])
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.title, "Example & Film")
        XCTAssertEqual(entry.tmdbID, 42)
        XCTAssertEqual(entry.rating, 3.5)
        XCTAssertTrue(entry.rewatched)
        XCTAssertEqual(entry.watched, Date(timeIntervalSince1970: 1_774_828_800))
        XCTAssertEqual(entry.displayName, "Sample Member")
        XCTAssertEqual(entry.poster?.host, "a.ltrbxd.com")
        XCTAssertEqual(entry.poster?.query, "v=2&size=small")
        let review = try XCTUnwrap(entry.review)
        XCTAssertTrue(review.contains("It's good.\nSecond line & more."))
        XCTAssertTrue(review.contains("<img")) // Literal text, not a view or resource.
        XCTAssertFalse(review.contains("alert"))
        XCTAssertFalse(review.contains("tracker"))
    }

    func testUnsafePosterAndInvalidPayload() throws {
        let entry = try XCTUnwrap(parse(item(id: "unsafe", day: 1, description:
            #"<p><img src="https://evil@a.ltrbxd.com/resized/film-poster/example.jpg"/></p><p>Review</p>"#
        )).first)
        XCTAssertNil(entry.poster)
        XCTAssertEqual(entry.review, "Review")
        XCTAssertThrowsError(try parse("<!DOCTYPE x [<!ENTITY x 'value'>]>"))
        XCTAssertThrowsError(try LetterboxdFeed.parse(Data("<html/>".utf8), member: "sample_member"))
        XCTAssertEqual(try parse("").count, 0)
    }

    func testAlternateCDNPosterAndExplicitAvatarSlot() throws {
        let markup = #"<p><img alt='Poster' src='https://a.ltrbxd.com/resized/sm/upload/aa/bb/movie-0-600-0-900-crop.jpg?v=123'/></p><p>A review.</p>"#
        let entry = try XCTUnwrap(parse(
            "<image><url>https://a.ltrbxd.com/resized/avatar/test.jpg</url></image>" +
            item(id: "alternate", day: 1, description: markup)
        ).first)
        XCTAssertEqual(entry.poster?.lastPathComponent, "movie-0-600-0-900-crop.jpg")
        XCTAssertEqual(entry.avatar?.lastPathComponent, "test.jpg")
        XCTAssertEqual(entry.review, "A review.")
        let ignoredAvatar = try XCTUnwrap(parse(
            "<image><url>https://example.test/resized/avatar/test.jpg</url></image>" +
            item(id: "ignored", day: 1, description: "<p>This review may contain spoilers. A review.</p>")
        ).first)
        XCTAssertNil(ignoredAvatar.avatar)
        XCTAssertTrue(ignoredAvatar.containsSpoilers)
    }

    func testRankingUsesDistinctMembersAndLatestRating() throws {
        let memberA = try parse(item(id: "new", day: 2, rating: "4.5") + item(id: "old", day: 1, rating: "1"))
        let memberB = try parse(item(id: "other", day: 1, rating: "3.5", tmdb: "")
            .replacingOccurrences(of: "/sample_member/", with: "/other_member/"), member: "other_member")
        let result = try XCTUnwrap(LetterboxdFilmSummary.summarize(memberA + memberB).first)
        XCTAssertEqual(result.id, "tmdb:42")
        XCTAssertEqual(result.members, 2)
        XCTAssertEqual(result.average, 4)
    }

    @MainActor
    func testRosterNormalizationAndVariantIsolation() throws {
        let suite = "LetterboxdSocialTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = LetterboxdScope(serverID: "one", accountID: "account", profileID: "viewer")
        let second = LetterboxdScope(serverID: "one", accountID: "account", profileID: "other")
        let third = LetterboxdScope(serverID: "two", accountID: "account", profileID: "viewer")
        let fourth = LetterboxdScope(serverID: "one", accountID: "different", profileID: "viewer")
        let store = LetterboxdSocialStore(defaults: defaults, scope: first, variant: "personal")
        XCTAssertTrue(store.members.isEmpty)
        XCTAssertFalse(store.settings.enabled)
        store.update { $0.enabled = true; $0.sidebarPlacement = .top; $0.tabSlot = 2 }
        XCTAssertNil(store.add(" @Sample_Member,\nhttps://letterboxd.com/Another/?ref=share ; another "))
        XCTAssertNotNil(store.add("sample_member"))
        for invalid in ["one/../two", "https://letterboxd.com/sample_member/films/",
                        "https://letterboxd.com.example.test/sample_member", "https://evil@letterboxd.com/sample_member",
                        "https://letterboxd.com/%73ample_member", "http://letterboxd.com/sample_member"] {
            XCTAssertNotNil(store.add("valid, \(invalid)"))
        }
        XCTAssertNil(store.setOwnUsername("letterboxd.com/my_profile/"))
        XCTAssertEqual(store.members, ["another", "my_profile", "sample_member"])
        let saved = store.settings
        for other in [second, third, fourth, .guest, .unavailable] {
            store.selectScope(other)
            XCTAssertEqual(store.settings, .init())
        }
        store.selectScope(first)
        XCTAssertEqual(store.settings, saved)
        XCTAssertEqual(LetterboxdSocialStore(defaults: defaults, scope: first, variant: "personal").settings, saved)
        XCTAssertEqual(LetterboxdSocialStore(defaults: defaults, scope: first, variant: "public").settings, .init())
        store.remove("sample_member")
        XCTAssertEqual(store.members, ["another", "my_profile"])
    }

    @MainActor
    func testRefreshAtSupportedRosterSizesAndReleasesSnapshot() async throws {
        for count in [1, 5, 10, 24] {
            let suite = "LetterboxdSocialTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let probe = LoadProbe()
            let store = LetterboxdSocialStore(defaults: defaults) { try await probe.fetch($0) }
            store.update { $0.enabled = true }
            for index in 0..<count { XCTAssertNil(store.add("member_\(index)")) }
            if count == 24 { XCTAssertNotNil(store.add("one_more")) }
            let start = ContinuousClock.now
            await store.refreshIfNeeded()
            XCTAssertEqual(store.activity.count, count * 50)
            XCTAssertTrue(zip(store.activity, store.activity.dropFirst()).allSatisfy { $0.published >= $1.published })
            XCTAssertEqual(Set(store.activity.map(\.id)).count, count * 50)
            XCTAssertEqual(LetterboxdFilmSummary.summarize(store.activity).count, 50)
            await store.refreshIfNeeded()
            let first = await probe.stats()
            XCTAssertEqual(first.calls, count)
            XCTAssertLessThanOrEqual(first.peak, 3)
            XCTAssertEqual(store.activity.filter { $0.tmdbID == 42 }.count, count)
            print("Synthetic roster \(count): \(store.activity.count) rows; peak \(first.peak) readers; \(start.duration(to: .now))")
            store.setBackgrounded(true)
            XCTAssertTrue(store.activity.isEmpty)
            XCTAssertTrue(store.issues.isEmpty)
            await store.refresh()
            let background = await probe.stats()
            XCTAssertEqual(background.calls, count)
            store.setBackgrounded(false)
            await store.refreshIfNeeded()
            let restored = await probe.stats()
            XCTAssertEqual(restored.calls, count * 2)
            XCTAssertEqual(store.activity.count, count * 50)
        }
    }

    @MainActor
    func testPartialFailureThenExplicitRefreshAndRemoval() async throws {
        let suite = "LetterboxdSocialTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let probe = LoadProbe()
        let store = LetterboxdSocialStore(defaults: defaults) { try await probe.fetch($0) }
        store.update { $0.enabled = true }
        for name in ["healthy", "offline", "unavailable", "renamed"] { XCTAssertNil(store.add(name)) }
        await store.refresh()
        XCTAssertEqual(Set(store.activity.map(\.member)), ["healthy"])
        XCTAssertEqual(Set(store.issues.keys), ["offline", "unavailable", "renamed"])
        XCTAssertTrue(store.issues["renamed"]?.contains("@replacement") == true)
        await store.refresh()
        XCTAssertEqual(Set(store.activity.map(\.member)), ["healthy", "offline"])
        XCTAssertNil(store.issues["offline"])
        store.remove("healthy")
        XCTAssertEqual(Set(store.activity.map(\.member)), ["offline"])
    }

    @MainActor
    func testBackgroundCancelsInFlightRefresh() async throws {
        let suite = "LetterboxdSocialTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (started, continuation) = AsyncStream<Void>.makeStream()
        let store = LetterboxdSocialStore(defaults: defaults) { _ in
            continuation.yield(())
            try await Task.sleep(for: .seconds(5))
            XCTFail("Backgrounding did not cancel the active feed")
            return []
        }
        store.update { $0.enabled = true }
        XCTAssertNil(store.add("active_member"))
        let refresh = Task { await store.refresh() }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        store.setBackgrounded(true)
        await refresh.value
        continuation.finish()
        XCTAssertTrue(store.activity.isEmpty)
        XCTAssertTrue(store.issues.isEmpty)
        XCTAssertFalse(store.isRefreshing)
    }

    @MainActor
    func testOldScopeCannotPublishAfterSwitchEvenIfProviderReturnsResults() async throws {
        let suite = "LetterboxdSocialTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (release, resume) = AsyncStream<Void>.makeStream()
        let oldEntries = try parse(item(id: "late", day: 1))
        let probe = LoadProbe()
        let store = LetterboxdSocialStore(defaults: defaults) { name in
            guard name == "sample_member" else { return try await probe.fetch(name) }
            signal.yield(())
            for await _ in release { break }
            return oldEntries
        }
        store.update { $0.enabled = true }
        XCTAssertNil(store.add("sample_member"))
        let oldRefresh = Task { await store.refresh() }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        store.selectScope(.init(serverID: "server", profileID: "new"))
        XCTAssertTrue(store.activity.isEmpty)
        store.update { $0.enabled = true }
        XCTAssertNil(store.add("new_member"))
        await store.refresh()
        resume.finish()
        signal.finish()
        await oldRefresh.value
        XCTAssertEqual(Set(store.activity.map(\.member)), ["new_member"])
        store.update { $0.enabled = false }
        XCTAssertTrue(store.activity.isEmpty)
        await store.refresh()
        let stats = await probe.stats()
        XCTAssertEqual(stats.calls, 1)
    }

    @MainActor
    func testScopedSocialTabDoesNotRewriteOrdinaryTabs() throws {
        let suite = "LetterboxdSocialTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let navigation = KyroGlobalNavigationStore(defaults: defaults)
        let original = navigation.tabDestinations
        navigation.updateSocialTab(slot: 3, enabled: true)
        XCTAssertEqual(navigation.tabDestinations, [.home, .movies, .series, .social, .liveTV])
        XCTAssertEqual(navigation.preferences.primaryTabs.all, original)
        XCTAssertEqual(KyroGlobalNavigationStore(defaults: defaults).tabDestinations, original)
        XCTAssertTrue(navigation.selectIfTab(.social))
        navigation.updateSocialTab(slot: 3, enabled: false)
        XCTAssertEqual(navigation.selectedDestination, .home)
        XCTAssertEqual(navigation.tabDestinations, original)
        XCTAssertEqual(KyroGlobalNavigationStore.placingSocial(at: 4, in: [.home, .movies]),
                       [.home, .movies, .social])
        XCTAssertEqual(KyroSidebarTarget.resolve(.destination(.social), tabs: original), .slot(.social))
    }

    private func parse(_ items: String, member: String = "sample_member") throws -> [LetterboxdActivity] {
        let xml = """
        <rss xmlns:letterboxd="https://letterboxd.com" xmlns:tmdb="https://themoviedb.org"
          xmlns:dc="http://purl.org/dc/elements/1.1/"><channel>\(items)</channel></rss>
        """
        return try LetterboxdFeed.parse(Data(xml.utf8), member: member)
    }

    private func item(id: String, day: Int, rating: String = "3.5", tmdb: String = "42",
                      description: String = "", link: String = "https://letterboxd.com/sample_member/film/example/") -> String {
        """
        <item><guid>letterboxd-review-\(id)</guid><link>\(link)</link>
        <pubDate>\(day == 1 ? "Wed" : day == 2 ? "Thu" : "Fri"), \(day) Apr 2026 23:12:00 +1300</pubDate>
        <letterboxd:filmTitle>Example &amp; Film</letterboxd:filmTitle><letterboxd:filmYear>2025</letterboxd:filmYear>
        <letterboxd:memberRating>\(rating)</letterboxd:memberRating><tmdb:movieId>\(tmdb)</tmdb:movieId>
        <letterboxd:watchedDate>2026-03-30</letterboxd:watchedDate><letterboxd:rewatch>Yes</letterboxd:rewatch>
        <dc:creator>Sample Member</dc:creator><description><![CDATA[\(description)]]></description></item>
        """
    }
}

private actor LoadProbe {
    private var current = 0
    private var peak = 0
    private var calls = 0
    private var offlineAttempts = 0

    func stats() -> (calls: Int, peak: Int) { (calls, peak) }

    func fetch(_ name: String) async throws -> [LetterboxdActivity] {
        calls += 1
        current += 1
        peak = max(peak, current)
        defer { current -= 1 }
        try await Task.sleep(for: .milliseconds(2))
        if name == "unavailable" { throw LetterboxdFeedError.unavailable }
        if name == "renamed" { throw LetterboxdFeedError.renamed("replacement") }
        if name == "offline" {
            offlineAttempts += 1
            if offlineAttempts == 1 { throw URLError(.notConnectedToInternet) }
        }
        let base = URL(string: "https://letterboxd.com")!
        return (0..<50).reversed().map { index in
            let date = Date(timeIntervalSince1970: Double(10_000 - index))
            let slug = "example-\(index)"
            return LetterboxdActivity(id: "\(name):\(index)", member: name, displayName: name,
                                     title: "Example \(index)", year: 2025, tmdbID: 42 + index, filmSlug: slug,
                                     published: date, watched: date, rewatched: index == 0, rating: 4,
                                     review: String(repeating: "Example review. ", count: 30), poster: nil,
                                     link: base.appending(path: "\(name)/film/\(slug)"))
        }
    }
}
#endif
