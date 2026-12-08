#if os(tvOS) || KYRO_TV_GUIDE_HOST_CHECKS
import Foundation

// Experimental 6: the rules behind the guide-first Live TV page, the player shortcuts and the
// category order. Free of SwiftUI and the engine so the host checks run them on the Mac.

// MARK: - Category order

/// Which audience a provider category is labelled for, read only from the label's leading region
/// code ("USA | Sports", "US: Locals", "[UK] Sport", "EN | 4K UHD", a flag). A word elsewhere in the
/// name never counts: "Replay | USA Network" is not a USA category, and "US Open" is not a code.
enum LiveTVCategoryRegion: Int, Comparable, Sendable {
    case usa = 0
    case english = 1
    case other = 2

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    private static let usaCodes: Set<String> = ["US", "USA", "UNITED STATES", "U S", "U S A"]
    private static let englishCodes: Set<String> = [
        "UK", "GB", "UNITED KINGDOM", "EN", "ENG", "ENGLISH", "CA", "CAN", "CANADA",
        "AU", "AUS", "AUSTRALIA", "NZ", "IE", "IRL", "IRELAND",
    ]
    private static let usaFlags: Set<String> = ["US"]
    private static let englishFlags: Set<String> = ["GB", "CA", "AU", "NZ", "IE"]
    private static let delimiters: [Character] = ["|", ":", "│", "┃", "»", "▎", "•"]

    static func classify(_ category: String) -> Self {
        let name = category.trimmingCharacters(in: .whitespacesAndNewlines)
        if let flag = leadingFlag(name) {
            if usaFlags.contains(flag) { return .usa }
            if englishFlags.contains(flag) { return .english }
            return .other
        }
        guard let code = leadingCode(name) else { return .other }
        if usaCodes.contains(code) { return .usa }
        if englishCodes.contains(code) { return .english }
        return .other
    }

    /// The region code before the first delimiter, upper-cased, or nil when the label does not
    /// start with one. At most three short words, letters only.
    static func leadingCode(_ name: String) -> String? {
        var prefix: Substring
        if let open = name.first, open == "[" || open == "(" {
            let close: Character = open == "[" ? "]" : ")"
            guard let end = name.firstIndex(of: close) else { return nil }
            prefix = name[name.index(after: name.startIndex)..<end]
        } else if let index = name.firstIndex(where: delimiters.contains) {
            prefix = name[..<index]
        } else if let dash = name.range(of: " - ") {
            prefix = name[..<dash.lowerBound]
        } else if let dash = name.firstIndex(of: "-"), name.distance(from: name.startIndex, to: dash) <= 3 {
            // "US-ESPN": a dash right after a two- or three-letter code.
            prefix = name[..<dash]
        } else {
            return nil
        }
        let words = prefix.split(whereSeparator: { $0 == " " || $0 == "." }).map { $0.uppercased() }
        guard !words.isEmpty, words.count <= 3,
              words.allSatisfy({ !$0.isEmpty && $0.count <= 9 && $0.allSatisfy(\.isLetter) }) else { return nil }
        return words.joined(separator: " ")
    }

    /// ISO region of a leading flag emoji (two regional indicator symbols).
    static func leadingFlag(_ name: String) -> String? {
        let scalars = Array(name.unicodeScalars.prefix(2))
        guard scalars.count == 2, scalars.allSatisfy({ (0x1F1E6...0x1F1FF).contains($0.value) }) else { return nil }
        return String(scalars.compactMap { UnicodeScalar($0.value - 0x1F1E6 + 65).map(Character.init) })
    }
}

/// Live TV's default category order: the viewer's pinned categories in their order, then USA,
/// then other English-language categories, then everything else. Each group keeps the provider's
/// own order. Nothing is hidden or dropped.
enum TVLiveCategoryDefaultOrder {
    static func arranged(_ providerOrder: [String], pinned: [String]) -> [String] {
        let available = Set(providerOrder)
        var seen = Set<String>()
        let first = pinned.filter { available.contains($0) && seen.insert($0).inserted }
        let rest = providerOrder.filter { seen.insert($0).inserted }
        let regions = rest.map(LiveTVCategoryRegion.classify)
        let grouped = zip(rest, regions).enumerated()
            .sorted { lhs, rhs in
                lhs.element.1 != rhs.element.1 ? lhs.element.1 < rhs.element.1 : lhs.offset < rhs.offset
            }
            .map(\.element.0)
        return first + grouped
    }

    /// Categories in the order the provider listed them: first appearance in the channel list.
    static func providerOrder(of categories: some Sequence<String>) -> [String] {
        var seen = Set<String>()
        return categories.filter { seen.insert($0).inserted }
    }
}

// MARK: - Previous channel

/// The player's Previous Channel. Built from successful plays only (Live TV records a channel when
/// it reaches playing), so a channel that failed to start never becomes "previous".
enum TVLiveChannelHistory {
    /// The most recent distinct channel other than the one playing.
    static func previous(current: String?, recent: [String]) -> String? {
        recent.first { $0 != current }
    }

    /// The label under the focused button: "Last · ESPN".
    static func label(previousName: String?) -> String {
        previousName.map { "Last · \($0)" } ?? "No Previous Channel"
    }
}

// MARK: - Mute

/// Mute keeps the stream and the connection; only the engine's output volume changes.
struct TVLiveMuteState: Equatable {
    private(set) var isMuted = false
    private(set) var restoreVolume: Float = 1

    /// The volume the engine should use after the toggle.
    mutating func toggle(currentVolume: Float) -> Float {
        if isMuted {
            isMuted = false
            return restoreVolume > 0 ? restoreVolume : 1
        }
        restoreVolume = currentVolume > 0 ? currentVolume : 1
        isMuted = true
        return 0
    }

    /// A new engine session starts at the remembered level, muted or not.
    var volumeForNewSession: Float { isMuted ? 0 : restoreVolume }
}

// MARK: - Guide-first page

enum TVLiveGuideShortIdentity {
    private static let prefix = "\u{1}kyro-short:"

    /// Xtream short EPG is requested by stream ID; a missing XMLTV ID must not make the result
    /// unreadable or accidentally join it to another channel's numeric XMLTV ID. The control
    /// prefix cannot appear in an XMLTV attribute. These overlays never persist to XMLTV/SQLite.
    static func streamAlias(guideID: String?, streamID: Int?) -> String? {
        guard (guideID ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let streamID, streamID > 0 else { return nil }
        return prefix + String(streamID)
    }

    static func isStreamAlias(_ key: String) -> Bool { key.hasPrefix(prefix) }
}

/// Which sidebar entry the guide shows.
enum TVLiveGuideFilter: Hashable, Sendable {
    case favorites
    case all
    case category(String)

    var title: String {
        switch self {
        case .favorites: "Favorites"
        case .all: "All Channels"
        case .category(let name): name
        }
    }

    var category: String? {
        if case .category(let name) = self { return name }
        return nil
    }

    /// One token for journal lines (`key=value`, no spaces): favorites, all, or the category name.
    var journalName: String {
        switch self {
        case .favorites: "favorites"
        case .all: "all"
        case .category(let name): "category:" + name.replacingOccurrences(of: " ", with: "_")
        }
    }
}

/// Absolute instants, not wall-clock minutes or a programme ID. Moving vertically does not
/// change the cursor; a refresh can replace the listing beneath it without moving focus.
enum TVLiveGuideTime: Equatable {
    case live
    case browsing(Date)

    func instant(now: Date) -> Date {
        switch self {
        case .live: now
        case .browsing(let time): time
        }
    }

    mutating func move(_ direction: Int, through spans: [TVLiveGuideSpan], now: Date) -> Bool {
        guard direction == -1 || direction == 1 else { return false }
        let selected = instant(now: now)
        guard let current = spans.firstIndex(where: { $0.contains(selected) }) else { return false }
        if spans[current].listing == nil {
            // A long gap (including an entirely unlisted event channel) is still a timeline.
            let step = selected.addingTimeInterval(Double(direction) * 30 * 60)
            if spans[current].contains(step) {
                let crossesNow = selected < now && now <= step || step <= now && now < selected
                self = crossesNow ? .live : .browsing(step)
                return true
            }
        }
        guard
              spans.indices.contains(current + direction) else { return false }
        let next = spans[current + direction]
        let previousInstant = next.end.addingTimeInterval(-min(60, next.end.timeIntervalSince(next.start) / 2))
        self = next.contains(now) ? .live : .browsing(direction < 0 ? previousInstant : next.start)
        return true
    }
}

/// A row partitions the timeline into real listings and explicit gaps. The supplied listing
/// indices refer to the original records (including original times for details and replay).
struct TVLiveGuideSpan: Equatable {
    let start: Date
    let end: Date
    let listing: Int?

    func contains(_ date: Date) -> Bool { start <= date && date < end }

    static func row(_ listings: [DateInterval], in window: DateInterval) -> [Self] {
        let ordered = listings.enumerated()
            .filter { $0.element.duration > 0 && $0.element.end > window.start && $0.element.start < window.end }
            .sorted { a, b in
                a.element.start == b.element.start ? a.offset < b.offset : a.element.start < b.element.start
            }
        var unique: [(offset: Int, element: DateInterval)] = []
        for entry in ordered where unique.last?.element.start != entry.element.start { unique.append(entry) }

        var result: [Self] = []
        var cursor = window.start
        for i in unique.indices {
            let entry = unique[i]
            let start = max(window.start, entry.element.start)
            let nextStart = i + 1 < unique.count ? unique[i + 1].element.start : window.end
            let end = min(window.end, entry.element.end, nextStart)
            guard end > start else { continue }
            if cursor < start { result.append(Self(start: cursor, end: start, listing: nil)) }
            result.append(Self(start: start, end: end, listing: entry.offset))
            cursor = end
        }
        if cursor < window.end { result.append(Self(start: cursor, end: window.end, listing: nil)) }
        return result
    }

    /// Intersect with the *viewport*, not just the larger data window. The title can then
    /// start at the visible leading edge even when the programme started hours earlier.
    func visible(in viewport: DateInterval) -> DateInterval? {
        let left = max(start, viewport.start)
        let right = min(end, viewport.end)
        return right > left ? DateInterval(start: left, end: right) : nil
    }
}

/// The guide page's navigation: which list is chosen, where focus returns on Back, and which
/// channel the preview starts with. Browsing never retunes; only choosing a channel does.
struct TVLiveGuideHomeState: Equatable {
    private(set) var filter: TVLiveGuideFilter = .all
    /// The sidebar entry focus returns to on Back.
    private(set) var sidebarFocus: TVLiveGuideFilter = .all
    /// The guide row focus returns to after full screen, per filter.
    private(set) var rowFocus: [TVLiveGuideFilter: String] = [:]
    /// The programme focused in that row, per filter, so re-entry lands on the same cell.
    private(set) var programFocus: [TVLiveGuideFilter: String] = [:]
    private(set) var isInGuide = false
    /// Experimental 10: the sidebar entry that Back is returning real focus to, until its row is
    /// enabled in the committed view tree (`sidebarEntryReady`). See `TVLiveGuideSidebarFocus`.
    private(set) var sidebarHandoff: TVLiveGuideFilter?

    init(filter: TVLiveGuideFilter = .all) {
        self.filter = filter
        sidebarFocus = filter
    }

    /// The viewer chose a sidebar entry: its channels fill the guide and focus moves there.
    mutating func choose(_ next: TVLiveGuideFilter) {
        filter = next
        sidebarFocus = next
        isInGuide = true
        sidebarHandoff = nil
    }

    mutating func focusedRow(_ channelID: String) {
        rowFocus[filter] = channelID
        programFocus[filter] = nil
        isInGuide = true
        sidebarHandoff = nil
    }

    /// A programme cell in the guide has focus.
    mutating func focusedProgram(_ programID: String, on channelID: String) {
        rowFocus[filter] = channelID
        programFocus[filter] = programID
        isInGuide = true
        sidebarHandoff = nil
    }

    /// The programme to restore in the remembered row, when one was focused there.
    var restoredProgramID: String? { programFocus[filter] }

    /// Moving through the sidebar shows that entry's channels in the guide. It never retunes.
    mutating func focusedSidebar(_ entry: TVLiveGuideFilter) {
        filter = entry
        sidebarFocus = entry
        isInGuide = false
        sidebarHandoff = nil
    }

    /// Back from the guide returns to the sidebar entry it came from. False when already there,
    /// so Back leaves Live TV.
    mutating func back() -> Bool {
        guard isInGuide else { return false }
        isInGuide = false
        sidebarFocus = filter
        return true
    }

    /// Marquee's Back from the guide (Experimental 10): `back()`, and the remembered entry is owed
    /// real focus. Nothing is written here; the entry's row writes once it is enabled.
    mutating func backToSidebar() -> Bool {
        guard back() else { return false }
        sidebarHandoff = sidebarFocus
        return true
    }

    /// A sidebar row reports whether it is enabled, from the committed view tree. True exactly once:
    /// for the entry Back is returning to, enabled, in sidebar mode. The caller then makes the one
    /// focus write. A handoff that is no longer wanted (the guide was entered again, or focus
    /// reached the sidebar some other way) has already been cleared.
    mutating func sidebarEntryReady(_ entry: TVLiveGuideFilter, isEnabled: Bool) -> Bool {
        guard isEnabled, !isInGuide, sidebarHandoff == entry else { return false }
        sidebarHandoff = nil
        return true
    }

    /// The row the guide restores in `rowIDs`, or its first.
    func restoredRow(in rowIDs: [String]) -> String? {
        if let id = rowFocus[filter], rowIDs.contains(id) { return id }
        return rowIDs.first
    }

    /// The channel the preview resumes on entry: the last one that really played, when it is
    /// still in the catalog. Never an arbitrary channel.
    static func resumeChannel(recent: [String], available: Set<String>) -> String? {
        recent.first(where: available.contains)
    }
}

// MARK: - Back to the sidebar (Experimental 8)

/// Experimental 7 physical test: Back from a category's guide unfolded the sidebar but the remote
/// still drove the guide; the viewer had to press Left. Cause: Back cleared `isInGuide` (which
/// re-enables the sidebar) and wrote the sidebar focus one main-queue turn later. The run loop
/// can drain the main queue before SwiftUI commits that update, so the write named a row that was
/// still disabled. The binding then held the sidebar entry while real focus stayed on the grid;
/// writing the same value again changes nothing.
///
/// Experimental 8 added a router so remote input that still reaches the grid while the page is in
/// sidebar mode moves through categories instead of channels. Experimental 8 then claimed the
/// entry with up to five timed writes, and Experimental 9 disabled the grid for up to 700 ms so the
/// engine would move focus. Both failed on the Apple TV (IMG_9207): real focus stayed on the grid,
/// the sidebar showed only its muted selection, and Up left for the top menu.
///
/// Experimental 10 causes, from the code (the device journal will confirm which one fired):
/// - **Three owners wrote focus on one Back.** `TVLiveTVView.handleBack` queued a write one
///   main-queue turn later, which an event handler drains before SwiftUI commits the enabled
///   sidebar; the guide then started its own claim or release; and the router wrote again. A
///   write that names a still-disabled row leaves the binding naming the sidebar while real focus
///   stays on the grid, after which writing that value again does nothing.
/// - **Back released the top menu before focus left the grid.** `onGuideFocusChanged(false)` ran
///   in the Back handler, so the bar was enabled while the grid still held focus. Up then had a
///   native target above the grid (the Live TV tab) and left the page; the Experimental 9 grid
///   was also disabled, so its Up handler could not run.
/// - **Disabling the focused grid** (Experimental 9) broke the repository rule "never disable a
///   control while it can hold focus", and the unfold animation began at opacity 0.
///
/// The Experimental 10 contract has one owner and one write, after the fact, with no timers:
/// - Back only changes state (`TVLiveGuideHomeState.backToSidebar`): the sidebar is shown at
///   once (no unfold animation), and the entry is owed focus.
/// - That entry's row reports `isEnabled` from the committed tree. The first report that it is
///   enabled makes the single write (`sidebarEntryReady`).
/// - The top menu is inert exactly while the grid reports real focus (`guideOwnsDirections`), so
///   Up can never leave from the grid, and becomes reachable from the sidebar's top.
/// - The grid is never disabled. It draws white only with real focus inside the guide.
/// - If the write still does not land, this router is the user-driven fallback: each press makes
///   one write (Up/Down to the neighbour, Left to the entry) and Right or Select re-enter.
enum TVLiveGuideSidebarFocus {
    enum Move: Equatable { case up, down, left, right, select }

    enum Action: Equatable {
        /// Give real focus to this sidebar entry.
        case focusSidebar(TVLiveGuideFilter)
        /// Re-enter the guide on the chosen list.
        case enterGuide
        /// Not sidebar mode: the guide handles the input itself.
        case guide
    }

    /// Favorites, All Channels, then the visible categories: the sidebar's order.
    static func entries(categories: [String]) -> [TVLiveGuideFilter] {
        [.favorites, .all] + categories.map(TVLiveGuideFilter.category)
    }

    /// Input that reached the grid. Only while the grid holds real focus and the page is in
    /// sidebar mode is it redirected; then Up and Down move through categories from the one the
    /// guide came from, Left stays on it, and Right or Select re-enter the guide.
    static func route(_ move: Move, gridHasFocus: Bool, isInGuide: Bool,
                      current: TVLiveGuideFilter, entries: [TVLiveGuideFilter]) -> Action {
        guard gridHasFocus, !isInGuide else { return .guide }
        switch move {
        case .up: return .focusSidebar(neighbor(of: current, offset: -1, in: entries))
        case .down: return .focusSidebar(neighbor(of: current, offset: 1, in: entries))
        case .left: return .focusSidebar(entries.contains(current) ? current : entries.first ?? current)
        case .right, .select: return .enterGuide
        }
    }

    /// The entry `offset` away, held at either end. A list no longer shown goes to the first entry.
    static func neighbor(of current: TVLiveGuideFilter, offset: Int, in entries: [TVLiveGuideFilter]) -> TVLiveGuideFilter {
        guard let index = entries.firstIndex(of: current) else { return entries.first ?? current }
        return entries[min(max(index + offset, 0), entries.count - 1)]
    }

    /// The grid draws its white selection only while it really holds focus inside the guide, never
    /// from a binding alone and never in sidebar mode.
    static func gridDrawsSelection(gridHasFocus: Bool, isInGuide: Bool) -> Bool {
        gridHasFocus && isInGuide
    }

    /// The guide owns the remote's directions, and the top menu is inert, exactly while the grid
    /// reports real focus. Back does not change it; focus leaving the grid does.
    static func guideOwnsDirections(gridHasFocus: Bool) -> Bool { gridHasFocus }

    /// Experimental 11: Back's one handoff still runs one turn after the entry reported ready only
    /// if the page is still in sidebar mode on that entry. Re-entering the guide, or the viewer
    /// already moving to another entry, drops it, so a late handoff never pulls focus back.
    static func handoffStillWanted(isInGuide: Bool, sidebarFocus: TVLiveGuideFilter, entry: TVLiveGuideFilter) -> Bool {
        !isInGuide && sidebarFocus == entry
    }
}

// MARK: - Alternate feeds setting

/// How many alternate feeds the player offers: five, or ten when the viewer asked for more. Moved
/// from Player Settings to the main Settings; the stored value is the same key, so nothing is
/// migrated and nothing is lost.
enum TVAlternateFeedLimit {
    static let storageKey = "kyro.tv.smartStream.expandedAlternates"
    static let standard = 5
    static let expanded = 10

    static func limit(expanded: Bool) -> Int { expanded ? Self.expanded : standard }

    static func limit(in defaults: UserDefaults) -> Int {
        limit(expanded: defaults.bool(forKey: storageKey))
    }
}

// MARK: - Stream facts

/// Technical facts about the playing stream, in words a viewer reads at a glance. Only values the
/// engine measured: anything unknown is left out, never guessed.
struct TVLiveStreamFacts: Equatable {
    var width = 0
    var height = 0
    var frameRate: Double?
    var videoCodec: String?
    var audioCodec: String?
    var audioChannels = 0
    var isAtmos = false
    var bitrateMbps: Double?
    var engine: String?
    var bufferSeconds: Double?
    var restarts: Int?
    var droppedFrames: Int?

    static func resolution(height: Int) -> String? {
        switch height {
        case ..<1: nil
        case 2000...: "4K"
        case 1000...: "1080p"
        case 700...: "720p"
        default: "\(height)p"
        }
    }

    static func videoCodecName(_ codec: String?) -> String? {
        guard let codec = codec?.lowercased(), !codec.isEmpty else { return nil }
        switch codec {
        case "h264", "avc", "avc1": return "H.264"
        case "hevc", "h265", "hvc1", "hev1": return "HEVC"
        case "mpeg2video", "mpeg2": return "MPEG-2"
        case "av1": return "AV1"
        case "vp9": return "VP9"
        default: return codec.uppercased()
        }
    }

    static func audioCodecName(_ codec: String?, isAtmos: Bool = false) -> String? {
        guard let codec = codec?.lowercased(), !codec.isEmpty else { return nil }
        if isAtmos { return "Dolby Atmos" }
        switch codec {
        case "ac3": return "Dolby Digital"
        case "eac3": return "Dolby Digital Plus"
        case "aac", "aac_latm": return "AAC"
        case "mp2": return "MP2"
        case "mp3", "mp3float": return "MP3"
        case "dts", "dca": return "DTS"
        case "opus": return "Opus"
        case "flac": return "FLAC"
        default: return codec.uppercased()
        }
    }

    static func channelLayout(_ channels: Int) -> String? {
        switch channels {
        case ..<1: nil
        case 1: "Mono"
        case 2: "Stereo"
        case 6: "5.1"
        case 8: "7.1"
        default: "\(channels) ch"
        }
    }

    static func frameRateText(_ rate: Double?) -> String? {
        guard let rate, rate.isFinite, rate > 1 else { return nil }
        return String(format: "%.4g fps", rate)
    }

    /// Short chips for the player's technical row, in reading order.
    var chips: [String] {
        [engine, Self.resolution(height: height), Self.audioCodecName(audioCodec, isAtmos: isAtmos),
         Self.channelLayout(audioChannels), Self.videoCodecName(videoCodec), Self.frameRateText(frameRate)]
            .compactMap { $0 }
    }

    /// Label and value pairs for Player Settings' Stream section.
    var rows: [(String, String)] {
        var rows: [(String, String)] = []
        if width > 0, height > 0 { rows.append(("Resolution", "\(width) × \(height)")) }
        if let rate = Self.frameRateText(frameRate) { rows.append(("Frame rate", rate)) }
        if let codec = Self.videoCodecName(videoCodec) { rows.append(("Video", codec)) }
        let audio = [Self.audioCodecName(audioCodec, isAtmos: isAtmos), Self.channelLayout(audioChannels)].compactMap { $0 }
        if !audio.isEmpty { rows.append(("Audio", audio.joined(separator: " · "))) }
        if let bitrateMbps, bitrateMbps > 0 { rows.append(("Bit rate", String(format: "%.1f Mbps", bitrateMbps))) }
        if let engine { rows.append(("Engine", engine)) }
        if let bufferSeconds { rows.append(("Buffer", String(format: "%.1f s", bufferSeconds))) }
        if let restarts { rows.append(("Reconnects", "\(restarts)")) }
        if let droppedFrames { rows.append(("Dropped frames", "\(droppedFrames)")) }
        return rows
    }
}

#endif
