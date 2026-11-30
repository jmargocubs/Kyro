#if KYRO_STANDALONE_TESTS
import Foundation

/// Build 156 host checks, reported in separate groups:
/// 1. Synthetic logic: station collections (CRUD, order, duplicates, limits,
///    unavailable stations, restore), genre normalization and source
///    filtering, channel numbers, metadata rules the IPTV snapshot is judged
///    by, layout compatibility, backup round-trips.
/// 2. Source contracts: no new stream connections, IPTV members never keep a
///    stream address, IPTV EQ is never shown as working, Library and
///    Discover wiring, protected engine pins.
/// The engine-proposal audio check (Homebrew FFmpeg, not the shipped build)
/// runs from the shell script and is reported on its own.
@main @MainActor
enum KyroBuild156HostChecks {
    private static var counts: [String: Int] = [:]
    private static var group = ""
    private static func check(_ valid: Bool, _ message: String) {
        precondition(valid, message)
        counts[group, default: 0] += 1
    }

    static func main() throws {
        let root = CommandLine.arguments.dropFirst().first ?? "."
        if CommandLine.arguments.contains("--print-eq-response") { printEQResponse(); return }
        group = "synthetic-logic"
        try collectionsCRUD()
        try collectionsOrderAndDuplicates()
        try collectionsLimitsAndStorage()
        collectionsRestore()
        try collectionsBackup()
        genres()
        sources()
        channelNumbers()
        metadataRules()
        layoutCompatibility()
        organization()
        group = "source-contract"
        try contracts(root: root)
        let total = counts.values.reduce(0, +)
        print("Build 156: \(total) checks passed — synthetic logic \(counts["synthetic-logic"] ?? 0), source contracts \(counts["source-contract"] ?? 0).")
    }

    // MARK: Fixtures

    static let date = Date(timeIntervalSince1970: 1_800_000_000)

    static func radio(_ name: String, tags: [String] = [], id: String = UUID().uuidString.lowercased()) -> KyroRadioStation {
        KyroRadioStation(id: id, name: name, streamURL: URL(string: "https://stream.example.org/\(abs(name.hashValue)).mp3"),
                         favicon: URL(string: "https://example.org/logo.png"), tags: tags, codec: "MP3", bitrate: 128)
    }

    static let provider = UUID()

    static func iptv(_ name: String, category: String = "SiriusXM", collection: KyroMusicCollection = .siriusXM,
                     channel: String = UUID().uuidString) -> KyroRadioStation {
        // A stream address that carries credentials, as Xtream addresses do.
        var station = KyroRadioStation(id: "\(provider.uuidString):\(channel)", name: name,
                                       streamURL: URL(string: "http://provider.example:8080/live/user/secret/\(channel).ts"),
                                       favicon: URL(string: "http://provider.example/logo.png?token=abc"))
        station.iptv = KyroIPTVStationSource(providerID: provider, providerName: "My Provider", channelID: station.id,
                                             collection: collection, category: category, guideID: nil)
        return station
    }

    // MARK: Collections

    private static func collectionsCRUD() throws {
        var state = KyroRadioCollectionsState()
        let country = try state.create(name: "  Country  ", now: date)
        check(state.collection(country)?.name == "Country", "names are trimmed")
        check((try? state.create(name: "country")) == nil, "a second collection with the same name is refused")
        check((try? state.create(name: "   ")) == nil, "an empty name is refused")
        check(KyroRadioCollectionsState.cleanName("Rock\u{0}\u{7} https://x..y/z" + String(repeating: "a", count: 60)).count
              == KyroRadioCollectionsState.maxNameLength, "names are capped at 40 characters")
        check(!KyroRadioCollectionsState.cleanName("Rock https://x..y").contains("://")
              && !KyroRadioCollectionsState.cleanName("Rock https://x..y").contains(".."), "names drop link-like text")
        let sports = try state.create(name: "Sports Radio", now: date)
        try state.rename(sports, to: "Sports Talk")
        check(state.collection(sports)?.name == "Sports Talk", "rename")
        check((try? state.rename(sports, to: "COUNTRY")) == nil, "rename can't take another collection's name")
        try state.rename(sports, to: "sports talk")
        check(state.collection(sports)?.name == "sports talk", "a collection can change its own capitalization")
        let wxrt = radio("WXRT 93.1", tags: ["rock"])
        let hits = iptv("SiriusXM Hits 1")
        try state.add(wxrt, to: country)
        try state.add(hits, to: country)
        try state.add(wxrt, to: sports)
        state.delete(sports)
        check(state.collection(sports) == nil && state.collections.count == 1, "delete removes the collection")
        check(state.collection(country)?.members.map(\.id) == [wxrt.id, hits.id], "deleting one collection leaves the other's stations")
        state.remove(hits.id, from: country)
        check(state.collection(country)?.members.map(\.id) == [wxrt.id], "remove one station")
        check(state.collections(containing: wxrt.id.uppercased()).map(\.id) == [country], "membership lookup ignores UUID case")
    }

    private static func collectionsOrderAndDuplicates() throws {
        var state = KyroRadioCollectionsState()
        let drive = try state.create(name: "Favorites for Driving", now: date)
        let stations = (1...5).map { radio("Station \($0)") }
        for station in stations { try state.add(station, to: drive) }
        do {
            try state.add(stations[2], to: drive)
            check(false, "duplicate accepted")
        } catch let failure as KyroRadioCollectionsState.Failure {
            check(failure == .alreadyAdded, "a station appears once per collection")
        }
        var upper = stations[0]
        upper = KyroRadioStation(id: upper.id.uppercased(), name: upper.name, streamURL: upper.streamURL)
        check((try? state.add(upper, to: drive)) == nil, "the same Radio Browser ID in other case is a duplicate")
        state.moveMembers(in: drive, from: [4], to: 0)
        check(state.collection(drive)?.members.map(\.name) == ["Station 5", "Station 1", "Station 2", "Station 3", "Station 4"], "move to the top")
        state.moveMembers(in: drive, from: [0, 1], to: 5)
        check(state.collection(drive)?.members.map(\.name) == ["Station 2", "Station 3", "Station 4", "Station 5", "Station 1"], "move several to the end")
        let b = try state.create(name: "B", now: date)
        let c = try state.create(name: "C", now: date)
        state.moveCollections(from: [2], to: 0)
        check(state.collections.map(\.id) == [c, drive, b], "reorder collections")
        state.setSort(.name, for: drive)
        check(state.collection(drive)?.orderedMembers.map(\.name) == ["Station 1", "Station 2", "Station 3", "Station 4", "Station 5"], "name order")
        check(state.collection(drive)?.members.first?.name == "Station 2", "sorting by name keeps the custom order underneath")
        state.moveMembers(in: drive, from: [1], to: 0)
        check(state.collection(drive)?.sort == .manual, "reordering by hand switches back to custom order")
        let collection = state.collection(drive)
        check(collection.map { KyroRadioStationContext(title: $0.name, stations: $0.orderedMembers.compactMap(\.station)).stations.count } == 5,
              "Previous and Next follow the collection's stations")
    }

    private static func collectionsLimitsAndStorage() throws {
        var state = KyroRadioCollectionsState()
        for index in 0..<KyroRadioCollectionsState.maxCollections { try state.create(name: "C\(index)", now: date) }
        check((try? state.create(name: "One more")) == nil, "at most 50 collections")
        let first = state.collections[0].id
        for index in 0..<KyroRadioCollectionsState.maxMembers { try state.add(radio("S\(index)"), to: first) }
        do {
            try state.add(radio("Too many"), to: first)
            check(false, "201st station accepted")
        } catch let failure as KyroRadioCollectionsState.Failure {
            check(failure == .collectionFull, "at most 200 stations per collection")
        }
        check((try? state.add(KyroRadioStation(id: "not-a-uuid", name: "Odd", streamURL: nil), to: state.collections[1].id)) == nil,
              "a station without a stable ID can't be added")

        // IPTV members keep a reference only: no stream address, no credentialed logo.
        var small = KyroRadioCollectionsState()
        let id = try small.create(name: "SiriusXM Picks", now: date)
        let channel = iptv("SiriusXM Ch 26 Classic Vinyl", category: "SiriusXM Rock")
        try small.add(channel, to: id)
        let member = small.collection(id)!.members[0]
        check(member.source == .iptv && member.station == nil && member.logo == nil, "IPTV members hold no stream or credentialed logo")
        let json = String(decoding: try JSONEncoder().encode(small), as: UTF8.self)
        check(!json.contains("secret") && !json.contains("/live/") && !json.contains("token"),
              "saved collections never contain an IPTV stream address or credential")
        check(member.channelNumber == 26 && member.musicCollection == .siriusXM && member.providerName == "My Provider",
              "IPTV members keep name, music source and provider")

        // Storage round-trip and repair of damaged data.
        let suite = "kyro.b156.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = KyroRadioCollectionsStore(defaults: defaults, now: { date })
        let rock = try store.create("Rock")
        try store.add(radio("KISW", tags: ["rock"]), to: rock)
        check(store.update { _ in } == false, "no write when nothing changed")
        let reloaded = KyroRadioCollectionsStore(defaults: defaults)
        check(reloaded.state == store.state, "collections persist")
        var damaged = store.state
        damaged.collections.append(damaged.collections[0])
        damaged.collections[0].members.append(damaged.collections[0].members[0])
        damaged.collections.append(.init(id: UUID(), name: "  ", members: [], sort: .manual, created: date))
        defaults.set(try JSONEncoder().encode(damaged), forKey: KyroRadioCollectionsStore.key)
        store.reload()
        check(store.collections.count == 1 && store.collections[0].members.count == 1, "duplicates and empty names are dropped on load")
    }

    private static func collectionsRestore() {
        var state = KyroRadioCollectionsState()
        let existing = try! state.create(name: "Country", now: date)
        let local = iptv("Music Choice Country", category: "Music Choice", collection: .musicChoice)
        try! state.add(local, to: existing)
        let kept = try! state.create(name: "Local Only", now: date)
        let a = UUID().uuidString.lowercased(), b = UUID().uuidString.lowercased()
        state.merge([.init(name: "country", sort: .name, stations: [(a, "WKKX"), (b, "US 99.5")]),
                     .init(name: "Christmas Music", sort: .manual, stations: [(a, "WKKX")])], now: date)
        let country = state.collection(existing)!
        check(country.members.map(\.id) == [local.id, a, b], "restore adds missing stations to a same-named collection and keeps its IPTV channels")
        check(country.sort == .name, "restore applies the collection's sort")
        check(state.collection(kept) != nil, "restore never deletes a collection")
        check(state.collections.map(\.name) == ["Country", "Local Only", "Christmas Music"], "new collections are created")
        check(state.stationsNeedingDetails.sorted() == [a, b].sorted(), "restored stations fetch details by ID before playing")
        var fresh = radio("WKKX Country", id: a)
        fresh.tags = ["country"]
        state.refreshDetails([fresh])
        check(state.collection(existing)?.members.first(where: { $0.id == a })?.station == fresh
              && state.stationsNeedingDetails == [b], "details fill in from Radio Browser rows")
        state.merge([.init(name: "Country", sort: .manual, stations: [(a, "WKKX")])], now: date)
        check(state.collection(existing)?.members.count == 3, "restoring twice adds nothing")
    }

    private static func collectionsBackup() throws {
        var state = KyroRadioCollectionsState()
        let country = try state.create(name: "Country", now: date)
        try state.add(radio("WUSN US 99.5", tags: ["country"]), to: country)
        try state.add(radio(String(repeating: "Long Name ", count: 10)), to: country)
        try state.add(iptv("SiriusXM The Highway"), to: country)
        let empty = try state.create(name: "Christmas Music", now: date)
        state.setSort(.channelNumber, for: empty)
        let value = KyroRadioCollectionsBackup.encode(state)
        check(!SettingsBackupSafety.isSuspiciousValue(value), "collections backup holds no link-like values")
        func walk(_ v: BackupValue, depth: Int, _ visit: (BackupValue, Int) -> Void) {
            visit(v, depth)
            switch v {
            case .array(let a): a.forEach { walk($0, depth: depth + 1, visit) }
            case .record(let r): r.values.forEach { walk($0, depth: depth + 1, visit) }
            default: break
            }
        }
        var maxDepth = 0, strings: [String] = [], names: [String] = [], entries = 0
        walk(value, depth: 0) { v, depth in
            maxDepth = max(maxDepth, depth); entries += 1
            if case .string(let s) = v { strings.append(s) }
            if case .record(let r) = v { names += r.keys }
        }
        check(maxDepth <= 4, "collections backup fits the nesting limit")
        check(strings.allSatisfy { $0.count <= SettingsBackupSafety.maxStringValueLength }, "every string fits 64 characters")
        check(names.allSatisfy { !SettingsBackupSafety.isSensitiveName($0) }, "backup keys are safe")
        check(!strings.contains { $0.contains(provider.uuidString) || $0.contains("Highway") }, "IPTV channels stay on the device")
        let decoded = KyroRadioCollectionsBackup.decode(value)
        check(decoded?.map(\.name) == ["Country", "Christmas Music"] && decoded?.first?.stations.count == 2
              && decoded?.last?.sort == .channelNumber, "collections round-trip")
        check(decoded?.first?.stations.allSatisfy { $0.name.count <= KyroRadioCollectionsBackup.maxStationName } == true, "names are shortened")

        // Bounded so other settings keep room in the 1,024-value file.
        var big = KyroRadioCollectionsState()
        for c in 0..<25 {
            let id = try big.create(name: "C\(c)", now: date)
            for s in 0..<20 { try big.add(radio("S\(c)-\(s)"), to: id) }
        }
        let bigValue = KyroRadioCollectionsBackup.encode(big)
        var bigEntries = 0
        walk(bigValue, depth: 0) { _, _ in bigEntries += 1 }
        check(KyroRadioCollectionsBackup.decode(bigValue).map { $0.count == 20 && $0.reduce(0) { $0 + $1.stations.count } == 120 } == true
              && bigEntries < 260, "backup holds at most 20 collections and 120 stations (\(bigEntries) values)")

        // Malformed input is refused rather than half-restored.
        check(KyroRadioCollectionsBackup.decode(.array([.record(["name": .string("X"), "sort": .string("random"), "stations": .array([])])])) == nil,
              "unknown sort refused")
        check(KyroRadioCollectionsBackup.decode(.array([.record(["name": .string("X"), "sort": .string("manual"),
                                                                 "stations": .array([.array([.string("not-a-uuid|Name")])])])])) == nil,
              "a station that isn't a Radio Browser ID is refused")
        let dup = UUID().uuidString
        check(KyroRadioCollectionsBackup.decode(.array([.record(["name": .string("X"), "sort": .string("manual"),
                                                                 "stations": .array([.array([.string("\(dup)|A"), .string("\(dup)|B")])])])])) == nil,
              "a duplicated station is refused")
        check(KyroRadioCollectionsBackup.decode(.array([.record(["name": .string("A"), "sort": .string("manual"), "stations": .array([])]),
                                                        .record(["name": .string("a"), "sort": .string("manual"), "stations": .array([])])])) == nil,
              "two collections with one name are refused")
        check(KyroRadioCollectionsBackup.decode(.array([.record(["name": .string("A"), "sort": .string("manual"), "stations": .array([]),
                                                                 "extra": .bool(true)])])) == nil, "unknown fields are refused")
    }

    // MARK: Genres

    private static func genres() {
        func g(_ text: String) -> Set<KyroRadioGenre> { KyroRadioGenre.genres(in: text) }
        check(g("Classic Rock") == [.classicRock, .rock], "classic rock is Classic Rock and Rock")
        check(g("classic") == [] && g("Classical") == [.classical], "classic alone is not Classical")
        check(g("popular") == [] && g("pop") == [.pop] && g("Top 40") == [.pop], "whole words only: popular is not Pop")
        check(g("R&B") == [.hipHopRB] && g("hip-hop") == [.hipHopRB] && g("Hip Hop") == [.hipHopRB] && g("hiphop") == [.hipHopRB],
              "hip-hop and R&B spellings")
        check(g("80s") == [.decades] && g("1990s hits") == [.decades] && g("Eighties") == [.decades], "decades")
        check(g("Classic Hits") == [.oldies] && g("Oldies") == [.oldies], "oldies")
        check(g("50s") == [.decades] && !g("50 Cent").contains(.decades) && !g("Hot 97").contains(.decades), "a number alone isn't a decade")
        check(g("Christmas") == [.holiday] && g("Xmas Hits") == [.holiday], "holiday")
        check(g("Gospel") == [.christian] && g("Contemporary Christian") == [.christian], "Christian and Gospel")
        check(g("News Talk") == [.news, .talk] && g("ESPN Radio") == [.sports], "talk, news and sports")
        check(g("Deep House") == [.electronic, .dance] && g("Smooth Jazz") == [.jazz], "electronic, dance and jazz")
        check(g("Alt Nation") == [.alternative] && g("Indie") == [.alternative], "alternative")
        check(g("Country") == [.country] && g("Bluegrass") == [.country], "country")
        check(g("Hits 1") == [] && g("The Pulse") == [] && g("Radio Station") == [] && g("SiriusXM") == [],
              "unknown stations get no genre")
        check(g("Lithium") == [] && g("Octane") == [], "channel brand names alone are not guessed")
        let rb = radio("KEXP", tags: ["alternative rock", "indie"])
        check(KyroRadioGenre.genres(for: rb) == [.alternative, .rock], "Internet Radio genres come from Radio Browser tags")
        let named = KyroRadioStation(id: UUID().uuidString, name: "Jazz FM", streamURL: nil)
        check(KyroRadioGenre.genres(for: named).isEmpty, "an Internet Radio station's name isn't read for genres")
        let channel = iptv("SiriusXM Ch 59 Willie's Roadhouse", category: "SiriusXM Country")
        check(KyroRadioGenre.genres(for: channel) == [.country], "IPTV genres come from the provider's name and category")
        check(KyroRadioGenre.allCases.count == 17 && Set(KyroRadioGenre.allCases.map(\.title)).count == 17, "seventeen distinct genres")
        check(KyroRadioGenre.allCases.allSatisfy { !$0.radioBrowserTag.isEmpty && !$0.catalogSearchTerms.isEmpty },
              "every genre has a Radio Browser tag and bounded catalog terms")
        check(KyroRadioGenre.allCases.allSatisfy { $0.catalogSearchTerms.count <= 5 }, "at most five catalog searches per provider")
    }

    private static func sources() {
        let rb = radio("KEXP")
        let sxm = iptv("SiriusXM Hits 1")
        let mc = iptv("Music Choice Pop", category: "Music Choice", collection: .musicChoice)
        let all: [KyroRadioStation] = [rb, sxm, mc]
        check(all.filter(KyroRadioGenreSource.all.accepts).count == 3, "All Sources")
        check(all.filter(KyroRadioGenreSource.internetRadio.accepts).map(\.id) == [rb.id], "Internet Radio only")
        check(all.filter(KyroRadioGenreSource.music(.siriusXM).accepts).map(\.id) == [sxm.id], "SiriusXM only")
        check(all.filter(KyroRadioGenreSource.music(.musicChoice).accepts).map(\.id) == [mc.id], "Music Choice only")
        check(all.filter(KyroRadioGenreSource.music(.stingray).accepts).isEmpty, "Stingray: none here")
        check(!KyroRadioGenreSource.internetRadio.includesIPTV && !KyroRadioGenreSource.music(.siriusXM).includesInternetRadio,
              "a single source never queries the others")
    }

    // MARK: Channel numbers

    private static func channelNumbers() {
        let p = KyroRadioChannelNumber.parse
        check(p("SiriusXM Ch 26 Classic Vinyl") == 26 && p("SXM CH.2 Hits") == 2 && p("Channel 40 Deep Cuts") == 40
              && p("Chan #8 80s") == 8, "labelled numbers")
        check(p("026 | Classic Vinyl") == 26 && p("4 - Hits") == 4 && p("12: Country") == 12, "a leading number with a separator")
        check(p("Hits 1") == nil && p("#1 Hits") == nil && p("101.1 The Fox") == nil && p("80s on 8") == nil
              && p("Beach 26") == nil && p("Chill 2") == nil && p("2000s - Pop") == nil && p("106.7 - The Drive") == nil
              && p("Ch 101.1") == nil && p("3:16 Radio") == nil && p("Channel 0") == nil && p("Ch 12345") == nil,
              "numbers that are part of a name are never channel numbers")
        check(KyroRadioChannelNumber.number(for: radio("Channel 5 Radio")) == nil, "Internet Radio stations have no channel numbers")
        check(KyroRadioChannelNumber.number(for: iptv("SiriusXM Ch 5 Fifties")) == 5, "IPTV channel numbers")
        check(KyroRadioChannelNumber.searchedNumber("26") == 26 && KyroRadioChannelNumber.searchedNumber("ch 26") == 26
              && KyroRadioChannelNumber.searchedNumber("Hits") == nil, "searching by number")
        var state = KyroRadioCollectionsState()
        let id = try! state.create(name: "SiriusXM", now: date)
        for name in ["SiriusXM Ch 26 Classic Vinyl", "SiriusXM Hits 1", "SiriusXM Ch 2 Hits", "SiriusXM Ch 60 Outlaw Country"] {
            try! state.add(iptv(name), to: id)
        }
        try! state.add(radio("WXRT"), to: id)
        check(state.collection(id)!.hasChannelNumbers, "numeric sort offered with two or more numbers")
        state.setSort(.channelNumber, for: id)
        check(state.collection(id)!.orderedMembers.map(\.name) == ["SiriusXM Ch 2 Hits", "SiriusXM Ch 26 Classic Vinyl",
                                                                   "SiriusXM Ch 60 Outlaw Country", "SiriusXM Hits 1", "WXRT"],
              "numbered stations first in number order, the rest in custom order")
        check(state.collection(id)!.members.filter { $0.matches("26") }.map(\.name) == ["SiriusXM Ch 26 Classic Vinyl"],
              "search a collection by channel number")
        var one = KyroRadioCollectionsState()
        let single = try! one.create(name: "One", now: date)
        try! one.add(iptv("SiriusXM Ch 26 Classic Vinyl"), to: single)
        try! one.add(iptv("SiriusXM Hits 1"), to: single)
        one.setSort(.channelNumber, for: single)
        check(!one.collection(single)!.hasChannelNumbers && one.collection(single)!.orderedMembers.map(\.name)
              == ["SiriusXM Ch 26 Classic Vinyl", "SiriusXM Hits 1"], "one number isn't enough to sort by")
    }

    // MARK: Metadata

    /// The rules the IPTV open-time snapshot and any future engine event go
    /// through (Build 155's parser, unchanged).
    private static func metadataRules() {
        let t = KyroRadioTrackParser.timed
        check(t("Hits 1", nil, nil, "SiriusXM Hits 1") == nil, "a channel name is never a song")
        check(t("SiriusXM Hits 1", nil, nil, "SiriusXM Hits 1") == nil, "the station name is never a song")
        check(t("Unknown", "Unknown", nil, "Classic Vinyl") == nil, "generic values are rejected")
        check(t("", nil, nil, "Classic Vinyl") == nil && t(nil, nil, nil, "Classic Vinyl") == nil, "empty metadata is rejected")
        check(t("Hotel California", "Eagles", "Hotel California", "Classic Vinyl")?.artist == "Eagles", "a real song passes")
        check(t("http://example.com/now", nil, nil, "Radio") == nil, "a link is never a song")
        let guide = KyroRadioTrackParser.guide(title: "SiriusXM Hits 1", duration: 240, channelNames: ["SiriusXM Hits 1"])
        check(guide == nil, "a guide entry naming the channel is not a song")
        check(KyroRadioTrackParser.guide(title: "Morning Mash Up", duration: 3 * 3_600, channelNames: ["Hits 1"]) == nil,
              "a show title is not a song")
        check(KyroRadioTrackParser.guide(title: "Dua Lipa - Houdini", duration: 190, channelNames: ["Hits 1"]) != nil,
              "a single-song guide entry still works")
    }

    private static func layoutCompatibility() {
        // A Build 155 backup: no field for My Collections.
        var old: [String: BackupValue] = ["order": .string("sources,recentStations,favoriteStations,recentSongs")]
        for key in ["hideRecentStations", "hideFavoriteStations", "hideRecentSongs", "hideSources"] { old[key] = .bool(false) }
        old["hideRecentSongs"] = .bool(true)
        let restored = KyroRadioLibraryLayout(backup: .record(old))
        check(restored?.order == [.sources, .statistics, .recentStations, .favoriteStations,
                                  .mostListened, .favoriteGenres, .collections, .recentSongs]
              && restored?.hidden == [.recentSongs], "a Build 155 layout backup restores, with new shelves after their anchors")
        var layout = KyroRadioLibraryLayout()
        layout.hidden = [.collections]
        check(KyroRadioLibraryLayout(backup: layout.backupValue) == layout, "Build 156 layout round-trip")
        var extra = old
        extra["hideEverything"] = .bool(true)
        check(KyroRadioLibraryLayout(backup: .record(extra)) == nil, "unknown layout fields are refused")
        var missing = old
        missing["hideSources"] = nil
        check(KyroRadioLibraryLayout(backup: .record(missing)) == nil, "a Build 155 field can't be missing")
        let stored = try! JSONEncoder().encode(["order": ["recentSongs", "recentStations", "favoriteStations", "sources"], "hidden": []])
        let decoded = try! JSONDecoder().decode(KyroRadioLibraryLayout.self, from: stored)
        check(decoded.order == [.recentSongs, .recentStations, .favoriteStations, .mostListened,
                                .favoriteGenres, .collections, .sources, .statistics],
              "a saved Build 155 layout keeps its order and gains the new sections")
    }

    private static func organization() {
        var prefs = KyroRadioOrganizationPreferences()
        check(prefs.showChannelNumbers, "channel numbers show by default")
        prefs.showChannelNumbers = false
        check(KyroRadioOrganizationPreferences(backup: prefs.backupValue) == prefs, "organization round-trip")
        check(KyroRadioOrganizationPreferences(backup: .record(["showChannelNumbers": .string("no")])) == nil, "wrong type refused")
        if case .record(let fields) = prefs.backupValue {
            check(fields.keys.allSatisfy { !SettingsBackupSafety.isSensitiveName($0) }, "organization keys are safe")
        }
    }

    // MARK: Source contracts

    private static func contracts(root: String) throws {
        func source(_ path: String) throws -> String { try String(contentsOfFile: root + "/iosApp/iosApp/Kyro/" + path, encoding: .utf8) }
        let player = try source("Radio/KyroRadioPlayer.swift")
        check(player.components(separatedBy: "AVPlayer(playerItem:").count == 2, "still one AVPlayer per station")
        func code(_ text: String) -> String {
            text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        }
        let engine = code(try source("Radio/KyroIPTVAudioEngine.swift"))
        // Build 159: the opt-in song recognizer reads the same session's decoded-audio tap,
        // only through installSongTap(); still one load and no network session here.
        check(engine.components(separatedBy: "engine.load(url:").count == 2 && !engine.contains("URLSession")
              && engine.components(separatedBy: "installAudioTap").count <= 2
              && (!engine.contains("installAudioTap") || engine.contains("func installSongTap()")),
              "IPTV metadata checks open no second connection; the only tap is the opt-in song tap")
        check(engine.contains("updates=none") && !engine.contains("snapshot?.title ?? ") && !engine.contains("\\(url"),
              "the journal records metadata presence only, never titles or addresses")
        check(player.contains("if station.iptv != nil { return .levelingOnly }"), "IPTV still reports leveling only, never a working EQ")
        let effects = try source("Radio/KyroRadioEffectsViews.swift")
        check(effects.contains("Reconnect to Apply Leveling"), "IPTV keeps the explicit Reconnect to Apply action")
        for path in ["Radio/KyroRadioCollections.swift", "Radio/KyroRadioCollectionsViews.swift", "Radio/KyroRadioGenreViews.swift",
                     "Radio/KyroRadioGenres.swift"] {
            let text = code(try source(path))
            check(!text.contains("URLSession") && !text.contains("AVPlayer(") && !text.contains("AetherEngine()")
                  && !text.contains("Timer.publish") && !text.contains("Timer.scheduled"),
                  "\(path): no new stream, network session or polling")
        }
        let resolver = try source("Radio/KyroRadioCollectionsViews.swift")
        check(resolver.contains("music.collection(of: channel)") && resolver.contains("active.contains(providerID)"),
              "collections respect hidden categories, excluded providers and the music classification")
        check(resolver.contains("musicChannels(providerID: providerID, ids: batch)"), "IPTV members resolve by ID through the catalog index")
        let genres = try source("Radio/KyroRadioGenreViews.swift")
        check(genres.contains("limit: Self.rowsPerQuery") && genres.contains("maxResults") && genres.contains("Self.cache[key]"),
              "IPTV genre lookups are bounded and cached per catalog revision")
        let views = try source("Radio/KyroRadioViews.swift")
        check(views.contains("KyroRadioGenreChips(open: open)") && !views.contains("loadGenresIfNeeded"),
              "Discover shows unified genres without the old tag request")
        check(views.contains("case .collections: KyroRadioCollectionsPage()") && views.contains("KyroRadioGenrePage(genre: genre)"),
              "collection and genre pages are reachable")
        check(views.contains("var section: KyroRadioView.Section = .library") && views.contains("case library, discover, history"),
              "Library stays first")
        let home = try source("Radio/KyroRadioLibraryHome.swift")
        check(home.contains("case .collections: KyroRadioCollectionsShelf(open: open)") && home.contains("link(\"My Collections\""),
              "My Collections in Library and its destinations")
        check(!home.contains(".onAppear") && !home.contains("player.play("), "entering Library still starts no audio")
        let iptvActions = try source("Radio/KyroIPTVMusic.swift")
        check(iptvActions.contains("KyroRadioAddToCollectionMenu(station: station)") && iptvActions.contains("Move to Music Source"),
              "IPTV channel menus offer Add to Collection")
        let info = try source("Radio/KyroRadioPlayerActions.swift")
        check(info.contains("KyroRadioNowPlayingCollections(station: station)"), "Now Playing offers Add to Collection")
        check(info.contains("action(\"slider.vertical.3\", \"EQ\""), "the Build 155 EQ control is unchanged")
        let backup = try source("Radio/KyroRadioBackupSettings.swift")
        for id in ["radio.collections", "radio.organization"] { check(backup.contains("\"\(id)\""), "\(id) is backed up") }
        check(backup.contains("collections.update { $0.merge(restored) }"), "restoring collections merges, never replaces")
        let project = try String(contentsOfFile: root + "/iosApp/project.yml", encoding: .utf8)
        check(project.contains("revision: f470d8dc610537929c83ef31877287e9d2ad9d28"), "AetherEngine stays at the reviewed revision")
        check(project.components(separatedBy: "MARKETING_VERSION: \"1.0.160\"").count == 5
              && project.components(separatedBy: "CURRENT_PROJECT_VERSION: 160").count == 5, "all four iOS products are 1.0.160 (160)")
        let resolved = try String(contentsOfFile: root + "/iosApp/Silo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
                                  encoding: .utf8)
        check(resolved.contains("9c87af0231fd1403654c14a0e867fe8aa43c5bea") && resolved.contains("f470d8dc610537929c83ef31877287e9d2ad9d28"),
              "FFmpegBuild 3.12.1 and the engine pin are unchanged")
    }

    // MARK: Engine-proposal response (for the shell script)

    /// Kyro's Internet Radio EQ response at each band centre for the Rock
    /// preset, and the libavfilter chain the engine proposal would build.
    private static func printEQResponse() {
        let settings = KyroRadioEQSettings(enabled: true, preset: .rock)
        let gains = settings.gains
        let freqs = KyroRadioEQ.frequencies
        var parts: [String] = []
        for (index, f) in freqs.enumerated() where gains[index] != 0 {
            let g = String(format: "%.2f", gains[index])
            switch index {
            case 0: parts.append("lowshelf=f=\(Int(f)):t=q:w=1.41:g=\(g)")
            case freqs.count - 1: parts.append("highshelf=f=\(Int(f)):t=q:w=1.41:g=\(g)")
            default: parts.append("equalizer=f=\(Int(f)):t=q:w=1.41:g=\(g)")
            }
        }
        print("CHAIN " + parts.joined(separator: ","))
        for f in [64.0, 250, 1_000, 4_000, 8_000] {
            let db = KyroRadioEQProcessor.response(gains: gains, at: f, sampleRate: 48_000)
            print("KYRO \(Int(f)) \(String(format: "%.3f", db))")
        }
    }
}
#endif
