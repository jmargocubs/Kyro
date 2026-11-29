#if KYRO_STANDALONE_TESTS
import Foundation

@main struct KyroBuild158HostChecks {
    @MainActor static func main() async throws {
        let source = KyroRadioCustomSource(name: "iHeart", playlist: URL(string: "https://example.com/radio")!)
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let stations = try KyroRadioCustomParser.playlist(data, source: source)
        precondition(stations.count == 7044)
        precondition(Set(stations.map(\.id)).count == stations.count)
        precondition(stations.allSatisfy { $0.iptv == nil && $0.customSourceID == source.id && $0.isPlayable })
        let xml = try KyroRadioXMLTV.parse(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
        precondition(xml.names.count == 6077 && xml.programmes.count == 35220)
        precondition(stations.filter { xml.matchedChannel($0) != nil }.count == 5706)
        var second = source; second.id = UUID()
        let other = try KyroRadioCustomParser.playlist(data, source: second)
        precondition(Set(stations.map(\.id)).isDisjoint(with: other.map(\.id)))
        let fixture = "#EXTM3U\n#EXTINF:-1 tvg-id=\"stable\" genre=\"rock\",One\n#EXTVLCOPT:http-user-agent=KyroTest\nhttps://example.com/a.mp3\n"
        let before = try KyroRadioCustomParser.playlist(Data(fixture.utf8), source: source)[0]
        let after = try KyroRadioCustomParser.playlist(Data(fixture.replacingOccurrences(of: "a.mp3", with: "b.aac").utf8), source: source)[0]
        precondition(before.id == after.id && before.streamURL != after.streamURL)
        precondition(before.streamHeaders?["User-Agent"] == "KyroTest")
        precondition(before.tags == ["rock"])
        precondition(KyroRadioActivityIdentity(station: before, verifiedTrack: nil).source == "iHeart")
        let portable = KyroRadioCustomSources.portable([source])[0]
        precondition(!portable.enabled && portable.guide == nil && portable.playlist.host == "example.invalid")
        let restored = KyroRadioCustomSources.decodeBackup(KyroRadioCustomSources.encodeBackup([source]))!
        precondition(restored[0].id == source.id && restored[0].playlist != source.playlist)
        let defaults = UserDefaults(suiteName: "kyro158-test-\(UUID())")!
        let library = KyroRadioLibrary(defaults: defaults)
        library.setFavorite(before, true); library.recordPlay(before); library.refreshDetails([after]); library.reload()
        precondition(library.favorites.first?.station.streamURL == after.streamURL)
        precondition(library.history.first?.id == before.id)
        let member = KyroRadioCollectionMember(station: before)!
        let savedMember = try JSONDecoder().decode(KyroRadioCollectionMember.self, from: JSONEncoder().encode(member))
        precondition(savedMember.id == before.id && savedMember.station?.customSourceID == source.id)
        let snapshot = KyroRadioCustomFeedLoader.Snapshot(stations: [after], programmes: [:], date: Date(), warning: nil)
        let savedSnapshot = try JSONDecoder().decode(KyroRadioCustomFeedLoader.Snapshot.self, from: JSONEncoder().encode(snapshot))
        precondition(savedSnapshot.stations[0] == after)
        precondition(!SettingsBackupSafety.isSuspiciousValue(KyroRadioCustomSources.encodeBackup([source])))
        precondition(KyroRadioActivityIdentity(station: before, verifiedTrack: nil).song == nil)
        do { _ = try KyroRadioXMLTV.parse(Data("<tv><broken>".utf8)); preconditionFailure("Invalid XML accepted") } catch {}
        let unavailable = KyroRadioCustomSource(name: "Unavailable", playlist: URL(string: "http://127.0.0.1:9/radio.m3u")!)
        do { _ = try await KyroRadioCustomFeedLoader().refresh(unavailable); preconditionFailure("Unavailable feed accepted") } catch {}
        for invalid in ["", "#EXTM3U\n#EXT-X-TARGETDURATION:6\nsegment.ts", "#EXTM3U\n#EXTINF:-1,No\nfile:///bad"] {
            do { _ = try KyroRadioCustomParser.playlist(Data(invalid.utf8), source: source); preconditionFailure("Invalid accepted") } catch {}
        }
        print("Build 158: real 7,044-station M3U, 35,220-programme XMLTV, exact matching, source isolation, stable IDs, headers, privacy, statistics and favorite/history persistence passed.")
    }
}
#endif
