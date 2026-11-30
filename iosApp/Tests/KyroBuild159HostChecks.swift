#if KYRO_STANDALONE_TESTS
import Foundation

/// Build 159 host checks, reported in groups:
/// - real feed: the 7,044-station iHeartRadio M3U and its XMLTV, as downloaded
///   for Build 158 (passed in as files);
/// - recorded responses: iHeartRadio live-meta and directory answers captured
///   on 2026-11-29 (Tests/Fixtures/Build159);
/// - synthetic logic: title cleanup, scopes, recognition policy, preferences;
/// - source contracts: wiring that keeps one connection and cancels stale work.
@main @MainActor
enum KyroBuild159HostChecks {
    private static var counts: [String: Int] = [:]
    private static var group = ""
    private static func check(_ valid: Bool, _ message: String) {
        precondition(valid, message)
        counts[group, default: 0] += 1
    }

    static func main() async throws {
        let args = CommandLine.arguments
        let root = args[1], m3u = args[2], xml = args[3]
        let fixtures = root + "/iosApp/Tests/Fixtures/Build159/"
        group = "real-feed"
        let source = KyroRadioCustomSource(name: "iHeartRadio", playlist: URL(string: "https://repo.ballermc.com/iheart_stations.m3u")!)
        let stations = try KyroRadioCustomParser.playlist(Data(contentsOf: URL(fileURLWithPath: m3u)), source: source)
        names(stations)
        try programmes(stations, xml: xml)
        try browsing(stations, fixtures: fixtures)
        stationStreamOverride(stations)
        group = "recorded-responses"
        try nowPlaying(fixtures: fixtures)
        try directory(stations, fixtures: fixtures)
        group = "synthetic-logic"
        titleCleanup()
        scopes(stations)
        recognitionPolicy()
        try preferences()
        brands()
        group = "source-contract"
        try contracts(root: root)
        let total = counts.values.reduce(0, +)
        print("Build 159: \(total) checks passed — real feed \(counts["real-feed"] ?? 0), recorded responses \(counts["recorded-responses"] ?? 0), synthetic logic \(counts["synthetic-logic"] ?? 0), source contracts \(counts["source-contract"] ?? 0).")
    }

    private static func stationStreamOverride(_ stations: [KyroRadioStation]) {
        let original = stations.first { $0.customGuideID == "15286" }!
        let wnij = stations.first { $0.customGuideID == "15168" }!
        let wnur = KyroIHeartStreamOverride.playbackStation(original, usesIHeartServices: true)
        check(wnur.id == original.id && wnur.playbackCandidates.map(\.absoluteString) == [
            "https://stream.rcs.revma.com/w4pmmfkdx4zuv", "https://stream.rcs.revma.com/w4pmmfkdx4zuv/hls.m3u8"
        ] && !wnur.isHLS, "WNUR uses its official progressive stream before the feed's HLS candidate")
        check(KyroIHeartStreamOverride.playbackStation(wnij, usesIHeartServices: true) == wnij
              && KyroIHeartStreamOverride.playbackStation(original, usesIHeartServices: false) == original,
              "the override leaves WNIJ and other sources alone")
        var changed = original
        changed.streamURL = URL(string: "https://example.com/new")
        check(KyroIHeartStreamOverride.playbackStation(changed, usesIHeartServices: true) == changed,
              "a changed WNUR feed address is not overwritten")
        var machine = KyroRadioPlaybackMachine()
        _ = machine.play(wnur)
        _ = machine.playerFailed(generation: machine.generation, reason: .streamMissing)
        check(machine.candidate == 1 && machine.state == .connecting, "candidate failure tries HLS before reconnecting")
        for attempt in 1...KyroRadioPlaybackMachine.maxReconnectAttempts {
            _ = machine.playerFailed(generation: machine.generation, reason: .streamMissing)
            check(machine.state == .reconnecting(attempt: attempt), "each attempt stays in the bounded retry budget")
            _ = machine.reconnectDue(generation: machine.generation)
        }
        _ = machine.playerFailed(generation: machine.generation, reason: .streamMissing)
        check(machine.state == .failed(.streamMissing), "the existing retry budget ends in an actionable missing-stream error")
        _ = machine.resume()
        check(machine.state == .connecting, "manual Retry remains available")
    }

    // MARK: Real feed

    private static func names(_ stations: [KyroRadioStation]) {
        check(stations.count == 7_044, "the real feed still has 7,044 stations")
        let pike = KyroRadioStationName("100 FM The Pike (WWFX-FM) · 100.1 FM")
        check(pike.title == "100 FM The Pike" && pike.callSign == "WWFX-FM" && pike.frequency == "100.1 FM"
              && pike.detail == "WWFX-FM · 100.1 FM", "name, call sign and frequency split once each")
        let waky = KyroRadioStationName("100.1 / 103.5 / 104.9 WAKY (WAKY-FM) · 103.5 FM")
        check(waky.title == "100.1 / 103.5 / 104.9 WAKY" && waky.detail == "WAKY-FM", "a frequency already in the title isn't repeated")
        let kdka = KyroRadioStationName("100.1 / 1020 KDKA (KDKA-AM) · 1020 AM")
        check(kdka.detail == "KDKA-AM" && kdka.sortKey == 11_020, "AM stations sort after FM")
        let inline = KyroRadioStationName("100.1 KGBA-FM · 100.1 FM")
        check(inline.title == "100.1 KGBA-FM" && inline.detail == nil, "a call sign that is the name isn't repeated either")
        let hd = KyroRadioStationName("100.3 Air1 (KKLQ-HD2) · 100.3 HD2")
        check(hd.callSign == "KKLQ-HD2" && hd.frequency == "100.3 HD2", "HD sub-channels keep their channel")
        let translator = KyroRadioStationName("100.1 Air1 (K261DH-FM) · 100.1 FM")
        check(translator.callSign == "K261DH-FM", "translator call signs are kept")
        let plain = KyroRadioStationName("100 Hip Hop and R&B (LFTM-FL)")
        check(plain.title == "100 Hip Hop and R&B" && plain.frequency == nil, "digital-only stations have no frequency")
        let parsed = stations.map { KyroRadioStationName($0.name) }
        check(parsed.allSatisfy { !$0.title.isEmpty }, "every station keeps a non-empty title")
        check(parsed.filter { $0.callSign != nil }.count >= 5_586 && parsed.filter { $0.frequency != nil }.count >= 5_842,
              "call signs and frequencies are found where the feed writes them")
        check(Set(stations.map(\.id)).count == stations.count, "stations stay distinct (no merging of variants)")
        let air1 = stations.filter { $0.name.hasPrefix("100.1 Air1 (") }
        check(air1.count == 2 && Set(air1.map(\.id)).count == 2, "two stations with the same title stay separate")
    }

    private static func programmes(_ stations: [KyroRadioStation], xml path: String) throws {
        let xml = try KyroRadioXMLTV.parse(Data(contentsOf: URL(fileURLWithPath: path)))
        let grouped = Dictionary(grouping: xml.programmes, by: \.channel)
        var matched = 0, informative = 0
        let now = Date(timeIntervalSince1970: 1_795_990_000) // 2026-11-29 evening, inside the guide's span
        for station in stations {
            guard let id = xml.matchedChannel(station), let list = grouped[id] else { continue }
            matched += 1
            let pair = KyroRadioProgrammeFilter.current(list, stationName: station.name, now: now)
            if pair.now != nil || pair.next != nil { informative += 1 }
        }
        check(matched == 5_706, "the same 5,706 unambiguous guide matches as Build 158")
        check(informative == 0, "every iHeartRadio guide entry repeats the station name, so none is shown")
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let show = KyroRadioProgramme(channel: "x", title: "The Breakfast Club", start: start, end: start.addingTimeInterval(3_600))
        let next = KyroRadioProgramme(channel: "x", title: "Afternoons with Kim", start: start.addingTimeInterval(3_600), end: start.addingTimeInterval(7_200))
        let pair = KyroRadioProgrammeFilter.current([show, show, next], stationName: "Power 105.1 (WWPR-FM) · 105.1 FM",
                                                    now: start.addingTimeInterval(60))
        check(pair.now == show && pair.next == next, "a real show title is shown once, with the next one")
        let sample = Data("""
        <tv><channel id="42"><display-name>Local Station</display-name></channel>
        <programme channel="42" start="20261129180000 +0000" stop="20261129190000 +0000">
        <title>Drive Time</title><desc>Interviews &amp; music with Alex.</desc><credits><presenter>Alex</presenter></credits>
        </programme></tv>
        """.utf8)
        let customGuide = try KyroRadioXMLTV.parse(sample)
        check(customGuide.programmes.first?.summary == "Interviews & music with Alex."
              && customGuide.programmes.first?.host == "Alex", "the custom schedule preserves descriptions and explicit hosts")
        check(KyroRadioProgrammeFilter.current([show], stationName: "Power 105.1", now: start.addingTimeInterval(4_000)).now == nil,
              "an ended programme isn't shown as current")
    }

    private static func browsing(_ stations: [KyroRadioStation], fixtures: String) throws {
        let clock = ContinuousClock()
        let started = clock.now
        let index = KyroRadioCustomSourceIndex(stations)
        let built = clock.now - started
        check(index.entries.count == 7_044 && index.groups.isEmpty,
              "one feed-wide group-title isn't offered as a category (it divides nothing)")
        check(index.genres.isEmpty && index.states.isEmpty, "no genre or state filters without verified details")
        var timings: [Duration] = []
        for query in ["wwfx", "the pike", "country", "100.1", "k-love", "zzzz-no-match", "air1", "kiss", "worcester", "fm"] {
            let t = clock.now
            _ = index.stations(.init(text: query))
            timings.append(clock.now - t)
        }
        check(built < .seconds(3) && (timings.max() ?? .zero) < .milliseconds(400),
              "index built in \(built), slowest search \(timings.max() ?? .zero) on 7,044 stations")
        check(index.stations(.init(text: "WWFX")).map(\.name) == ["100 FM The Pike (WWFX-FM) · 100.1 FM"], "search by call sign")
        check(index.stations(.init(text: "zzzz-no-match")).isEmpty, "a search with no match is empty")
        let byFrequency = index.stations(.init(sort: .frequency))
        let keys = byFrequency.compactMap { KyroRadioStationName($0.name).sortKey }
        check(keys == keys.sorted() && keys.first! < 200 && keys.last! > 10_000, "frequency sort runs FM low to high, then AM")
        let byName = index.stations(.init(sort: .name)).map { KyroRadioStationName($0.name).title }
        check(byName.first?.first?.isNumber == true && byName.count == 7_044, "name sort keeps every station")
        let picked = [stations[10].id, stations[3].id, "not-in-this-source"]
        check(index.stations(.init(only: picked)).map(\.id) == [stations[10].id, stations[3].id],
              "Favorites and Recent keep their own order and only this source's stations")
        check(index.stations(.init(text: "pike", only: [stations[0].id, stations[1].id])).map(\.id) == [stations[0].id],
              "search applies inside Favorites and Recent too")
        // With directory details, genre and state filters appear and work.
        let details = KyroIHeartDirectory.parse(try Data(contentsOf: URL(fileURLWithPath: fixtures + "iheart-directory-2026-11-29.json")),
                                                requested: ["5509", "11257", "185", "1153", "5901"])
        let enriched = stations.map { KyroIHeartDirectory.apply($0.customGuideID.flatMap { details[$0] }, to: $0) }
        let rich = KyroRadioCustomSourceIndex(enriched)
        check(rich.genres.contains(.classicRock) && rich.genres.contains(.oldies) && rich.states.contains("MA"),
              "verified details add genre and state filters")
        let classic = rich.stations(.init(genre: .classicRock)).compactMap(\.customGuideID)
        check(classic.contains("5509") && Set(classic).isSubset(of: ["5509", "5901"]), "genre filter returns only stations the directory labels")
        // WAKY's name doesn't say Louisville; only the directory's city does.
        check(rich.stations(.init(text: "louisville")).contains { $0.customGuideID == "11257" }
              && !index.stations(.init(text: "louisville")).contains { $0.customGuideID == "11257" }, "search covers the provider's city")
        check(rich.stations(.init(genre: .classicRock, state: "KY")).isEmpty, "filters combine")
        check(rich.entries.count == 7_044, "stations without details stay listed")
    }

    // MARK: Recorded responses

    private static func nowPlaying(fixtures: String) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: fixtures + "iheart-current-11257-2026-11-29.json"))
        let start = Date(timeIntervalSince1970: 1_795_988_776.825)
        let answer = KyroIHeartNowPlaying.parse(data, stationName: "100.1 / 103.5 / 104.9 WAKY (WAKY-FM) · 103.5 FM",
                                               now: start.addingTimeInterval(60))
        check(answer?.track.title == "Spring Frost" && answer?.track.artist == "Roger Eno & Brian Eno"
              && answer?.track.album == "Mixing Colours" && answer?.track.source == .provider, "a matched song is read in full")
        check(answer?.artworkURL?.scheme == "https" && answer?.artworkURL?.host == "image.iheart.com", "artwork is upgraded to https, iHeart hosts only")
        check(abs((answer?.end?.timeIntervalSince1970 ?? 0) - 1_795_989_023.56) < 0.01, "millisecond times are read as such")
        check(KyroIHeartNowPlaying.parse(data, stationName: "WAKY", now: start.addingTimeInterval(600)) == nil,
              "an answer whose song ended minutes ago is not a song")
        let unmatched = Data(#"{"title":"WAKY Morning Show","artist":"","status":"nomatch","startTime":1795988776825,"endTime":0}"#.utf8)
        check(KyroIHeartNowPlaying.parse(unmatched, stationName: "WAKY") == nil, "talk, ads and jingles (no match) are not songs")
        let spot = Data(#"{"title":"WAKY","artist":"WAKY","status":"match"}"#.utf8)
        check(KyroIHeartNowPlaying.parse(spot, stationName: "WAKY") == nil, "the station's own name is never a song")
        check(KyroIHeartNowPlaying.parse(Data("<html>".utf8), stationName: "WAKY") == nil, "malformed answers are refused")
        let now = start.addingTimeInterval(60)
        let next = KyroIHeartNowPlaying.nextCheck(after: answer, failures: 0, now: now)
        check(abs(next - min(240, 246.735 - 60 + 3)) < 1, "the next request comes just after the song's end (\(next) s)")
        check(KyroIHeartNowPlaying.nextCheck(after: nil, failures: 0) == 60, "a minute when nothing is playing")
        check(KyroIHeartNowPlaying.nextCheck(after: nil, failures: 1) == 30 && KyroIHeartNowPlaying.nextCheck(after: nil, failures: 3) == 120
              && KyroIHeartNowPlaying.nextCheck(after: nil, failures: 9) == 300, "back-off after errors, capped at five minutes")
        let shortEnd = KyroRadioProviderTrack(track: answer!.track, start: nil, end: now.addingTimeInterval(2), artworkURL: nil)
        check(KyroIHeartNowPlaying.nextCheck(after: shortEnd, failures: 0, now: now) == 15, "never sooner than 15 s")
        check(KyroIHeartNowPlaying.url(stationID: "11257")?.absoluteString
              == "https://api.iheart.com/api/v3/live-meta/stream/11257/currentTrackMeta", "only the public station ID is sent")
        check(KyroIHeartNowPlaying.url(stationID: "../x") == nil && KyroIHeartNowPlaying.url(stationID: "") == nil, "anything but a numeric ID is refused")
    }

    private static func directory(_ stations: [KyroRadioStation], fixtures: String) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: fixtures + "iheart-directory-2026-11-29.json"))
        let details = KyroIHeartDirectory.parse(data, requested: ["5509", "11257"])
        check(details.keys.sorted() == ["11257", "5509"], "only requested stations are taken from an answer")
        check(details["5509"] == .init(genres: ["Classic Rock"], city: "Worcester", state: "MA", callSign: "WWFX-FM", frequency: "100.1 FM"),
              "genre, city, state, call sign and frequency come from the directory")
        let pike = stations.first { $0.customGuideID == "5509" }!
        let enriched = KyroIHeartDirectory.apply(details["5509"], to: pike)
        check(KyroRadioGenre.genres(for: enriched) == [.classicRock, .rock], "directory genres feed Radio's genres")
        check(enriched.location == "WWFX-FM · 100.1 FM · Worcester, Massachusetts", "the row shows call sign, frequency and market once")
        check(KyroRadioGeography.location(city: "Chicago, IL", region: "US-IL") == "Chicago, Illinois"
              && KyroRadioGeography.regionName("PR") == "Puerto Rico", "location deduplicates region codes and names territories")
        check(KyroRadioGeography.location(city: nil, region: "WI") == "Wisconsin", "no missing-city punctuation")
        check(KyroRadioGenre.genres(for: pike).isEmpty, "without details, nothing is guessed from the name")
        check(KyroIHeartDirectory.apply(nil, to: pike) == pike, "no details changes nothing")
        let ids = stations.compactMap(\.customGuideID)
        check(Set(ids).count == ids.count && ids.allSatisfy { $0.allSatisfy(\.isNumber) }, "every station has one numeric iHeart ID")
        check((ids.count + KyroIHeartDirectory.batchSize - 1) / KyroIHeartDirectory.batchSize == 15, "the whole feed takes 15 directory requests")
        check(KyroIHeartDirectory.url(ids: Array(ids.prefix(501))) == nil, "a request never carries more than 500 IDs")
        let genres = KyroRadioGenre.genres(in: "Christian & Gospel").union(KyroRadioGenre.genres(in: "Top 40 & Pop"))
            .union(KyroRadioGenre.genres(in: "News & Talk")).union(KyroRadioGenre.genres(in: "Hip Hop and R&B"))
        check(genres == [.christian, .pop, .news, .talk, .hipHopRB], "iHeart's genre names map onto Radio's genres")
        check(KyroRadioGenre.genres(in: "Mix").isEmpty && KyroRadioGenre.genres(in: "Public Radio").isEmpty,
              "vague iHeart labels map to no genre")
    }

    // MARK: Synthetic logic

    private static func titleCleanup() {
        let icy = KyroRadioTrackParser.icy
        let gix = icy("Jason Aldean - Anytime Soon - GIX", "WEFX")
        check(gix?.artist == "Jason Aldean" && gix?.title == "Anytime Soon" && gix?.raw == "Jason Aldean - Anytime Soon - GIX",
              "a station code after the song is removed, the raw value kept (real capture, Build 158)")
        let site = icy("Nat King Cole - The Christmas Song | stupidpotato.com", "Holiday")
        check(site?.title == "The Christmas Song" && site?.artist == "Nat King Cole", "a trailing web address is removed")
        check(icy("AC/DC - TNT", "Rock")?.title == "TNT" && icy("ABBA - SOS", "Pop")?.title == "SOS",
              "a short title is never mistaken for a station code")
        check(icy("Stone Temple Pilots - Vasoline", "WWFX")?.title == "Vasoline", "a plain title is unchanged (real capture)")
        check(icy("The Killers - Mr. Brightside", "X")?.title == "Mr. Brightside", "punctuation in titles stays")
        check(icy("Blink-182 - All the Small Things - LIVE", "X")?.title == "All the Small Things - LIVE", "musical qualifiers stay")
        check(KyroRadioTrackParser.timed(title: "The Christmas Song (www.xmasradio.com)", artist: "Nat King Cole", album: nil,
                                         stationName: "Xmas")?.title == "The Christmas Song", "ID3 titles lose web addresses too")
        check(KyroRadioTitleCleanup.clean("stupidpotato.com") == "stupidpotato.com", "an address alone isn't emptied")
    }

    private static func scopes(_ stations: [KyroRadioStation]) {
        let id = stations[0].customSourceID!
        let other = UUID()
        let custom = KyroRadioSearchScope.custom(id, name: "iHeartRadio")
        check(!KyroRadioSearchScope.internetRadio.includes(customSource: id) && !KyroRadioSearchScope.collection(.siriusXM).includes(customSource: id),
              "Internet Radio and SiriusXM no longer list custom-source stations (Build 158 failure)")
        check(KyroRadioSearchScope.all.includes(customSource: id) && custom.includes(customSource: id) && !custom.includes(customSource: other),
              "All Sources and the source itself include it; another source doesn't")
        check(!custom.includesIPTV && !custom.includesInternetRadio, "a custom source searches only itself")
        check(KyroRadioSearchScope.collection(.musicChoice).includesIPTV && KyroRadioSearchScope.all.includesIPTV, "IPTV scopes unchanged")
        check(!custom.isAvailable(collections: [], customSources: [other]) && custom.isAvailable(collections: [], customSources: [id])
              && !KyroRadioSearchScope.collection(.stingray).isAvailable(collections: [.siriusXM], customSources: []),
              "a disabled or removed source is detected so the scope resets")
        let rb = KyroRadioStation(id: UUID().uuidString, name: "KEXP", streamURL: URL(string: "https://kexp.example/x.mp3"))
        check(KyroRadioGenreSource.internetRadio.accepts(rb) && !KyroRadioGenreSource.internetRadio.accepts(stations[0]),
              "genre pages: Internet Radio means Radio Browser only")
        check(KyroRadioGenreSource.custom(id, name: "iHeartRadio").accepts(stations[0]) && !KyroRadioGenreSource.custom(other, name: "x").accepts(stations[0])
              && !KyroRadioGenreSource.custom(id, name: "x").includesIPTV, "genre pages filter by one custom source")
    }

    private static func recognitionPolicy() {
        var policy = KyroRadioRecognitionPolicy()
        check(policy.record(.match("ISRC1")) == 75 && !policy.isConfirmed, "a first match shows but isn't confirmed")
        check(policy.record(.match("ISRC1")) == 120 && policy.isConfirmed, "a second matching window confirms it")
        check(policy.record(.match("ISRC2")) == 75 && !policy.isConfirmed, "a new song starts unconfirmed again")
        check(policy.record(.noMatch) == 45 && policy.record(.noMatch) == 90 && policy.record(.noMatch) == 180
              && policy.record(.noMatch) == 300 && policy.record(.noMatch) == 300, "misses back off to five minutes")
        check(policy.record(.match("ISRC3")) == 75 && policy.misses == 0, "a match resets the back-off")
        check(policy.record(.failed(permanent: false)) == 300 && !policy.isConfirmed
              && policy.record(.match("ISRC3")) == 75, "a failed window breaks the confirmation chain")
        check(policy.record(.failed(permanent: false)) == 300 && policy.record(.failed(permanent: true)) == nil && policy.disabled,
              "persistent failures stop recognition for the session without claiming a signing refusal")
        check(KyroRadioRecognitionStatus.noTap.message != KyroRadioRecognitionStatus.serviceError.message
              && KyroRadioRecognitionStatus.noResponse.message != KyroRadioRecognitionStatus.noMatch.message,
              "Station Info distinguishes no audio input, service failure, timeout, and a returned non-match")
        check(KyroRadioRecognitionPolicy.windowSeconds == 10, "each signature window leaves headroom below ShazamKit's 12-second limit")
    }

    private static func preferences() throws {
        let old = Data(#"{"artworkLookup":false,"recordSongs":true}"#.utf8)
        let decoded = try JSONDecoder().decode(KyroRadioTrackPreferences.self, from: old)
        check(!decoded.artworkLookup && decoded.recordSongs && !decoded.recognizeSongs, "Build 155–158 settings keep their values; recognition starts off")
        check(KyroRadioTrackPreferences(backup: .record(["artwork": .bool(true), "songs": .bool(false)]))?.recordSongs == false,
              "a Build 158 backup still restores")
        var prefs = KyroRadioTrackPreferences()
        prefs.recognizeSongs = true
        check(KyroRadioTrackPreferences(backup: prefs.backupValue) == prefs, "Build 159 backup round-trip")
        check(KyroRadioTrackPreferences(backup: .record(["artwork": .bool(true), "songs": .bool(true), "recognize": .string("x")])) == nil,
              "a malformed field is refused")
        var source = KyroRadioCustomSource(name: "My Feed", playlist: URL(string: "https://example.com/a.m3u")!)
        source.logo = URL(string: "https://example.com/logo.png")
        let legacy = Data(#"{"id":"\#(UUID().uuidString)","name":"Old","playlist":"https://example.com/b.m3u","enabled":true,"automaticRefresh":true}"#.utf8)
        check((try? JSONDecoder().decode(KyroRadioCustomSource.self, from: legacy))?.logo == nil, "Build 158 sources load without a logo")
        let exported = KyroRadioCustomSources.encodeBackup([source])
        check(!SettingsBackupSafety.isSuspiciousValue(exported) && KyroRadioCustomSources.decodeBackup(exported)?.first?.logo == nil,
              "logo addresses stay out of backups like feed addresses")
    }

    private static func brands() {
        check(KyroRadioSourceBrand.custom(name: "iHeartRadio", playlist: nil, logo: nil) == .iHeartRadio
              && KyroRadioSourceBrand.custom(name: "My stations", playlist: URL(string: "https://repo.ballermc.com/iheart_stations.m3u"), logo: nil) == .iHeartRadio,
              "iHeartRadio is recognised by name or feed")
        let other = KyroRadioSourceBrand.custom(name: "Jazz Club Radio", playlist: URL(string: "https://example.com/j.m3u"), logo: nil)
        check(other.assetName == nil && other.initials == "JC", "other sources get initials")
        check(KyroRadioSourceBrand.iHeartRadio.assetName == "RadioLogoIHeartRadio" && KyroRadioSourceBrand.music(.siriusXM).assetName == "RadioLogoSiriusXM"
              && KyroRadioSourceBrand.music(.musicChoice).assetName == "RadioLogoMusicChoice"
              && KyroRadioSourceBrand.internetRadio.assetName == "RadioLogoRadioBrowser"
              && KyroRadioSourceBrand.music(.stingray).assetName == nil, "official logos where one is bundled; the symbol otherwise")
    }

    // MARK: Source contracts

    private static func contracts(root: String) throws {
        func source(_ path: String) throws -> String { try String(contentsOfFile: root + "/iosApp/iosApp/" + path, encoding: .utf8) }
        func code(_ text: String) -> String {
            text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("///") }
                .joined(separator: "\n")
        }
        for asset in ["RadioLogoIHeartRadio", "RadioLogoSiriusXM", "RadioLogoMusicChoice", "RadioLogoRadioBrowser"] {
            let folder = root + "/iosApp/iosApp/ThirdPartyLogos.xcassets/\(asset).imageset"
            let files = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            check(files.contains("Contents.json") && files.count == 2, "\(asset) is bundled with one file")
        }
        let readme = try source("ThirdPartyLogos.xcassets/README.md")
        check(readme.contains("RadioLogoIHeartRadio") && readme.contains("commons.wikimedia.org") && readme.contains("musicchoice.com"),
              "logo provenance is recorded")
        let views = code(try source("Kyro/Radio/KyroRadioViews.swift"))
        check(!views.contains("KyroRadioCustomSourceShelves"), "custom sources no longer sit above every Radio section")
        check(views.contains("KyroRadioCustomSearchResults(text: searchText, scope: scope)") && views.contains("isAvailable(collections:"),
              "Discover search follows the selected source and drops a source that's gone")
        check(views.contains("case let .customSource(id): KyroRadioCustomSourcePage(sourceID: id)"), "source pages open from Music Sources")
        check(!views.contains("station.formatLine { parts.append(format) }"), "rows no longer show stream formats")
        let shelf = code(try source("Kyro/Radio/KyroIPTVMusic.swift"))
        check(shelf.contains("ForEach(sources) { source in") && shelf.contains("KyroRadioSourceCover(brand: brand)"),
              "custom sources are cards in Music Sources, with logos")
        let player = code(try source("Kyro/Radio/KyroRadioPlayer.swift"))
        check(player.components(separatedBy: "AVPlayer(playerItem:").count == 2, "still one AVPlayer per station")
        check(player.contains("providerTask?.cancel()") && player.contains("recognizer.cancel()"), "switching stations cancels song lookups")
        check(player.contains("guard !providerOwnsTrack else { return }"), "the provider's answer owns the song while it answers")
        check(player.contains("if verified { recordSong(next, station: station) }") && player.contains("verifiedActivitySong = verified ? .init(next) : nil"),
              "unconfirmed songs aren't counted")
        check(player.contains("Self.streamStallSeconds") && player.contains("journal(\"startup_timeout\""), "bounded stall recovery with evidence")
        let recognizer = code(try source("Kyro/Radio/KyroRadioSongRecognizer.swift"))
        check(recognizer.contains("tap()") && !recognizer.contains("makeFrameExtractor") && !recognizer.contains("AetherEngine()")
              && !recognizer.contains("URLSession"), "recognition reads the playing session's audio only")
        check(recognizer.contains("self.run == run") && recognizer.contains("detachActiveTap?()")
              && player.contains("self.machine.generation == generation"), "old station callbacks cannot detach or publish into a new station")
        check(recognizer.contains("stage=tap_unavailable") && recognizer.contains("stage=signature_submitted")
              && recognizer.contains("match_timeout"), "diagnostics distinguish missing PCM, request submission and timeout")
        let engine = code(try source("Kyro/Radio/KyroIPTVAudioEngine.swift"))
        check(engine.contains("engine.installAudioTap()") && engine.components(separatedBy: "engine.load(url:").count == 2,
              "the tap is the existing session's; no second IPTV load")
        let customViews = code(try source("Kyro/Radio/KyroRadioCustomSourceViews.swift"))
        check(customViews.contains("Task.detached(priority: .userInitiated) { index.stations(filter) }"), "source filtering runs off the main thread")
        check(customViews.contains(".navigationBarDrawer(displayMode: .always)") && customViews.contains(".safeAreaInset(edge: .bottom")
              && customViews.contains("KyroRadioPageNowPlayingBar()"), "source search uses the navigation bar and the local mini-player reserves list space")
        let project = try String(contentsOfFile: root + "/iosApp/project.yml", encoding: .utf8)
        check(project.components(separatedBy: "MARKETING_VERSION: \"1.0.160\"").count == 5
              && project.components(separatedBy: "CURRENT_PROJECT_VERSION: 160").count == 5, "all four iOS products are 1.0.160 (160)")
        check(project.contains("revision: f470d8dc610537929c83ef31877287e9d2ad9d28"), "AetherEngine pin unchanged")
    }
}
#endif
