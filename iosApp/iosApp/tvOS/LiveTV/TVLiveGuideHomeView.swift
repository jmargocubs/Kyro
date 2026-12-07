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
/// Focus: the sidebar and the guide are two native focus sections, each with a default inside
/// itself, on the page's single `TVLiveTVBrowseFocus` binding. No directional handlers.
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
        let favorites: Int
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
        HStack(alignment: .top, spacing: 30) {
            if !state.isInGuide {
                sidebar.transition(.move(edge: .leading).combined(with: .opacity))
            }
            VStack(alignment: .leading, spacing: 16) {
                header
                guide
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            // Always a target inside this section (the radio focus trap was a default that pointed
            // into another section).
            .defaultFocus(focus, gridEntry, priority: .userInitiated)
            .focusSection()
        }
        .animation(.easeOut(duration: 0.2), value: state.isInGuide)
        .onAppear {
            windowAnchor = .now
            now = .now
            service.presentation.inlineHostAppeared()
        }
        .onDisappear { service.presentation.inlineHostDisappeared() }
        .task(id: RowsKey(filter: state.filter, catalog: service.channelCatalogRevision,
                          visible: channels.count, favorites: service.favoriteChannelIDs.count)) {
            // Moving quickly through the sidebar rebuilds only where the viewer rests.
            if !rows.isEmpty { try? await Task.sleep(for: .milliseconds(160)) }
            guard !Task.isCancelled else { return }
            rebuildRows()
        }
        .task(id: service.channelCatalogRevision) {
            artwork = Self.artwork(for: channels)
            resumeIfNeeded()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                now = .now
            }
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
        if filterChanged { revealRestoredPosition() }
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
        service.guidePrograms(for: channel, overlapping: timeline.interval)
    }

    private func channels(for filter: TVLiveGuideFilter) -> [LiveTVChannel] {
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
                }
            }
            .padding(.vertical, 12).padding(.horizontal, 10)
        }
        .scrollClipDisabled()
        .frame(width: Self.sidebarWidth)
        .defaultFocus(focus, .guideFilter(state.sidebarFocus), priority: .userInitiated)
        .focusSection()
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
                             badge: Badge, next: String? = nil) -> some View {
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
            } else {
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
                Text("◂ to go back in time · Back for categories").opacity(0.6)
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
