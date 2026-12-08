#if os(tvOS)
import AetherEngine
import SwiftUI

/// Live TV's landing page on Apple TV (Experimental 6, after IMG_9118 and the IMG_9127 recordings):
/// a sidebar of lists, a live preview with what is on, and a full guide below it.
///
/// - Moving through the sidebar only changes which channels the guide lists; playback continues.
/// - Right (or Select) enters the guide. As in the reference, the sidebar then folds away and the
///   guide takes the width. Every programme is its own focus target: Left and Right move through
///   time (Left goes back into catch-up where the channel has it), Up and Down between channels,
///   and the timeline scrolls with focus. The panel beside the preview describes the focused
///   programme; the preview keeps playing.
/// - Select on what is on now plays that channel in the preview, and on the channel already playing
///   opens it full screen in the same session. Select on a past programme with catch-up replays it
///   full screen. Select on anything else shows its details and never starts unavailable playback.
/// - Back from the guide returns to the sidebar entry it came from (`TVLiveGuideHomeState`), which
///   also remembers the channel and programme per list.
/// - On entry the preview resumes the last channel that really played, when it is still listed.
///
/// Marquee uses a single focus owner for the entered grid. Absolute times select passive cells,
/// so neither an EPG refresh nor a longer cell can change the selected channel or time.
struct TVLiveGuideHomeView: View {
    @Bindable var service: LiveTVService
    /// The viewer's visible channels (hidden channels and categories already removed).
    let channels: [LiveTVChannel]
    /// Visible categories in display order: pinned, then USA, English, the rest.
    let categories: [String]
    let categoryCounts: [String: Int]
    let allCount: Int
    let focus: FocusState<TVLiveTVBrowseFocus?>.Binding
    @Binding var state: TVLiveGuideHomeState
    let showInformation: (LiveTVChannel) -> Void
    @Binding var query: String
    let searchResults: [LiveTVChannel]?
    let isSearching: Bool
    let categoryActions: (String) -> [TVLiveTVCategoryMenuAction]
    let performCategoryAction: (TVLiveTVCategoryMenuAction, String) -> Void
    let hideGuideChannel: (LiveTVChannel) -> Void
    /// Experimental 10: the grid's real focus, reported by the focus engine (the shell's top menu
    /// is inert exactly while it is true).
    var gridFocusChanged: (Bool) -> Void = { _ in }

    @State private var rows: [LiveTVChannel] = []
    /// Row index by channel ID, so focus restoration never walks a large list.
    @State private var rowIndex: [String: Int] = [:]
    @State private var rowsFilter: TVLiveGuideFilter?
    @State private var artwork: [String: LiveTVChannel] = [:]
    @State private var resumeChecked = false
    /// The guide window's anchor, fixed while the page is up so cells never jump under focus.
    @State private var windowAnchor = Date.now
    /// The clock for the now line and programme states.
    @State private var now = Date.now
    @State private var scroll = ScrollPosition()
    @State private var gridOffset = CGPoint.zero
    @State private var detail: TVLiveGuideProgramDetail?
    @State private var notice: String?
    @State private var guideTime: [TVLiveGuideFilter: TVLiveGuideTime] = [:]
    @State private var viewportAnchor = Date.now
    @State private var firstVisibleRow = 0
    /// Experimental 8: whether the guide grid holds real focus, as the focus engine reports it.
    /// The focus binding alone can name a sidebar entry while the grid still has focus.
    @State private var gridHasRealFocus = false
    /// Experimental 11: the sidebar's focus scope. Back's single handoff asks the focus engine to
    /// re-evaluate default focus here, the native path Settings' rail Back uses on the device.
    @Namespace private var sidebarFocusScope
    @Environment(\.resetFocus) private var resetFocus

    private var usesTimeCursor: Bool { AppEdition.current == .marqueeTV }

    private static let sidebarWidth: CGFloat = 430
    private static let rowHeight: CGFloat = 74
    private static let rowSpacing: CGFloat = 10
    private static let channelColumn: CGFloat = 300
    private static let pointsPerMinute: CGFloat = 11
    /// Catch-up reach inside the page; the player's Earlier Programs reaches the full retention.
    private static let lookBack: TimeInterval = 3 * 60 * 60
    private static let lookAhead: TimeInterval = 6 * 60 * 60

    private struct RowsKey: Equatable {
        let filter: TVLiveGuideFilter
        let catalog: Int
        let visible: Int
        let favorites: Set<String>
        let search: [LiveTVChannel]?
    }

    private var timeline: LiveTVGuideTimeline {
        LiveTVGuideTimeline(now: windowAnchor, timeZone: .current, lookBack: Self.lookBack,
                            lookAhead: Self.lookAhead, pointsPerMinute: Self.pointsPerMinute)
    }

    /// The channel the preview shows: playing inline, or behind the full-screen player it opened.
    private var previewChannel: LiveTVChannel? {
        switch service.presentation.phase {
        case .inline(let channel): channel
        case .presented(let channel, .list): service.presentation.canReturnToPreview ? channel : nil
        default: nil
        }
    }

    private var isInline: Bool { service.presentation.isInline }

    var body: some View {
        HStack(alignment: .top, spacing: state.isInGuide && usesTimeCursor ? 0 : 30) {
            if usesTimeCursor {
                // Keep the sidebar's scroll position so Back can restore a category well
                // below the fold. Only one region can own directions while in the grid.
                sidebar
                    .frame(width: state.isInGuide ? 0 : Self.sidebarWidth, alignment: .trailing)
                    .clipped()
                    .opacity(state.isInGuide ? 0 : 1)
                    .disabled(state.isInGuide)
                    .accessibilityHidden(state.isInGuide)
            } else if !state.isInGuide {
                sidebar.transition(.move(edge: .leading).combined(with: .opacity))
            }
            VStack(alignment: .leading, spacing: 16) {
                header
                if usesTimeCursor { anchoredGuide } else { guide }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            // Always a target inside this section (the radio focus trap was a default that pointed
            // into another section).
            .defaultFocus(focus, gridEntry, priority: .userInitiated)
            .focusSection()
        }
        // Marquee folds the sidebar away with an animation, but shows it again at once: Back's
        // focus target must be opaque and at its final frame when it is enabled (Experimental 10).
        .animation(usesTimeCursor && !state.isInGuide ? nil : .easeOut(duration: 0.2), value: state.isInGuide)
        .onChange(of: focus.wrappedValue) { old, new in
            guard usesTimeCursor else { return }
            traceFocus(from: old, to: new)
        }
        .onAppear {
            windowAnchor = .now
            now = .now
            viewportAnchor = now
            service.presentation.inlineHostAppeared()
        }
        .onDisappear { service.presentation.inlineHostDisappeared() }
        .task(id: RowsKey(filter: state.filter, catalog: service.channelCatalogRevision,
                          visible: channels.count, favorites: service.favoriteChannelIDs, search: searchResults)) {
            // Moving quickly through the sidebar rebuilds only where the viewer rests.
            if !usesTimeCursor, !rows.isEmpty { try? await Task.sleep(for: .milliseconds(160)) }
            guard !Task.isCancelled else { return }
            rebuildRows()
        }
        .task(id: service.channelCatalogRevision) {
            artwork = Self.artwork(for: channels)
            resumeIfNeeded()
        }
        .onChange(of: service.selectedProviderID) {
            guard usesTimeCursor else { return }
            guideTime = [:]
            firstVisibleRow = 0
            returnToLiveGuide()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(usesTimeCursor ? 15 : 30))
                guard !Task.isCancelled else { return }
                now = .now
                if usesTimeCursor, cursor == .live, abs(now.timeIntervalSince(viewportAnchor)) >= 25 * 60 {
                    returnToLiveGuide()
                }
            }
        }
        .task(id: usesTimeCursor && state.isInGuide ? restoredRowID : nil) {
            // Try the provider's existing short EPG only for the channel the viewer rests on.
            // A future listing alone does not mean the current slot is covered.
            guard usesTimeCursor, state.isInGuide, let channel = selectedGuideChannel else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, service.isGuideChannelSettled(channel),
                  !programs(for: channel).contains(where: { $0.start <= now && $0.end > now }) else { return }
            await service.refreshShortEPG(for: channel)
        }
        .sheet(item: $detail) { detail in
            TVLiveGuideProgramSheet(detail: detail, now: now) {
                self.detail = nil
                watch(detail.channel)
            }
        }
    }

    // MARK: Rows

    private func rebuildRows() {
        let filter = state.filter
        let next = channels(for: filter)
        let filterChanged = rowsFilter != filter
        rows = next
        rowsFilter = filter
        rowIndex = Dictionary(next.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        if filterChanged {
            if usesTimeCursor {
                firstVisibleRow = rowIndex[restoredRowID ?? ""] ?? 0
                viewportAnchor = cursor.instant(now: now)
            } else {
                revealRestoredPosition()
            }
        }
    }

    /// The remembered row at the top and the timeline at now, before focus enters.
    private func revealRestoredPosition() {
        let index = restoredRowID.flatMap { rowIndex[$0] } ?? 0
        let stride = Self.rowHeight + Self.rowSpacing
        let x = max(0, timeline.x(for: now) - 3 * Self.pointsPerMinute * 10)
        scroll.scrollTo(point: CGPoint(x: x, y: max(0, CGFloat(index - 1)) * stride))
    }

    /// The row focus returns to in the current list: the one last focused there, or the first.
    private var restoredRowID: String? {
        if let id = state.rowFocus[state.filter], rowIndex[id] != nil { return id }
        return rows.first?.id
    }

    /// Where focus enters the guide: the remembered programme, else what is on now in the
    /// remembered row, else that row's "No information" cell.
    private var gridEntry: TVLiveTVBrowseFocus {
        if usesTimeCursor { return .guideGrid }
        guard let id = restoredRowID, let index = rowIndex[id] else { return .guideRow("") }
        let listings = programs(for: rows[index])
        if let programID = state.restoredProgramID, listings.contains(where: { $0.id == programID }) {
            return .guideProgram(id, programID)
        }
        if let current = listings.first(where: { LiveTVGuideProgramState($0, at: now) == .current }) {
            return .guideProgram(id, current.id)
        }
        if let next = listings.first(where: { LiveTVGuideProgramState($0, at: now) == .upcoming }) {
            return .guideProgram(id, next.id)
        }
        return .guideRow(id)
    }

    private func programs(for channel: LiveTVChannel) -> [EPGProgram] {
        if usesTimeCursor {
            _ = service.guideChannelRevision(for: channel)
            _ = service.guideRevision
            _ = service.guideResidencyRevision
        }
        return service.guidePrograms(for: channel, overlapping: timeline.interval)
    }

    private func channels(for filter: TVLiveGuideFilter) -> [LiveTVChannel] {
        if let searchResults {
            let visible = Set(channels.map(\.id))
            return searchResults.filter { channel in
                guard visible.contains(channel.id) else { return false }
                switch filter {
                case .all: return true
                case .favorites: return service.favoriteChannelIDs.contains(channel.id)
                case .category(let name): return channel.category == name
                }
            }
        }
        switch filter {
        case .favorites:
            let visible = Set(channels.map(\.id))
            return service.favoriteChannels.filter { visible.contains($0.id) }
        case .all:
            return channels
        case .category(let name):
            return channels.filter { $0.category == name }
        }
    }

    /// The first channel in each category stands in for the category's artwork.
    private static func artwork(for channels: [LiveTVChannel]) -> [String: LiveTVChannel] {
        var artwork: [String: LiveTVChannel] = [:]
        for channel in channels where artwork[channel.category] == nil && channel.logoURL != nil {
            artwork[channel.category] = channel
        }
        return artwork
    }

    private func rules(for channel: LiveTVChannel) -> TVReplayRules {
        TVReplayRules(support: channel.archive, panelZoneKnown: service.archive.panelZone(for: channel) != nil)
    }

    // MARK: Playback

    /// Resumes the last channel that reached playing, once per visit, only when nothing else plays.
    private func resumeIfNeeded() {
        guard !resumeChecked, !channels.isEmpty else { return }
        resumeChecked = true
        guard case .idle = service.presentation.phase, !KyroRadioPlayer.shared.isActive else { return }
        let recent = service.recentlyWatchedRecords.map(\.channelID)
        let available = Set(channels.map(\.id))
        guard let id = TVLiveGuideHomeState.resumeChannel(recent: recent, available: available),
              let channel = channels.first(where: { $0.id == id }) else { return }
        KyroLifecycleJournal.record("livetv", "guide_resume", "")
        service.playGuidePreview(channel)
    }

    private func watch(_ channel: LiveTVChannel) {
        notice = nil
        if previewChannel?.id == channel.id, isInline, service.playerSession.activeArchive == nil {
            service.expandGuidePreview()
        } else if previewChannel?.id == channel.id, isInline {
            // A replay in the preview: back to live on the same session.
            service.returnToLive()
        } else if !service.playGuidePreview(channel) {
            // The preview could not take the stream (Picture in Picture owns it): open the player.
            service.choose(channel, from: .list)
        }
    }

    private func select(_ program: EPGProgram, on channel: LiveTVChannel) {
        switch LiveTVGuideProgramState(program, at: .now) {
        case .current:
            watch(channel)
        case .past:
            let rules = rules(for: channel)
            let entry = rules.entry(for: program, now: .now)
            guard entry.isPlayable else {
                detail = TVLiveGuideProgramDetail(channel: channel, program: program,
                                                  note: entry.availability.reason)
                return
            }
            notice = service.playGuideCatchUp(entry, on: channel)
                ? nil : "Your provider isn’t answering replay requests right now."
        case .upcoming:
            detail = TVLiveGuideProgramDetail(channel: channel, program: program, note: nil)
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                nowPlayingCard
                if usesTimeCursor {
                    Label {
                        TextField("Search channels", text: $query)
                            .textFieldStyle(.plain)
                            .focused(focus, equals: .search)
                    } icon: {
                        Image(systemName: "magnifyingglass")
                    }
                    .font(.system(size: 23))
                    .padding(.horizontal, 16)
                    .frame(height: 58)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                }
                sidebarRow(.favorites, title: "Favorites", count: service.favoriteChannelIDs.isEmpty ? 0
                           : service.favoriteChannels.count) {
                    Image(systemName: "star.fill")
                }
                sidebarRow(.all, title: "All Channels", count: allCount) {
                    Image(systemName: "square.grid.2x2.fill")
                }
                Rectangle().fill(Color.white.opacity(0.10)).frame(height: 1).padding(.vertical, 6)
                ForEach(categories, id: \.self) { category in
                    sidebarRow(.category(category), title: category, count: categoryCounts[category, default: 0]) {
                        if let channel = artwork[category] {
                            LiveTVChannelLogo(channel: channel, size: CGSize(width: 44, height: 30), placeholderStyle: .clear)
                        } else {
                            Image(systemName: "rectangle.stack.fill")
                        }
                    }
                    .contextMenu {
                        if usesTimeCursor {
                            ForEach(categoryActions(category), id: \.self) { action in
                                Button(role: action == .hide ? .destructive : nil) {
                                    performCategoryAction(action, category)
                                } label: {
                                    Label(action.title, systemImage: action.symbol)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 12).padding(.horizontal, 10)
        }
        .scrollClipDisabled()
        .frame(width: Self.sidebarWidth)
        .defaultFocus(focus, .guideFilter(state.sidebarFocus), priority: .userInitiated)
        .focusSection()
        .focusScope(sidebarFocusScope)
    }

    @ViewBuilder
    private var nowPlayingCard: some View {
        if let channel = previewChannel {
            Button { watch(channel) } label: {
                HStack(spacing: 16) {
                    LiveTVChannelLogo(channel: channel, size: CGSize(width: 82, height: 48), placeholderStyle: .clear)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("NOW PLAYING").font(.system(size: 16, weight: .heavy)).opacity(0.6)
                        Text(channel.name).font(.system(size: 23, weight: .semibold)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chart.bar.fill").foregroundStyle(KyroTheme.live)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            .buttonStyle(TVGuideSidebarStyle(isSelected: false, prominent: true))
            .focused(focus, equals: .guidePreview)
            .accessibilityLabel("Now playing, \(channel.name). Select for full screen.")
            .padding(.bottom, 6)
        }
    }

    private func sidebarRow<Icon: View>(_ filter: TVLiveGuideFilter, title: String, count: Int,
                                        @ViewBuilder icon: () -> Icon) -> some View {
        Button {
            // The sidebar folds away only once focus has reached the guide, so the focused entry
            // is never removed under the focus engine.
            if usesTimeCursor, state.filter != filter { state.focusedSidebar(filter) }
            if rowsFilter != state.filter { rebuildRows() }
            let target = gridEntry
            DispatchQueue.main.async { focus.wrappedValue = target }
        } label: {
            HStack(spacing: 16) {
                icon().frame(width: 44, height: 30)
                Text(title).font(.system(size: 23, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 8)
                if count > 0 {
                    Text(count.formatted()).font(.system(size: 20, weight: .medium).monospacedDigit()).opacity(0.65)
                }
            }
            .padding(.horizontal, 16).frame(height: 58)
        }
        .buttonStyle(TVGuideSidebarStyle(isSelected: state.filter == filter, prominent: false))
        .focused(focus, equals: .guideFilter(filter))
        .prefersDefaultFocus(usesTimeCursor && state.sidebarFocus == filter, in: sidebarFocusScope)
        .background {
            if usesTimeCursor {
                TVGuideSidebarEntryReadiness(entry: filter, ready: sidebarEntryReady)
            }
        }
    }

    // MARK: Preview and programme information

    private var header: some View {
        HStack(alignment: .top, spacing: 30) {
            preview
            programInfo
            Spacer(minLength: 0)
        }
        .frame(height: 288)
    }

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.black)
            if isInline, let aether = (service.playerSession.engine as? AetherLiveTVEngine)?.engine {
                // Mounted only while the stream is inline: the full-screen player binds the same
                // engine, and this surface binds again when it comes back.
                AetherPlayerSurface(engine: aether)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .allowsHitTesting(false)
            }
            previewStatus
        }
        .frame(width: 512, height: 288)
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.12))
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var previewStatus: some View {
        if previewChannel == nil {
            VStack(spacing: 12) {
                Image(systemName: "play.tv").font(.system(size: 44, weight: .medium))
                Text("Choose a channel in the guide to start watching.")
                    .font(.system(size: 22, weight: .medium)).multilineTextAlignment(.center)
            }
            .foregroundStyle(Color.white.opacity(0.7))
            .padding(30)
        } else {
            switch service.playerSession.state {
            case .connecting, .buffering:
                ProgressView().tint(.white)
            case .failed:
                VStack(spacing: 10) {
                    Image(systemName: "tv.slash").font(.system(size: 38))
                    Text(service.playerSession.errorMessage ?? LiveTVPlaybackFailure.unknown.message)
                        .font(.system(size: 20)).multilineTextAlignment(.center).lineLimit(3)
                }
                .padding(24)
            case .playing, .paused, .stopped:
                EmptyView()
            }
        }
    }

    /// The focused programme while browsing the guide; otherwise what the preview plays.
    private var focusedListing: (channel: LiveTVChannel, program: EPGProgram)? {
        if usesTimeCursor {
            guard gridSelectionVisible, let channel = selectedGuideChannel,
                  let listing = anchoredRow(channel).listing(at: cursor.instant(now: now)) else { return nil }
            return (channel, listing)
        }
        guard case .guideProgram(let channelID, let programID)? = focus.wrappedValue,
              let index = rowIndex[channelID] else { return nil }
        let channel = rows[index]
        return programs(for: channel).first { $0.id == programID }.map { (channel, $0) }
    }

    @ViewBuilder
    private var programInfo: some View {
        if let listing = focusedListing {
            programText(channel: listing.channel, title: listing.program.title, start: listing.program.start,
                        end: listing.program.end, summary: listing.program.summary,
                        badge: badge(for: listing.program, on: listing.channel))
        } else if usesTimeCursor, gridSelectionVisible, let channel = selectedGuideChannel {
            programText(channel: channel, title: guideGapTitle(channel), start: nil, end: nil,
                        summary: cursor == .live ? "Select to watch live." : "Select for channel options.",
                        badge: nil)
        } else if let channel = previewChannel {
            let pair = service.programPair(for: channel)
            if let current = pair.current {
                programText(channel: channel, title: current.title, start: current.startsAt, end: current.endsAt,
                            summary: current.summary, badge: .live, next: pair.next?.title)
            } else {
                programText(channel: channel, title: channel.name, start: nil, end: nil, summary: nil, badge: .live)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.filter.title).font(.system(size: 40, weight: .bold)).lineLimit(1)
                Text(rows.isEmpty ? "No channels here yet." : "\(rows.count.formatted()) channels")
                    .font(.system(size: 22)).opacity(0.7)
            }
        }
    }

    private enum Badge { case live, catchUp, past, upcoming }

    private func badge(for program: EPGProgram, on channel: LiveTVChannel) -> Badge {
        switch LiveTVGuideProgramState(program, at: now) {
        case .current: .live
        case .upcoming: .upcoming
        case .past: rules(for: channel).availability(program, now: now).isPlayable ? .catchUp : .past
        }
    }

    private func programText(channel: LiveTVChannel, title: String, start: Date?, end: Date?, summary: String?,
                             badge: Badge?, next: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                switch badge {
                case .live:
                    TVLiveOrReplayBadge(archive: previewChannel?.id == channel.id ? service.playerSession.activeArchive : nil)
                case .catchUp:
                    Label("CATCH-UP", systemImage: "clock.arrow.circlepath").font(.system(size: 20, weight: .heavy))
                case .past:
                    Text("ENDED").font(.system(size: 20, weight: .heavy)).opacity(0.6)
                case .upcoming:
                    Text("UPCOMING").font(.system(size: 20, weight: .heavy)).opacity(0.75)
                case nil:
                    EmptyView()
                }
                Text(channel.name).font(.system(size: 22, weight: .semibold)).opacity(0.75).lineLimit(1)
            }
            Text(title).font(.system(size: 40, weight: .bold)).lineLimit(2).minimumScaleFactor(0.8)
            if let start, let end {
                HStack(spacing: 16) {
                    Text(start.formatted(date: .omitted, time: .shortened) + " – " + end.formatted(date: .omitted, time: .shortened))
                    if badge == .live {
                        let length = end.timeIntervalSince(start)
                        TVKyroProgressLine(value: length > 0 ? min(max(now.timeIntervalSince(start) / length, 0), 1) : 0,
                                           height: 5).frame(width: 160)
                        Text("\(max(0, Int(end.timeIntervalSince(now) / 60))) min left").opacity(0.7)
                    } else if badge == .upcoming {
                        Text("in \(max(1, Int(start.timeIntervalSince(now) / 60))) min").opacity(0.7)
                    }
                }
                .font(.system(size: 22, weight: .medium))
            } else if badge != nil {
                Text("No program information").font(.system(size: 22)).opacity(0.6)
            }
            if let summary, !summary.isEmpty {
                Text(summary).font(.system(size: 21)).opacity(0.75).lineLimit(3)
            }
            if let next { Text("Up next  \(next)").font(.system(size: 20, weight: .medium)).opacity(0.6).lineLimit(1) }
        }
        .frame(maxWidth: 820, alignment: .leading)
    }

    // MARK: Guide

    private var cursor: TVLiveGuideTime { guideTime[state.filter] ?? .live }

    private var selectedGuideChannel: LiveTVChannel? {
        guard let id = restoredRowID, let index = rowIndex[id] else { return nil }
        return rows[index]
    }

    private struct AnchoredRow {
        let programs: [EPGProgram]
        let spans: [TVLiveGuideSpan]

        func listing(at time: Date) -> EPGProgram? {
            spans.first { $0.contains(time) }?.listing.map { programs[$0] }
        }
    }

    private func anchoredRow(_ channel: LiveTVChannel) -> AnchoredRow {
        let listings = programs(for: channel).filter { $0.end > $0.start }
        return AnchoredRow(programs: listings, spans: TVLiveGuideSpan.row(
            listings.map { DateInterval(start: $0.start, end: $0.end) }, in: timeline.interval
        ))
    }

    /// One native focus target. The channel labels and programme cells are passive; changing the
    /// selection or replacing a SQLite/short-guide row never changes the tvOS focus identity.
    private var anchoredGuide: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - Self.channelColumn)
            let stride = Self.rowHeight + Self.rowSpacing
            let gridHeight = max(0, proxy.size.height - 68)
            let capacity = max(1, Int((gridHeight + Self.rowSpacing) / stride))
            let first = visibleRowStart(capacity: capacity)
            let end = min(rows.count, first + capacity)
            let viewport = guideViewport(width: width)
            VStack(alignment: .leading, spacing: 6) {
                hint
                anchoredTimeHeader(viewport: viewport, width: width)
                if rows.isEmpty {
                    Text(searchResults != nil ? (isSearching ? "Searching channels…" : "No matching channels in this list.")
                         : "No channels in \(state.filter.title).")
                        .font(.system(size: 23))
                        .padding(.horizontal, 16)
                        .frame(height: Self.rowHeight)
                        .foregroundStyle(gridSelectionVisible ? TVKyroFocus.focusedInk : .white)
                        .background(gridSelectionVisible ? .white : Color.white.opacity(0.10),
                                    in: RoundedRectangle(cornerRadius: 10))
                } else {
                    VStack(spacing: Self.rowSpacing) {
                        ForEach(rows[first..<end]) { channel in
                            HStack(spacing: 10) {
                                channelLabel(channel)
                                anchoredCells(channel, viewport: viewport, width: width)
                            }
                            .accessibilityHidden(true)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .background { TVGuideFocusReporter(report: gridFocusReported) }
            // Never disabled while it can hold focus (Experimental 10 removed the Experimental 9
            // release): Back hands focus to the sidebar entry instead.
            .focusable()
            .focusEffectDisabled()
            .focused(focus, equals: .guideGrid)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(anchoredAccessibilityLabel)
            .accessibilityAddTraits(.isButton)
            .accessibilityScrollAction { edge in
                switch edge {
                case .top: moveGuide(.up, capacity: capacity)
                case .bottom: moveGuide(.down, capacity: capacity)
                case .leading: moveGuide(.left, capacity: capacity)
                case .trailing: moveGuide(.right, capacity: capacity)
                }
            }
            .onMoveCommand { moveGuide($0, capacity: capacity) }
            .onTapGesture(perform: activateGuideSelection)
            .onPlayPauseCommand(perform: returnToLiveGuide)
            .contextMenu { guideChannelMenu }
        }
    }

    private func visibleRowStart(capacity: Int) -> Int {
        let selected = restoredRowID.flatMap { rowIndex[$0] } ?? 0
        return max(0, min(max(firstVisibleRow, selected - capacity + 1), selected, rows.count - capacity))
    }

    private func guideViewport(width: CGFloat) -> DateInterval {
        let duration = Double(width / Self.pointsPerMinute) * 60
        let history = min(LiveTVGuideTimeline.slot, duration / 3)
        let start = max(timeline.start, min(viewportAnchor.addingTimeInterval(-history),
                                           timeline.end.addingTimeInterval(-duration)))
        return DateInterval(start: start, duration: duration)
    }

    private func viewportX(_ date: Date, in viewport: DateInterval) -> CGFloat {
        CGFloat(date.timeIntervalSince(viewport.start) / 60) * Self.pointsPerMinute
    }

    private func anchoredTimeHeader(viewport: DateInterval, width: CGFloat) -> some View {
        HStack(spacing: 0) {
            Text(cursor.instant(now: now).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                .font(.system(size: 20, weight: .bold)).opacity(0.75)
                .frame(width: Self.channelColumn, alignment: .leading)
            ZStack(alignment: .leading) {
                ForEach(timeline.ticks.filter { viewport.start <= $0.date && $0.date < viewport.end }) { tick in
                    Text(tick.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 18, weight: tick.isHour ? .bold : .medium))
                        .fixedSize()
                        .padding(.leading, 6)
                        .offset(x: viewportX(tick.date, in: viewport))
                }
                if viewport.start <= now, now < viewport.end {
                    Text("LIVE")
                        .font(.system(size: 16, weight: .bold))
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(KyroTheme.live, in: Capsule())
                        .offset(x: viewportX(now, in: viewport))
                }
            }
            .frame(width: width, height: 30, alignment: .leading)
            .clipped()
        }
        .accessibilityHidden(true)
    }

    private func anchoredCells(_ channel: LiveTVChannel, viewport: DateInterval, width: CGFloat) -> some View {
        let row = anchoredRow(channel)
        let selectedTime = cursor.instant(now: now)
        return ZStack(alignment: .leading) {
            ForEach(row.spans, id: \.start) { span in
                if let visible = span.visible(in: viewport) {
                    let program = span.listing.map { row.programs[$0] }
                    let selected = gridSelectionVisible && channel.id == restoredRowID
                        && span.contains(selectedTime)
                    let phase = program.map { LiveTVGuideProgramState($0, at: now) }
                    let replay = program.map { phase == .past && rules(for: channel).availability($0, now: now).isPlayable } ?? false
                    let cellWidth = CGFloat(visible.duration / 60) * Self.pointsPerMinute
                    let gap = min(3, cellWidth / 8)
                    let title = program.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }
                    HStack(spacing: 8) {
                        if replay && cellWidth >= 50 {
                            Image(systemName: "clock.arrow.circlepath").font(.system(size: 16, weight: .bold))
                        }
                        Text(title.map { $0.isEmpty ? "Untitled program" : $0 } ?? guideGapTitle(channel))
                            .font(.system(size: 22, weight: phase == .current ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, cellWidth >= 45 ? 10 : 2)
                    .frame(width: cellWidth - gap, height: Self.rowHeight - 6, alignment: .leading)
                    .clipped()
                    .foregroundStyle(selected ? TVKyroFocus.focusedInk : .white.opacity(program == nil ? 0.70 : 1))
                    .background(selected ? .white : anchoredFill(phase, playing: previewChannel?.id == channel.id),
                                in: RoundedRectangle(cornerRadius: 9))
                    .offset(x: viewportX(visible.start, in: viewport))
                }
            }
            if viewport.start <= now, now < viewport.end {
                Rectangle()
                    .fill(KyroTheme.live)
                    .frame(width: 2, height: Self.rowHeight)
                    .offset(x: viewportX(now, in: viewport))
            }
        }
        .frame(width: width, height: Self.rowHeight, alignment: .leading)
        .clipped()
    }

    private func anchoredFill(_ phase: LiveTVGuideProgramState?, playing: Bool) -> Color {
        switch phase {
        case .current: playing ? KyroTheme.live.opacity(0.85) : .white.opacity(0.20)
        case .upcoming: .white.opacity(0.12)
        case .past: .white.opacity(0.08)
        case nil: .white.opacity(0.06)
        }
    }

    private func guideGapTitle(_ channel: LiveTVChannel) -> String {
        if service.isGuideChannelLoading(channel) || service.isGuideLoading { return "Loading guide…" }
        if service.isGuideStale { return "Guide unavailable" }
        return "No guide information"
    }

    private var anchoredAccessibilityLabel: String {
        guard let channel = selectedGuideChannel else { return "No channels in \(state.filter.title)" }
        if let listing = anchoredRow(channel).listing(at: cursor.instant(now: now)) {
            return "\(channel.name), \(listing.title), \(listing.start.formatted(date: .omitted, time: .shortened))"
        }
        return "\(channel.name), \(guideGapTitle(channel))"
    }

    private func moveGuide(_ direction: MoveCommandDirection, capacity: Int) {
        let move: TVLiveGuideSidebarFocus.Move? = switch direction {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        @unknown default: nil
        }
        if let move, followSidebarRoute(move) { return }
        guard state.isInGuide, let channel = selectedGuideChannel,
              let index = rowIndex[channel.id] else { return }
        switch direction {
        case .up, .down:
            let next = index + (direction == .down ? 1 : -1)
            guard rows.indices.contains(next) else { return }
            let first = visibleRowStart(capacity: capacity)
            firstVisibleRow = max(0, min(max(first, next - capacity + 1), next))
            state.focusedRow(rows[next].id)
        case .left, .right:
            var selection = cursor
            let instant = Date.now
            if selection.move(direction == .left ? -1 : 1, through: anchoredRow(channel).spans, now: instant) {
                guideTime[state.filter] = selection
                viewportAnchor = selection.instant(now: instant)
            }
        @unknown default: break
        }
    }

    // MARK: Back to the sidebar (Experimental 10: one owner, one write, no timers)

    /// Whether the grid draws its white selection: real focus inside the guide only.
    private var gridSelectionVisible: Bool {
        TVLiveGuideSidebarFocus.gridDrawsSelection(gridHasFocus: gridHasRealFocus, isInGuide: state.isInGuide)
    }

    /// A sidebar row reports that it is enabled in the committed tree. The entry Back is returning
    /// to gets the single focus handoff, one turn later, after this update has been committed.
    ///
    /// Experimental 11 (IMG_9222): after Back the entry showed only its muted selection until the
    /// first Up/Down, which is exactly how the page draws while real focus is still on the grid in
    /// sidebar mode (the grid draws nothing, the entry draws `isSelected`); the press then reached
    /// the grid's router, whose write landed. So the Experimental 10 binding write alone did not
    /// move real focus. The handoff now also asks the engine to re-evaluate default focus in the
    /// sidebar scope, where the entry is the preferred default: the same pair (binding write plus
    /// `resetFocus`) that Settings' rail Back uses on the device. Both name one target, once.
    private func sidebarEntryReady(_ entry: TVLiveGuideFilter, isEnabled: Bool) {
        guard state.sidebarEntryReady(entry, isEnabled: isEnabled) else { return }
        let target = TVLiveTVBrowseFocus.guideFilter(entry)
        TVFocusDiagnostics.value("request", "Guide", "backHandoff", entry.title)
        DispatchQueue.main.async {
            guard TVLiveGuideSidebarFocus.handoffStillWanted(isInGuide: state.isInGuide,
                                                            sidebarFocus: state.sidebarFocus, entry: entry) else {
                KyroLifecycleJournal.record("livetv", "guide_focus", "event=back_handoff_dropped to=\(entry.journalName)")
                return
            }
            let binding = focus.wrappedValue
            KyroLifecycleJournal.record("livetv", "guide_focus",
                                        "event=back_handoff_write to=\(entry.journalName) binding=\(Self.journalName(binding)) grid_real=\(gridHasRealFocus) native_reset=true")
            focus.wrappedValue = target
            resetFocus(in: sidebarFocusScope)
        }
    }

    /// Remote input that reached the grid while the page is in sidebar mode: real focus did not
    /// leave the grid. Each press makes one write; nothing is retried on a timer. True when handled.
    private func followSidebarRoute(_ move: TVLiveGuideSidebarFocus.Move) -> Bool {
        guard usesTimeCursor else { return false }
        let action = TVLiveGuideSidebarFocus.route(
            move, gridHasFocus: gridHasRealFocus, isInGuide: state.isInGuide, current: state.sidebarFocus,
            entries: TVLiveGuideSidebarFocus.entries(categories: categories))
        switch action {
        case .guide:
            return false
        case .focusSidebar(let entry):
            let binding = focus.wrappedValue
            TVFocusDiagnostics.value("request", "Guide", "sidebarRouted", entry.title)
            KyroLifecycleJournal.record("livetv", "guide_focus",
                                        "event=routed_from_grid move=\(move) to=\(entry.journalName) binding=\(Self.journalName(binding))")
            if state.filter != entry { state.focusedSidebar(entry) }
            focus.wrappedValue = .guideFilter(entry)
            return true
        case .enterGuide:
            TVFocusDiagnostics.value("request", "Guide", "sidebarRouted", "enterGuide")
            KyroLifecycleJournal.record("livetv", "guide_focus", "event=routed_enter_guide move=\(move)")
            state.choose(state.filter)
            focus.wrappedValue = .guideGrid
            return true
        }
    }

    /// The focus engine's own report for the grid. It, not the binding, owns the top menu's
    /// inertness and the grid's white selection.
    private func gridFocusReported(_ hasFocus: Bool) {
        guard hasFocus != gridHasRealFocus else { return }
        gridHasRealFocus = hasFocus
        TVFocusDiagnostics.value("state", "Guide", "gridRealFocus", hasFocus)
        if usesTimeCursor {
            KyroLifecycleJournal.record("livetv", "guide_focus",
                                        "event=grid_real_focus value=\(hasFocus) scope=\(state.isInGuide ? "guide" : "sidebar") binding=\(Self.journalName(focus.wrappedValue))")
        }
        gridFocusChanged(hasFocus)
    }

    /// Every change of the page's focus binding while the guide page is up: actual target, previous
    /// target, the active scope and whether the grid really holds focus (Experimental 10).
    private func traceFocus(from old: TVLiveTVBrowseFocus?, to new: TVLiveTVBrowseFocus?) {
        let scope = switch new {
        case .guideGrid?: "guide"
        case .guideFilter?, .search?, .guidePreview?: "sidebar"
        case nil: "none"
        default: "page"
        }
        KyroLifecycleJournal.record("livetv", "guide_focus",
                                    "event=binding from=\(Self.journalName(old)) to=\(Self.journalName(new)) scope=\(scope) in_guide=\(state.isInGuide) grid_real=\(gridHasRealFocus) handoff=\(state.sidebarHandoff?.journalName ?? "none")")
    }

    private static func journalName(_ target: TVLiveTVBrowseFocus?) -> String {
        switch target {
        case .guideFilter(let filter)?: "filter:" + filter.journalName
        case .guideGrid?: "grid"
        case .guidePreview?: "preview"
        case .search?: "search"
        case nil: "nil"
        case let other?: String(describing: other).replacingOccurrences(of: " ", with: "_")
        }
    }

    private func returnToLiveGuide() {
        let instant = Date.now
        now = instant
        if timeline.needsRebuild(at: instant) { windowAnchor = instant }
        guideTime[state.filter] = .live
        viewportAnchor = instant
    }

    private func activateGuideSelection() {
        if followSidebarRoute(.select) { return }
        guard let channel = selectedGuideChannel else { return }
        if let listing = anchoredRow(channel).listing(at: cursor.instant(now: .now)) {
            select(listing, on: channel)
        } else if cursor == .live {
            watch(channel)
        } else {
            showInformation(channel)
        }
    }

    @ViewBuilder
    private var guideChannelMenu: some View {
        Button("Return to Live Guide", systemImage: "clock", action: returnToLiveGuide)
        if let channel = selectedGuideChannel {
            Button("Watch Channel Live", systemImage: "play.fill") { watch(channel) }
            let favorite = service.favoriteChannelIDs.contains(channel.id)
            Button(favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: favorite ? "star.slash" : "star") {
                service.toggleFavorite(channel)
            }
            Button("Channel Information", systemImage: "info.circle") { showInformation(channel) }
            Button("Hide Channel", systemImage: "eye.slash", role: .destructive) { hideGuideChannel(channel) }
        }
    }

    private var guide: some View {
        GeometryReader { proxy in
            let gridHeight = max(0, proxy.size.height - 74)
            VStack(alignment: .leading, spacing: 6) {
                hint
                HStack(spacing: 0) {
                    Text("Today").font(.system(size: 20, weight: .bold)).opacity(0.75)
                        .frame(width: Self.channelColumn, alignment: .leading)
                    timeHeader(width: max(0, proxy.size.width - Self.channelColumn))
                }
                .frame(height: 30)
                if rows.isEmpty {
                    Button { } label: {
                        Text(state.filter == .favorites ? "Add favorites from a channel’s menu or the player."
                             : "No channels in \(state.filter.title).")
                            .font(.system(size: 23)).padding(.horizontal, 20).frame(height: Self.rowHeight)
                    }
                    .buttonStyle(TVGuideCellStyle(kind: .upcoming, isPlayingChannel: false))
                    .focused(focus, equals: .guideRow(""))
                    .padding(.top, 12)
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        channelColumn(height: gridHeight)
                        programGrid.frame(height: gridHeight)
                    }
                }
            }
        }
    }

    private var hint: some View {
        HStack(spacing: 18) {
            if let notice {
                Label(notice, systemImage: "exclamationmark.triangle.fill").foregroundStyle(KyroTheme.accentInk)
            } else if state.isInGuide {
                Text(usesTimeCursor ? "Left / Right for time · Play/Pause: Return to Live Guide · Back for categories"
                     : "◂ to go back in time · Back for categories").opacity(0.6)
            } else if usesTimeCursor && searchResults != nil {
                Text(isSearching ? "Searching channels…" : "\(rows.count.formatted()) matches · \(state.filter.title)")
                    .opacity(0.6)
            } else {
                Text("\(state.filter.title) · \(rows.count.formatted()) channels").opacity(0.6)
            }
        }
        .font(.system(size: 19, weight: .medium))
        .lineLimit(1)
        .frame(height: 26)
    }

    private func timeHeader(width: CGFloat) -> some View {
        let timeline = timeline
        return ZStack(alignment: .leading) {
            ForEach(timeline.ticks) { tick in
                Text(tick.date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 18, weight: tick.isHour ? .bold : .medium))
                    .opacity(tick.isHour ? 1 : 0.65)
                    .padding(.leading, 6)
                    .offset(x: timeline.x(for: tick.date))
            }
            if timeline.interval.contains(now) {
                Text(now.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 17, weight: .bold))
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(KyroTheme.live, in: Capsule())
                    .offset(x: timeline.x(for: now) - 34)
            }
        }
        // Not focusable, so `.offset` is safe: it follows the grid's horizontal scroll.
        .offset(x: -gridOffset.x)
        .frame(width: width, alignment: .leading)
        .clipped()
        .accessibilityHidden(true)
    }

    /// Channel names stay put while the programmes scroll sideways. Passive labels that follow the
    /// grid's vertical scroll; only the rows in view are built.
    private func channelColumn(height: CGFloat) -> some View {
        let stride = Self.rowHeight + Self.rowSpacing
        let first = min(max(0, Int(gridOffset.y / stride)), max(0, rows.count - 1))
        let last = min(rows.count, first + Int(height / stride) + 2)
        return VStack(alignment: .leading, spacing: Self.rowSpacing) {
            if first < last {
                ForEach(rows[first..<last]) { channel in channelLabel(channel) }
            }
        }
        .offset(y: CGFloat(first) * stride - gridOffset.y)
        .frame(width: Self.channelColumn, height: height, alignment: .topLeading)
        .clipped()
        .accessibilityHidden(true)
    }

    private func channelLabel(_ channel: LiveTVChannel) -> some View {
        let isPlaying = previewChannel?.id == channel.id
        let isFocusedRow: Bool = switch focus.wrappedValue {
        case .guideProgram(let id, _)?, .guideRow(let id)?: id == channel.id
        case .guideGrid?: restoredRowID == channel.id
        default: false
        }
        return HStack(spacing: 12) {
            LiveTVChannelLogo(channel: channel, size: CGSize(width: 64, height: 38), placeholderStyle: .clear)
            Text(channel.name).font(.system(size: 23, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 2)
            if rules(for: channel).isOffered {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 17, weight: .semibold)).opacity(0.7)
            }
            if isPlaying { Image(systemName: "chart.bar.fill").font(.system(size: 17)).foregroundStyle(KyroTheme.live) }
        }
        .padding(.horizontal, 12)
        .frame(width: Self.channelColumn - 10, height: Self.rowHeight, alignment: .leading)
        .background(Color.white.opacity(isFocusedRow ? 0.16 : 0.05), in: RoundedRectangle(cornerRadius: 12))
    }

    private var programGrid: some View {
        let timeline = timeline
        return ScrollView([.horizontal, .vertical], showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: Self.rowSpacing) {
                ForEach(rows) { channel in
                    programRow(channel, timeline: timeline).id(channel.id)
                }
            }
        }
        .scrollPosition($scroll)
        .onScrollGeometryChange(for: CGPoint.self) { geometry in
            CGPoint(x: geometry.contentOffset.x + geometry.contentInsets.leading,
                    y: geometry.contentOffset.y + geometry.contentInsets.top)
        } action: { _, offset in
            gridOffset = offset
        }
    }

    private func programRow(_ channel: LiveTVChannel, timeline: LiveTVGuideTimeline) -> some View {
        let cells = LiveTVGuideCell.cells(for: programs(for: channel), in: timeline)
        let rules = rules(for: channel)
        let isPlayingChannel = previewChannel?.id == channel.id
        let nowX = timeline.x(for: now)
        return ZStack(alignment: .leading) {
            if cells.isEmpty {
                Button { watch(channel) } label: {
                    Text("No information · Watch channel").font(.system(size: 20, weight: .medium))
                        .padding(.horizontal, 16)
                        .frame(width: 720, height: Self.rowHeight - 6, alignment: .leading)
                }
                .buttonStyle(TVGuideCellStyle(kind: .current, isPlayingChannel: isPlayingChannel))
                .focused(focus, equals: .guideRow(channel.id))
                .accessibilityLabel("\(channel.name), no guide information. Select to watch.")
                .padding(.leading, max(0, nowX - 120))
            }
            ForEach(cells) { cell in
                programCell(cell, channel: channel, rules: rules, isPlayingChannel: isPlayingChannel)
                    // Placed by layout, not `.offset`, so the focus engine searches from where the
                    // cell is drawn.
                    .padding(.leading, cell.x)
            }
            if timeline.interval.contains(now) {
                Rectangle().fill(KyroTheme.live).frame(width: 2, height: Self.rowHeight)
                    .padding(.leading, nowX)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: timeline.width, height: Self.rowHeight, alignment: .leading)
    }

    @ViewBuilder
    private func programCell(_ cell: LiveTVGuideCell, channel: LiveTVChannel, rules: TVReplayRules,
                             isPlayingChannel: Bool) -> some View {
        let program = cell.program
        let target = TVLiveTVBrowseFocus.guideProgram(channel.id, program.id)
        let phase = LiveTVGuideProgramState(program, at: now)
        let replayable = phase == .past && rules.availability(program, now: now).isPlayable
        let kind: TVGuideCellStyle.Kind = switch phase {
        case .current: .current
        case .upcoming: .upcoming
        case .past: replayable ? .catchUp : .past
        }
        let width = max(4, cell.width - 4)
        let label = HStack(spacing: 8) {
            if kind == .catchUp { Image(systemName: "clock.arrow.circlepath").font(.system(size: 16, weight: .bold)) }
            Text((cell.startsBeforeWindow ? "‹ " : "") + program.title)
                .font(.system(size: 22, weight: phase == .current ? .semibold : .medium))
                .lineLimit(1)
        }
        .padding(.horizontal, width > 40 ? 12 : 2)
        .frame(width: width, height: Self.rowHeight - 6, alignment: .leading)
        .clipped()
        // A past programme without catch-up is a label, not a control; one that just ended under
        // focus stays a control until focus leaves, so focus is never pulled from under the viewer.
        if kind != .past || focus.wrappedValue == target {
            Button { select(program, on: channel) } label: { label }
                .buttonStyle(TVGuideCellStyle(kind: kind, isPlayingChannel: isPlayingChannel))
                .focused(focus, equals: target)
                .accessibilityLabel(accessibility(program, channel: channel, kind: kind))
        } else {
            label
                .foregroundStyle(Color.white.opacity(0.45))
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
        }
    }

    private func accessibility(_ program: EPGProgram, channel: LiveTVChannel, kind: TVGuideCellStyle.Kind) -> String {
        let time = program.start.formatted(date: .omitted, time: .shortened)
        let state = switch kind {
        case .current: "On now. Select to watch."
        case .catchUp: "Catch-up available. Select to replay."
        case .upcoming: "Upcoming. Select for details."
        case .past: "Ended."
        }
        return "\(channel.name), \(program.title), \(time). \(state)"
    }
}

// MARK: - Programme details

struct TVLiveGuideProgramDetail: Identifiable {
    let channel: LiveTVChannel
    let program: EPGProgram
    /// Why a past programme can't be replayed, when that is why the details opened.
    let note: String?
    var id: String { channel.id + "|" + program.id }
}

/// An upcoming (or unreplayable) programme's details. Its only playback action is the channel live.
private struct TVLiveGuideProgramSheet: View {
    let detail: TVLiveGuideProgramDetail
    let now: Date
    let onWatchLive: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 18) {
                LiveTVChannelLogo(channel: detail.channel, size: CGSize(width: 110, height: 62), placeholderStyle: .clear)
                Text(detail.channel.name).font(.system(size: 26, weight: .semibold)).opacity(0.8)
            }
            Text(detail.program.title).font(.system(size: 46, weight: .bold)).lineLimit(2)
            Text(schedule).font(.system(size: 25, weight: .medium)).opacity(0.75)
            if let episode = detail.program.episode { Text(episode).font(.system(size: 23)).opacity(0.7) }
            if let summary = detail.program.summary, !summary.isEmpty {
                Text(summary).font(.system(size: 24)).opacity(0.85).lineLimit(6)
            }
            if let note = detail.note { Label(note, systemImage: "info.circle").font(.system(size: 22)).opacity(0.75) }
            HStack(spacing: 20) {
                Button("Watch \(detail.channel.name) Live", action: onWatchLive).buttonStyle(TVKyroActionStyle(isPrimary: true))
                Button("Close") { dismiss() }.buttonStyle(TVKyroActionStyle())
            }
            .padding(.top, 10)
        }
        .padding(60)
        .frame(maxWidth: 1100, alignment: .leading)
    }

    private var schedule: String {
        let day = Calendar.current.isDateInToday(detail.program.start) ? "Today"
            : detail.program.start.formatted(.dateTime.weekday(.wide))
        let times = detail.program.start.formatted(date: .omitted, time: .shortened) + " – "
            + detail.program.end.formatted(date: .omitted, time: .shortened)
        return "\(day) · \(times)"
    }
}

// MARK: - Styles

/// Reports the focus engine's own answer for the view it sits in (Experimental 8).
private struct TVGuideFocusReporter: View {
    let report: (Bool) -> Void
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        Color.clear
            .onAppear { report(isFocused) }
            .onChange(of: isFocused) { _, value in report(value) }
            .accessibilityHidden(true)
    }
}

/// Reports whether a sidebar row is enabled, read from the committed view tree (Experimental 10).
/// Back's single focus write waits for this report from the remembered entry, so it never names a
/// row that is still disabled, folded or not yet loaded. A row the lazy list loads later reports
/// when it appears.
private struct TVGuideSidebarEntryReadiness: View {
    let entry: TVLiveGuideFilter
    let ready: (TVLiveGuideFilter, Bool) -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Color.clear
            .onAppear { ready(entry, isEnabled) }
            .onChange(of: isEnabled) { _, value in ready(entry, value) }
            .accessibilityHidden(true)
    }
}

private struct TVGuideSidebarStyle: ButtonStyle {
    let isSelected: Bool
    let prominent: Bool
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isFocused ? TVKyroFocus.focusedInk : .white)
            .background(background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .scaleEffect(isFocused ? 1.03 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }

    private var background: Color {
        if isFocused { return .white }
        if prominent { return Color.white.opacity(0.16) }
        return isSelected ? Color.white.opacity(0.10) : .clear
    }
}

/// A guide programme cell. Focus turns it white; on the playing channel what is on now is red, as
/// in the reference.
struct TVGuideCellStyle: ButtonStyle {
    enum Kind { case current, upcoming, catchUp, past }
    let kind: Kind
    let isPlayingChannel: Bool
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isFocused ? TVKyroFocus.focusedInk : .white)
            .background(fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .scaleEffect(isFocused ? 1.02 : 1)
            .shadow(color: .black.opacity(isFocused ? 0.45 : 0), radius: 10, y: 4)
            .zIndex(isFocused ? 1 : 0)
            .focusEffectDisabled()
            .animation(.easeOut(duration: 0.12), value: isFocused)
    }

    private var fill: Color {
        if isFocused { return .white }
        switch kind {
        case .current: return isPlayingChannel ? KyroTheme.live.opacity(0.85) : Color.white.opacity(0.20)
        case .upcoming: return Color.white.opacity(0.10)
        case .catchUp: return Color.white.opacity(0.08)
        case .past: return Color.white.opacity(0.04)
        }
    }
}
#endif
