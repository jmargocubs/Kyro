#if os(iOS) || KYRO_STANDALONE_TESTS
import Foundation
import Observation

struct KyroRadioCustomSource: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var playlist: URL
    var guide: URL?
    var enabled = true
    var automaticRefresh = true
    /// Build 159: an optional logo address for sources Kyro has no bundled logo for.
    var logo: URL? = nil

    var brand: KyroRadioSourceBrand { .custom(name: name, playlist: playlist, logo: logo) }
    /// iHeartRadio playlists carry iHeart's own numeric station IDs as `tvg-id`.
    var usesIHeartServices: Bool { brand == .iHeartRadio }
}

struct KyroRadioProgramme: Codable, Equatable, Sendable {
    var channel: String
    var title: String
    var start: Date
    var end: Date
    var summary: String? = nil
    var host: String? = nil
}

enum KyroRadioCustomParser {
    // Namespaced, deterministic identity deliberately excludes stream URLs.
    static func identity(source: UUID, key: String) -> String {
        let bytes = Array((source.uuidString + "|" + key).utf8)
        func hash(_ seed: UInt64) -> String {
            var h = seed
            for b in bytes { h = (h ^ UInt64(b)) &* 1099511628211 }
            return String(format: "%016llx", h)
        }
        let s = hash(14695981039346656037) + hash(7809847782465536322)
        return "\(s.prefix(8))-\(s.dropFirst(8).prefix(4))-\(s.dropFirst(12).prefix(4))-\(s.dropFirst(16).prefix(4))-\(s.suffix(12))"
    }

    static func playlist(_ data: Data, source: KyroRadioCustomSource) throws -> [KyroRadioStation] {
        guard data.count <= 16_000_000,
              let text = String(data: data, encoding: .utf8), text.hasPrefix("#EXTM3U") else {
            throw Failure.message("Use an extended M3U station playlist, not a stream manifest.")
        }
        let regex = try NSRegularExpression(pattern: #"([\w-]+)="([^"]*)""#)
        var pending: (String, [String: String])?
        var headers: [String: String] = [:]
        var result: [KyroRadioStation] = []
        var seen = Set<String>()
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#EXTINF:") {
                var attributes: [String: String] = [:]
                for m in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    if let k = Range(m.range(at: 1), in: line), let v = Range(m.range(at: 2), in: line) {
                        attributes[String(line[k]).lowercased()] = String(line[v])
                    }
                }
                // Commas inside quoted attributes are not title separators.
                var quoted = false
                var name = ""
                for i in line.indices {
                    if line[i] == "\"" { quoted.toggle() }
                    if line[i] == ",", !quoted { name = String(line[line.index(after: i)...]); break }
                }
                pending = (KyroRadioStation.clean(name), attributes)
                headers = [:]
            } else if line.hasPrefix("#EXTVLCOPT:http-user-agent=") {
                headers["User-Agent"] = String(line.dropFirst("#EXTVLCOPT:http-user-agent=".count))
            } else if line.hasPrefix("#EXTVLCOPT:http-referrer=") {
                headers["Referer"] = String(line.dropFirst("#EXTVLCOPT:http-referrer=".count))
            } else if !line.hasPrefix("#"), let item = pending {
                pending = nil
                let parts = line.split(separator: "|", maxSplits: 1).map(String.init)
                guard let url = KyroRadioStation.webURL(parts.first), !item.0.isEmpty else { continue }
                if parts.count == 2 {
                    for pair in parts[1].split(separator: "&") {
                        let p = pair.split(separator: "=", maxSplits: 1).map(String.init)
                        if p.count == 2, let key = ["User-Agent", "Referer", "Origin"].first(where: { $0.lowercased() == p[0].lowercased() }) {
                            headers[key] = p[1].removingPercentEncoding ?? p[1]
                        }
                    }
                }
                headers = headers.filter { !$0.value.contains("\r") && !$0.value.contains("\n") && $0.value.count <= 1024 }
                let guideID = item.1["tvg-id"].flatMap { $0.isEmpty ? nil : $0 }
                let id = identity(source: source.id, key: guideID ?? item.0.lowercased())
                guard seen.insert(id).inserted else { continue }
                var station = KyroRadioStation(id: id, name: item.0, streamURL: url,
                    favicon: KyroRadioStation.webURL(item.1["tvg-logo"]),
                    tags: KyroRadioStation.tags(item.1["radio-genre"] ?? item.1["genre"]),
                    isHLS: url.pathExtension.lowercased() == "m3u8" || url.path.hasSuffix("/hls"))
                station.customSourceID = source.id
                station.customSourceName = source.name
                station.customGuideID = guideID
                station.customGroup = item.1["group-title"]
                station.streamHeaders = headers.isEmpty ? nil : headers
                result.append(station)
                if result.count >= 20_000 { break }
            }
        }
        guard !result.isEmpty else { throw Failure.message("No HTTP audio stations found. Check the playlist URL.") }
        return result
    }

    enum Failure: LocalizedError {
        case message(String)
        var errorDescription: String? { switch self { case .message(let text): return text } }
    }
}

/// Build 159: saved directory details for one source.
struct KyroRadioDetailsFile: Codable, Sendable {
    var date: Date
    var stations: [String: KyroRadioStationDetails]
}

// XMLTV is schedule data only. Never pass it to the song metadata pipeline.
final class KyroRadioXMLTV: NSObject, XMLParserDelegate {
    var names: [String: Set<String>] = [:]
    var programmes: [KyroRadioProgramme] = []
    private var channel = ""
    private var attributes: [String: String] = [:]
    private var field = ""
    private var text = ""
    private var title = ""
    private var summary: String?
    private var host: String?
    private var channelsByName: [String: Set<String>] = [:]
    private var channelOccurrences: [String: Int] = [:]
    private let formatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMddHHmmss Z"; return f
    }()
    static func parse(_ data: Data) throws -> KyroRadioXMLTV {
        guard data.count <= 24_000_000 else { throw KyroRadioCustomParser.Failure.message("XMLTV exceeds 24 MB.") }
        let result = KyroRadioXMLTV()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = result
        guard parser.parse() else { throw KyroRadioCustomParser.Failure.message("Invalid XMLTV. Stations remain playable.") }
        return result
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes attributeDict: [String: String]) {
        field = elementName; text = ""
        if elementName == "channel" {
            channel = attributeDict["id"] ?? ""
            channelOccurrences[channel, default: 0] += 1
        }
        if elementName == "programme" { attributes = attributeDict; title = ""; summary = nil; host = nil }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        let limit = field == "desc" ? 4_096 : 1_024
        if text.count < limit { text += string.prefix(limit - text.count) }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        if elementName == "display-name" {
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            names[channel, default: []].insert(name)
            channelsByName[name, default: []].insert(channel)
        }
        if elementName == "title" { title = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if elementName == "desc", summary == nil { summary = cleanField(text) }
        if elementName == "presenter", host == nil { host = cleanField(text) }
        if elementName == "programme", programmes.count < 100_000,
           let start = formatter.date(from: attributes["start"] ?? ""), let end = formatter.date(from: attributes["stop"] ?? ""), end > start {
            programmes.append(.init(channel: attributes["channel"] ?? "", title: title, start: start, end: end, summary: summary, host: host))
        }
        field = ""; text = ""
    }
    private func cleanField(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
    func matchedChannel(_ station: KyroRadioStation) -> String? {
        if let id = station.customGuideID, names[id] != nil {
            return channelOccurrences[id] == 1 ? id : nil
        }
        let matches = channelsByName[station.name] ?? []
        guard matches.count == 1, let id = matches.first, channelOccurrences[id] == 1 else { return nil }
        return id
    }
}

actor KyroRadioCustomFeedLoader {
    struct Snapshot: Codable, Sendable { var stations: [KyroRadioStation]; var programmes: [String: [KyroRadioProgramme]]; var date: Date; var warning: String? }
    private func fetch(_ url: URL, limit: Int) async throws -> Data {
        var request = URLRequest(url: url); request.timeoutInterval = 30
        let (file, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode) else {
            throw KyroRadioCustomParser.Failure.message("Feed unavailable. Check its address and access permissions; cached stations are retained.")
        }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= limit else { throw KyroRadioCustomParser.Failure.message("Feed is too large.") }
        return try Data(contentsOf: file)
    }
    /// iHeartRadio directory details for `ids`, 500 per request, stopping at
    /// the first failure (nil when nothing arrived).
    func directory(ids: [String]) async -> [String: KyroRadioStationDetails]? {
        var result: [String: KyroRadioStationDetails] = [:]
        let session = URLSession(configuration: .ephemeral)
        for start in stride(from: 0, to: min(ids.count, 20 * KyroIHeartDirectory.batchSize), by: KyroIHeartDirectory.batchSize) {
            let batch = Array(ids[start..<min(start + KyroIHeartDirectory.batchSize, ids.count)])
            guard let url = KyroIHeartDirectory.url(ids: batch) else { continue }
            var request = URLRequest(url: url); request.timeoutInterval = 30
            request.setValue("Kyro Radio", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { break }
            result.merge(KyroIHeartDirectory.parse(data, requested: Set(batch))) { _, new in new }
            if Task.isCancelled { break }
        }
        return result.isEmpty ? nil : result
    }

    func refresh(_ source: KyroRadioCustomSource) async throws -> Snapshot {
        let stations = try KyroRadioCustomParser.playlist(await fetch(source.playlist, limit: 16_000_000), source: source)
        var programmes: [String: [KyroRadioProgramme]] = [:]
        var warning: String?
        if let url = source.guide {
            do {
                let xml = try KyroRadioXMLTV.parse(await fetch(url, limit: 24_000_000))
                let grouped = Dictionary(grouping: xml.programmes, by: \.channel)
                for station in stations {
                    if let id = xml.matchedChannel(station) { programmes[station.id] = grouped[id] }
                }
            } catch { warning = "XMLTV unavailable; stations remain playable." }
        }
        return .init(stations: stations, programmes: programmes, date: Date(), warning: warning)
    }
}

@MainActor @Observable
final class KyroRadioCustomSources {
    static let shared = KyroRadioCustomSources()
    static let key = "kyrox.radio.customSources.v1"
    var sources: [KyroRadioCustomSource] = []
    private(set) var snapshots: [UUID: KyroRadioCustomFeedLoader.Snapshot] = [:]
    private(set) var errors: [UUID: String] = [:]
    private(set) var refreshing = Set<UUID>()
    private(set) var revision = 0
    private let loader = KyroRadioCustomFeedLoader()
    private let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("KyroRadioSources")
    /// Build 159: directory details by source, then station ID (iHeartRadio only).
    private(set) var details: [UUID: KyroRadioDetailsFile] = [:]
    private(set) var enriching = Set<UUID>()
    /// Enabled sources' stations with directory details applied, rebuilt only when
    /// a feed, details or the source list changes (never per view update).
    private(set) var stationsBySource: [UUID: [KyroRadioStation]] = [:]
    private var indexes: [UUID: (revision: Int, index: KyroRadioCustomSourceIndex)] = [:]
    var stations: [KyroRadioStation] { sources.filter(\.enabled).flatMap { stationsBySource[$0.id] ?? [] } }

    func source(_ id: UUID?) -> KyroRadioCustomSource? { id.flatMap { id in sources.first { $0.id == id } } }

    private func rebuild(_ id: UUID) {
        let table = details[id]?.stations ?? [:]
        stationsBySource[id] = (snapshots[id]?.stations ?? []).map { station in
            KyroIHeartDirectory.apply(station.customGuideID.flatMap { table[$0] }, to: station)
        }
        indexes[id] = nil
    }

    /// The browse index for one source, built off the main thread and reused
    /// until the source's stations change.
    func index(for id: UUID) async -> KyroRadioCustomSourceIndex {
        if let cached = indexes[id], cached.revision == revision { return cached.index }
        let stations = stationsBySource[id] ?? []
        let built = await Task.detached(priority: .userInitiated) { KyroRadioCustomSourceIndex(stations) }.value
        indexes[id] = (revision, built)
        return built
    }
    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key), let saved = try? JSONDecoder().decode([KyroRadioCustomSource].self, from: data) { sources = saved }
    }
    func save(_ source: KyroRadioCustomSource) {
        if let i = sources.firstIndex(where: { $0.id == source.id }) { sources[i] = source }
        else if sources.count < 20 { sources.append(source) }
        persist()
    }
    func delete(_ id: UUID) {
        sources.removeAll { $0.id == id }; snapshots[id] = nil; errors[id] = nil; details[id] = nil
        stationsBySource[id] = nil; indexes[id] = nil; persist()
    }
    private func persist() { revision += 1; if let data = try? JSONEncoder().encode(sources) { UserDefaults.standard.set(data, forKey: Self.key) } }
    func hydrate(refresh: Bool = true) async {
        for source in sources {
            if snapshots[source.id] == nil {
                let file = directory.appendingPathComponent(source.id.uuidString + ".json")
                let cached = await Task.detached { () -> KyroRadioCustomFeedLoader.Snapshot? in
                    guard let data = try? Data(contentsOf: file) else { return nil }
                    return try? JSONDecoder().decode(KyroRadioCustomFeedLoader.Snapshot.self, from: data)
                }.value
                snapshots[source.id] = cached
                let detailsFile = directory.appendingPathComponent(source.id.uuidString + "-details.json")
                details[source.id] = await Task.detached { () -> KyroRadioDetailsFile? in
                    guard let data = try? Data(contentsOf: detailsFile), data.count <= 8_000_000 else { return nil }
                    return try? JSONDecoder().decode(KyroRadioDetailsFile.self, from: data)
                }.value
                rebuild(source.id)
                if cached != nil { revision += 1 }
            }
            if refresh, source.enabled, source.automaticRefresh, Date().timeIntervalSince(snapshots[source.id]?.date ?? .distantPast) > 86400 { await self.refresh(source) }
            if refresh, source.enabled { await enrichIfNeeded(source) }
        }
    }
    func refresh(_ source: KyroRadioCustomSource) async {
        guard refreshing.insert(source.id).inserted else { return }
        defer { refreshing.remove(source.id) }
        do {
            let snapshot = try await loader.refresh(source)
            guard sources.contains(source) else { return }
            snapshots[source.id] = snapshot; errors[source.id] = snapshot.warning
            rebuild(source.id)
            revision += 1
            KyroRadioLibrary.shared.refreshDetails(stationsBySource[source.id] ?? snapshot.stations)
            let file = directory.appendingPathComponent(source.id.uuidString + ".json")
            await Task.detached {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
            }.value
        } catch { errors[source.id] = error.localizedDescription }
    }
    func resolve(_ station: KyroRadioStation) -> KyroRadioStation? {
        guard let id = station.customSourceID, sources.contains(where: { $0.id == id && $0.enabled }) else { return nil }
        return stationsBySource[id]?.first { $0.id == station.id }
    }

    // MARK: Directory details (Build 159)

    /// iHeartRadio sources: genres, city and state from iHeart's own station
    /// directory, matched by station ID. At most 15 requests of 500 IDs, once a
    /// week, when Radio opens or the source refreshes; the last details stay
    /// if a refresh fails.
    func enrichIfNeeded(_ source: KyroRadioCustomSource, force: Bool = false) async {
        guard source.usesIHeartServices, source.enabled, !enriching.contains(source.id),
              let stations = snapshots[source.id]?.stations, !stations.isEmpty else { return }
        if !force, let date = details[source.id]?.date, Date().timeIntervalSince(date) < KyroIHeartDirectory.refreshInterval { return }
        enriching.insert(source.id)
        defer { enriching.remove(source.id) }
        let ids = Array(Set(stations.compactMap(\.customGuideID))).sorted()
        guard let table = await loader.directory(ids: ids) else { return }
        guard sources.contains(where: { $0.id == source.id }) else { return }
        let file = KyroRadioDetailsFile(date: Date(), stations: table)
        details[source.id] = file
        rebuild(source.id)
        revision += 1
        KyroRadioLibrary.shared.refreshDetails(stationsBySource[source.id] ?? [])
        let url = directory.appendingPathComponent(source.id.uuidString + "-details.json")
        await Task.detached {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(file) { try? data.write(to: url, options: [.atomic]) }
        }.value
    }
}

extension KyroRadioCustomSources {
    // Export names, identities and refresh preferences only. Even seemingly
    // public feed paths can embed tokens; no address is assumed portable.
    static func portable(_ sources: [KyroRadioCustomSource]) -> [KyroRadioCustomSource] {
        sources.map { source in
            var copy = source
            copy.playlist = URL(string: "https://example.invalid/reenter-radio-feed")!
            copy.guide = nil; copy.enabled = false
            return copy
        }
    }
    static var backupSetting: BackupSetting {
        BackupSetting(id: "radio.customSources", group: .radio, title: "Custom Radio source preferences (addresses excluded)",
            validate: { decodeBackup($0) != nil },
            read: { encodeBackup(shared.sources) },
            write: { value in
                guard let restored = decodeBackup(value) else { throw KyroRadioCustomParser.Failure.message("Invalid Radio source preferences") }
                for source in restored {
                    if var current = shared.sources.first(where: { $0.id == source.id }) {
                        current.name = source.name; current.automaticRefresh = source.automaticRefresh; shared.save(current)
                    } else { shared.save(source) }
                }
            }, label: { _ in "Source names and refresh preferences; re-enter feed addresses on a new device" })
    }
    static func encodeBackup(_ sources: [KyroRadioCustomSource]) -> BackupValue {
        .array(sources.prefix(20).map { source in
            .record(["id": .string(source.id.uuidString), "name": .string(String(source.name.prefix(64))),
                     "automatic": .bool(source.automaticRefresh)])
        })
    }
    static func decodeBackup(_ value: BackupValue) -> [KyroRadioCustomSource]? {
        guard case .array(let rows) = value, rows.count <= 20 else { return nil }
        var result: [KyroRadioCustomSource] = []
        var seen = Set<UUID>()
        for row in rows {
            guard case .record(let fields) = row, Set(fields.keys) == ["id", "name", "automatic"],
                  case .string(let id)? = fields["id"], let uuid = UUID(uuidString: id), seen.insert(uuid).inserted,
                  case .string(let name)? = fields["name"], !name.isEmpty, name.count <= 64,
                  case .bool(let automatic)? = fields["automatic"] else { return nil }
            result.append(.init(id: uuid, name: name, playlist: URL(string: "https://example.invalid/reenter-radio-feed")!,
                                enabled: false, automaticRefresh: automatic))
        }
        return result
    }
}
#endif
