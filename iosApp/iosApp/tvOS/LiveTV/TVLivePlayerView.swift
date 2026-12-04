#if os(tvOS)
import AetherEngine
import SwiftUI

/// The Apple TV live player. One full-screen control owns the remote for the whole time a channel
/// plays, and the overlays are drawn from state, so focus cannot be lost while they come and go.
///
/// Up or Down opens the channel guide over the picture, and Left from the program on now reaches
/// earlier ones where the provider keeps them. Moving only reads guide data; the stream changes
/// when Select is pressed. Back closes an open overlay first, then the player.
struct TVLivePlayerView: View {
    let channels: [LiveTVChannel]
    let session: LiveTVPlayerSession
    let service: LiveTVService

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var channel: LiveTVChannel
    @State private var presentedEpoch: Int?
    @State private var layer: TVLivePlayerLayer = .banner
    @State private var surf: TVChannelSurf?
    @State private var replays = TVReplayListings()
    @State private var action: TVLivePlayerAction = .guide
    @State private var isShowingOptions = false
    /// Where a run of skips will land. The replay moves once, after the remote rests.
    @State private var pendingSeek: TimeInterval?
    /// Why the last replay request could not start.
    @State private var notice: String?
    /// Restarts the timer that hides the banner and the controls.
    @State private var interaction = 0
    @FocusState private var ownsRemote: Bool

    init(channel: LiveTVChannel, channels: [LiveTVChannel], session: LiveTVPlayerSession, service: LiveTVService) {
        _channel = State(initialValue: channel)
        self.channels = channels
        self.session = session
        self.service = service
    }

    private var isReplay: Bool { session.activeArchive != nil }

    var body: some View {
        ZStack {
            Color.black
            if let aether = (session.engine as? AetherLiveTVEngine)?.engine {
                ZStack {
                    AetherPlayerSurface(engine: aether)
                        .task { service.presentation.playerDidAppear(channel) }
                    LiveTVSubtitleLayer(engine: aether)
                }
            }
            remoteOwner
            overlays.allowsHitTesting(false)
        }
        .ignoresSafeArea()
        .foregroundStyle(.white)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: layer)
        .defaultFocus($ownsRemote, true)
        .onPlayPauseCommand {
            session.togglePlayback()
            if layer != .guide { show(.banner) }
        }
        .onExitCommand(perform: back)
        .task { service.playPresentedChannel(channel) }
        .onAppear {
            if presentedEpoch == nil { presentedEpoch = service.presentation.presentationEpoch }
            ownsRemote = true
        }
        .task(id: interaction) {
            guard layer == .banner || layer == .controls else { return }
            try? await Task.sleep(for: .seconds(layer == .banner ? 5 : 8))
            // A failed or paused channel keeps its controls; there is nothing to hide them from.
            guard !Task.isCancelled, session.state == .playing, !isShowingOptions,
                  layer == .banner || layer == .controls else { return }
            layer = .none
            notice = nil
        }
        .task(id: pendingSeek) {
            guard let target = pendingSeek else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await service.seekArchive(toProgrammeOffset: target)
            if !Task.isCancelled { pendingSeek = nil }
        }
        .onChange(of: session.state) { _, state in
            if state == .failed, layer != .guide {
                action = actions.first ?? .guide
                show(.controls)
            } else {
                keepValidAction()
                interaction += 1
            }
        }
        .onChange(of: session.activeArchive) { _, archive in
            pendingSeek = nil
            keepValidAction()
            // A replay that ended, or Return to Live, says so.
            if archive == nil, layer != .guide, session.state != .stopped { show(.banner) }
        }
        // The cover stays up across a retune made elsewhere, such as the Sports Hub.
        .onChange(of: service.presentation.activeChannel?.id) { _, _ in
            guard let active = service.presentation.activeChannel, active.id != channel.id,
                  case .presented = service.presentation.phase else { return }
            channel = active
            if layer != .guide { show(.banner) }
        }
        .onDisappear {
            guard let presentedEpoch,
                  service.presentation.shouldStopWhenPlayerDisappears(presentedAt: presentedEpoch) else { return }
            session.stop()
        }
        .sheet(isPresented: $isShowingOptions, onDismiss: { interaction += 1 }) {
            if let aether = (session.engine as? AetherLiveTVEngine)?.engine {
                LiveTVBasicControlsSheet(engine: aether)
            }
        }
    }

    // MARK: Remote

    private var remoteOwner: some View {
        Button(action: select) {
            Color.clear.contentShape(Rectangle())
        }
        .buttonStyle(TVLivePlayerSurfaceStyle())
        .focused($ownsRemote)
        .focusEffectDisabled()
        .onMoveCommand(perform: move)
        .accessibilityLabel(spokenLabel)
        .accessibilityHint(layer == .guide ? "Select to watch" : "Up or down for channels, select for controls")
        .accessibilityIdentifier("tvLivePlayer")
    }

    private func move(_ direction: MoveCommandDirection) {
        interaction += 1
        switch layer {
        case .none, .banner:
            // A replay has a timeline, so Left and Right move along it. Live has none.
            switch direction {
            case .left where isReplay: skip(-TVLivePlayerAction.skipBackSeconds)
            case .right where isReplay: skip(TVLivePlayerAction.skipForwardSeconds)
            default: openGuide()
            }
        case .controls:
            switch direction {
            case .left: stepAction(-1)
            case .right: stepAction(1)
            default: openGuide()
            }
        case .guide:
            guard var next = surf else { return }
            notice = nil
            switch direction {
            case .up: next.moveRow(by: -1)
            case .down: next.moveRow(by: 1)
            case .left: moveEarlier(&next)
            case .right: next.moveLater(in: listings(at: next.row))
            @unknown default: return
            }
            surf = next
        }
    }

    private func select() {
        switch layer {
        case .none, .banner:
            action = actions.first ?? .guide
            show(.controls)
        case .controls:
            perform(action)
        case .guide:
            selectInGuide()
        }
    }

    /// The only place the guide changes what is playing.
    private func selectInGuide() {
        guard let surf, channels.indices.contains(surf.row) else { return }
        let selected = channels[surf.row]
        if surf.isInPast {
            guard let program = surf.selected(in: listings(at: surf.row)) else { return }
            playReplay(program, on: selected)
        } else if selected.id != channel.id {
            guard service.playFromPlayerPicker(selected) else { return }
            channel = selected
            show(.banner)
        } else {
            if isReplay { service.returnToLive() }
            show(.banner)
        }
    }

    private func back() {
        if layer.closesOnBack {
            layer = .none
            notice = nil
        } else {
            session.stop()
            dismiss()
        }
    }

    private func show(_ next: TVLivePlayerLayer) {
        layer = next
        interaction += 1
    }

    private func openGuide() {
        guard !channels.isEmpty else { return }
        surf = TVChannelSurf(channelCount: channels.count,
                             row: channels.firstIndex { $0.id == channel.id } ?? 0, now: .now)
        notice = nil
        show(.guide)
    }

    // MARK: Catch-up

    private func replayRules(for channel: LiveTVChannel) -> TVReplayRules {
        TVReplayRules(support: channel.archive, panelZoneKnown: service.archive.panelZone(for: channel) != nil,
                      archived: replays.flags[channel.id] ?? [:])
    }

    /// The program on now, when its channel can play it from the start.
    private var startOverProgram: EPGProgram? {
        let now = Date.now
        guard !isReplay, replayRules(for: channel).isOffered,
              let program = service.guidePrograms(for: channel, overlapping: DateInterval(start: now, duration: 1)).first,
              replayRules(for: channel).availability(program, now: now).isPlayable else { return nil }
        return program
    }

    /// The panel's own listings reach further back than the guide, so they load the first time the
    /// viewer looks back on a channel.
    private func moveEarlier(_ next: inout TVChannelSurf) {
        let selected = channels[next.row]
        let earliest = replayRules(for: selected).earliest(now: next.openedAt)
        if earliest != nil { loadReplays(for: selected) }
        next.moveEarlier(in: listings(at: next.row), earliest: earliest)
    }

    private func loadReplays(for channel: LiveTVChannel) {
        guard replays.programs[channel.id] == nil, replays.loading.insert(channel.id).inserted else { return }
        Task {
            let result = await service.archive.listings(for: channel, support: channel.archive)
            replays.store(result, for: channel.id)
        }
    }

    private func playReplay(_ program: EPGProgram, on selected: LiveTVChannel) {
        let entry = replayRules(for: selected).entry(for: program, now: .now)
        guard entry.isPlayable else {
            notice = entry.availability.reason
            return
        }
        guard service.playFromArchive(entry, on: selected) else {
            notice = "Your provider isn’t answering replay requests right now."
            return
        }
        channel = selected
        notice = nil
        show(.banner)
    }

    /// Several presses become one move, so the provider gets one request.
    private func skip(_ seconds: TimeInterval) {
        guard let position = replayPosition(at: .now) else { return }
        pendingSeek = position.clampedTarget((pendingSeek ?? position.programmeOffset) + seconds)
        if layer == .none { show(.banner) }
    }

    private func replayPosition(at now: Date) -> LiveTVPlaybackPosition? {
        session.activeArchive.map { .archive($0, enginePosition: session.playbackPosition, now: now) }
    }

    // MARK: Controls

    private var actions: [TVLivePlayerAction] {
        let hasPicture = session.state == .playing || session.state == .paused || session.state == .buffering
        return TVLivePlayerAction.available(
            state: session.state, canRetry: session.canRetry, isFavorite: service.isFavorite(channel),
            hasOptions: hasPicture, isReplay: isReplay, canStartOver: startOverProgram != nil,
            hasCatchUp: replayRules(for: channel).isOffered)
    }

    private func keepValidAction() {
        let actions = actions
        if !actions.contains(action) { action = actions.first ?? .guide }
    }

    private func stepAction(_ offset: Int) {
        let actions = actions
        let index = actions.firstIndex(of: action) ?? 0
        action = actions[min(max(index + offset, 0), actions.count - 1)]
    }

    private func perform(_ action: TVLivePlayerAction) {
        interaction += 1
        switch action {
        case .retry: session.retry()
        case .pause, .resume: session.togglePlayback()
        case .skipBack: skip(-TVLivePlayerAction.skipBackSeconds)
        case .skipForward: skip(TVLivePlayerAction.skipForwardSeconds)
        case .returnToLive: service.returnToLive()
        case .startOver: if let program = startOverProgram { playReplay(program, on: channel) }
        case .earlier:
            openGuide()
            if var next = surf {
                moveEarlier(&next)
                surf = next
            }
        case .guide: openGuide()
        case .favorite, .unfavorite:
            service.toggleFavorite(channel)
            self.action = service.isFavorite(channel) ? .unfavorite : .favorite
        case .options: isShowingOptions = true
        }
    }

    private var spokenLabel: String {
        switch layer {
        case .controls: return action.title
        case .guide:
            guard let surf, channels.indices.contains(surf.row) else { return channel.name }
            let program = surf.selected(in: listings(at: surf.row))
            return [channels[surf.row].name, program?.title].compactMap(\.self).joined(separator: ", ")
        case .none, .banner: return session.activeArchive?.programmeTitle ?? channel.name
        }
    }

    /// Earlier programs come from the panel's archive listing once it has loaded, and otherwise from
    /// the guide. Channels without catch-up list nothing before now.
    private func listings(at row: Int) -> [EPGProgram] {
        guard let surf, channels.indices.contains(row) else { return [] }
        let channel = channels[row]
        let end = surf.openedAt.addingTimeInterval(TVChannelSurf.horizon)
        guard let earliest = replayRules(for: channel).earliest(now: surf.openedAt) else {
            return service.guidePrograms(for: channel, overlapping: DateInterval(start: surf.openedAt, end: end))
        }
        let guide = service.guidePrograms(for: channel, overlapping: DateInterval(start: earliest, end: end))
        guard let archived = replays.programs[channel.id], let first = guide.first?.start else {
            return guide.isEmpty ? replays.programs[channel.id] ?? [] : guide
        }
        return archived.filter { $0.end <= first } + guide
    }

    // MARK: Overlays

    /// The frame is what keeps the banner at the bottom: without it the stack is only as tall as the
    /// banner and is centered on the picture.
    private var overlays: some View {
        ZStack(alignment: .bottom) {
            status.frame(maxWidth: .infinity, maxHeight: .infinity)
            switch layer {
            case .none:
                EmptyView()
            case .banner, .controls:
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    TVLivePlayerBanner(channel: channel, program: service.programPair(for: channel),
                                       archive: session.activeArchive, position: replayPosition(at: context.date),
                                       pendingSeek: pendingSeek, notice: notice,
                                       actions: layer == .controls ? actions : [], selected: action)
                }
                .transition(.opacity)
            case .guide:
                if let surf {
                    TVChannelSurfOverlay(surf: surf, channels: channels, playingID: channel.id,
                                         isReplaying: isReplay, notice: notice, service: service,
                                         listings: listings(at:), rules: replayRules(for:),
                                         isLoadingReplays: { replays.loading.contains($0) })
                        .transition(.opacity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    @ViewBuilder
    private var status: some View {
        switch session.state {
        case .connecting, .buffering:
            ProgressView().controlSize(.large).tint(.white)
                .accessibilityLabel(session.state == .connecting ? "Connecting" : "Buffering")
        case .failed:
            VStack(spacing: 14) {
                Text(session.activeArchive.map { "\($0.programmeTitle) can’t be replayed" }
                     ?? "\(channel.name) isn’t playing")
                    .font(.siloHeadline)
                    .multilineTextAlignment(.center)
                Text(isReplay ? "The provider lists this program, but its recording didn’t start."
                     : session.errorMessage ?? LiveTVPlaybackFailure.unknown.message)
                    .font(.siloBody).foregroundStyle(KyroTheme.textSecondary)
                    .multilineTextAlignment(.center)
                if let detail = session.failureDetail {
                    Text(detail).font(.system(size: 23)).foregroundStyle(KyroTheme.textSecondary)
                }
            }
            .frame(maxWidth: 900)
            .padding(44)
            .background(Color.siloSurface.opacity(0.94), in: RoundedRectangle(cornerRadius: 20))
            .padding(.bottom, 260)
        case .playing, .paused, .stopped:
            EmptyView()
        }
    }
}

/// Earlier programs the provider listed, per channel, kept while the player is open.
private struct TVReplayListings {
    var programs: [String: [EPGProgram]] = [:]
    var flags: [String: [Int64: Bool]] = [:]
    var loading = Set<String>()

    mutating func store(_ result: LiveTVArchiveCenter.ListingResult?, for channelID: String) {
        loading.remove(channelID)
        // A failed request may be repeated on the next press; the center spaces the retries.
        guard let result, !result.failed else { return }
        programs[channelID] = result.listings.map(\.program)
        flags[channelID] = Dictionary(result.listings.compactMap { listing in
            listing.hasArchive.map { (TVReplayRules.key(listing.program.start), $0) }
        }, uniquingKeysWith: { first, _ in first })
    }
}

/// Draws nothing: the overlays show what the remote is on.
private struct TVLivePlayerSurfaceStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

// MARK: - Banner and controls

private struct TVLivePlayerBanner: View {
    let channel: LiveTVChannel
    let program: LiveTVProgramPair
    /// The replay on screen, or nil while live.
    let archive: LiveTVArchiveRequest?
    let position: LiveTVPlaybackPosition?
    let pendingSeek: TimeInterval?
    let notice: String?
    let actions: [TVLivePlayerAction]
    let selected: TVLivePlayerAction

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            HStack(alignment: .bottom, spacing: 36) {
                LiveTVChannelLogo(channel: channel, size: CGSize(width: 190, height: 106), placeholderStyle: .clear)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 16) {
                        TVLiveOrReplayBadge(archive: archive)
                        Text(channel.name).lineLimit(1)
                    }
                    .font(.system(size: 25, weight: .semibold))
                    Text(archive?.programmeTitle ?? program.current?.title ?? channel.name)
                        .font(.system(size: 48, weight: .bold)).lineLimit(1)
                    Text(detail)
                        .font(.system(size: 25)).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            progress
            if !actions.isEmpty {
                HStack(spacing: 16) {
                    ForEach(actions) { action in
                        let isSelected = action == selected
                        Label(action.title, systemImage: action.symbol)
                            .font(.system(size: 26, weight: .semibold))
                            .lineLimit(1)
                            .foregroundStyle(isSelected ? TVKyroFocus.focusedInk : .white)
                            .padding(.horizontal, 26)
                            .frame(height: 68)
                            .background(isSelected ? Color.white : Color.white.opacity(0.14), in: Capsule())
                            .scaleEffect(isSelected ? 1.05 : 1)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, TVScreenLayout.overscan.leading)
        .padding(.bottom, TVScreenLayout.overscan.bottom)
        .padding(.top, 160)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(stops: [.init(color: .clear, location: 0),
                                           .init(color: .black.opacity(0.62), location: 0.45),
                                           .init(color: .black.opacity(0.88), location: 1)],
                                   startPoint: .top, endPoint: .bottom))
        .accessibilityHidden(true)
    }

    private var detail: String {
        if let notice { return notice }
        if let archive {
            let day = Calendar.current.isDateInToday(archive.programmeStart) ? ""
                : archive.programmeStart.formatted(.dateTime.weekday(.wide)) + " "
            let aired = "Aired \(day)\(archive.programmeStart.formatted(date: .omitted, time: .shortened))"
            return [aired, position?.behindLiveText].compactMap(\.self).joined(separator: " · ")
        }
        if let next = program.next {
            return "Next at \(next.startsAt.formatted(date: .omitted, time: .shortened)): \(next.title)"
        }
        return program.current == nil ? "No program information" : channel.category
    }

    /// A replay's bar is the viewer's place in the program. The live bar is how far the broadcast has
    /// got, so it shows clock times and cannot be moved.
    @ViewBuilder
    private var progress: some View {
        if let position, position.programmeDuration > 0 {
            let offset = pendingSeek ?? position.programmeOffset
            HStack(spacing: 22) {
                Text(LiveTVNowPlayingInfo.clock(offset))
                TVKyroProgressLine(value: min(1, max(0, offset / position.programmeDuration)),
                                   height: pendingSeek == nil ? 8 : 14)
                Text(LiveTVNowPlayingInfo.clock(position.programmeDuration))
            }
            .font(.system(size: 25, weight: .medium).monospacedDigit())
        } else if archive == nil, let current = program.current {
            HStack(spacing: 22) {
                Text(current.startsAt, style: .time)
                TVKyroProgressLine(value: current.progress())
                Text(current.endsAt, style: .time)
            }
            .font(.system(size: 25, weight: .medium))
        }
    }
}

/// LIVE in red, or what kind of replay is on. Words, so it never relies on color.
private struct TVLiveOrReplayBadge: View {
    let archive: LiveTVArchiveRequest?

    var body: some View {
        Text(archive.map { $0.kind == .startOver ? "START OVER" : "REPLAY" } ?? "LIVE")
            .font(.system(size: 23, weight: .heavy))
            .foregroundStyle(archive == nil ? Color.white : TVKyroFocus.focusedInk)
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .background(archive == nil ? KyroTheme.live : .white, in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Channel guide

private struct TVChannelSurfOverlay: View {
    let surf: TVChannelSurf
    let channels: [LiveTVChannel]
    let playingID: String
    let isReplaying: Bool
    let notice: String?
    let service: LiveTVService
    let listings: (Int) -> [EPGProgram]
    let rules: (LiveTVChannel) -> TVReplayRules
    let isLoadingReplays: (String) -> Bool

    private static let nameWidth: CGFloat = 380
    private static let rowHeight: CGFloat = 92
    private static let gap: CGFloat = 8
    private static let inset: CGFloat = 80

    var body: some View {
        GeometryReader { proxy in
            let span = proxy.size.width - 2 * Self.inset - Self.nameWidth
            VStack(alignment: .leading, spacing: Self.gap) {
                Spacer(minLength: 0)
                timeHeader(span: span)
                ForEach(surf.rows, id: \.self) { row in
                    channelRow(row, span: span).frame(height: Self.rowHeight)
                }
                Text(hint)
                    .font(.system(size: 25)).foregroundStyle(KyroTheme.textSecondary)
                    .padding(.top, 10)
            }
            .padding(.horizontal, Self.inset)
            .padding(.bottom, 52)
            .background(
                LinearGradient(stops: [.init(color: .clear, location: 0.1), .init(color: .black.opacity(0.88), location: 0.42),
                                       .init(color: .black.opacity(0.96), location: 1)],
                               startPoint: .top, endPoint: .bottom))
        }
        .accessibilityHidden(true)
        // Guide data for the rows on screen, once the remote rests. This reads listings only; it
        // never opens a stream.
        .task(id: surf.row) {
            try? await Task.sleep(for: .milliseconds(350))
            for row in surf.rows where !Task.isCancelled {
                await service.refreshShortEPG(for: channels[row])
            }
        }
    }

    private var hint: String {
        if let notice { return notice }
        guard channels.indices.contains(surf.row) else { return "" }
        let selected = channels[surf.row]
        if surf.isInPast, let program = surf.selected(in: listings(surf.row)) {
            let availability = rules(selected).availability(program, now: surf.openedAt)
            return availability.isPlayable ? "Press Select to replay \(program.title)." : availability.reason ?? ""
        }
        if isLoadingReplays(selected.id) { return "Looking for earlier programs on \(selected.name)" }
        if selected.id == playingID {
            return isReplaying ? "Press Select to return to live." : "You are watching \(selected.name). Press Back to close."
        }
        return "Press Select to watch \(selected.name)."
    }

    private var isNowVisible: Bool { surf.openedAt >= surf.windowStart && surf.openedAt < surf.windowEnd }

    private func x(_ date: Date, span: CGFloat) -> CGFloat {
        span * min(max(date.timeIntervalSince(surf.windowStart) / TVChannelSurf.window, 0), 1)
    }

    private func timeHeader(span: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            // Days back, the clock times alone would be ambiguous.
            if !Calendar.current.isDate(surf.windowStart, inSameDayAs: surf.openedAt) {
                Text(surf.windowStart.formatted(.dateTime.weekday(.wide).month().day()))
                    .font(.system(size: 25, weight: .bold))
                    .frame(width: Self.nameWidth, alignment: .leading)
            }
            ForEach(0..<5, id: \.self) { slot in
                let date = surf.windowStart.addingTimeInterval(Double(slot) * 30 * 60)
                Text(date, style: .time)
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(KyroTheme.textSecondary)
                    .offset(x: Self.nameWidth + x(date, span: span))
            }
            if isNowVisible {
                Text(surf.openedAt, style: .time)
                    .font(.system(size: 23, weight: .bold))
                    .padding(.horizontal, 14).padding(.vertical, 5)
                    .background(KyroTheme.accent, in: Capsule())
                    .offset(x: Self.nameWidth + max(0, x(surf.openedAt, span: span) - 40))
            }
        }
        .frame(height: 42, alignment: .leading)
    }

    private func channelRow(_ row: Int, span: CGFloat) -> some View {
        let channel = channels[row]
        let isSelectedRow = row == surf.row
        return HStack(spacing: 0) {
            HStack(spacing: 16) {
                LiveTVChannelLogo(channel: channel, size: CGSize(width: 84, height: 56), placeholderStyle: .clear)
                Text(channel.name)
                    .font(.system(size: 27, weight: isSelectedRow ? .bold : .medium))
                    .foregroundStyle(isSelectedRow ? .white : KyroTheme.textSecondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.trailing, 14)
            .frame(width: Self.nameWidth)
            programs(row: row, channel: channel, span: span)
        }
    }

    private func programs(row: Int, channel: LiveTVChannel, span: CGFloat) -> some View {
        let visible = listings(row).filter { $0.end > surf.windowStart && $0.start < surf.windowEnd }
        let selected = row == surf.row ? surf.selected(in: visible) : nil
        return ZStack(alignment: .leading) {
            if visible.isEmpty {
                cell(title: service.isGuideChannelLoading(channel) ? "Loading guide" : "No guide information",
                     detail: channel.id == playingID ? "Watching" : nil,
                     isSelected: row == surf.row, width: span)
            }
            ForEach(visible, id: \.id) { program in
                let start = x(program.start, span: span)
                cell(title: program.title, detail: detail(program, channel: channel),
                     isSelected: program.id == selected?.id,
                     width: max(4, x(program.end, span: span) - start - Self.gap))
                    .offset(x: start)
            }
            if isNowVisible {
                Rectangle().fill(KyroTheme.accent).frame(width: 3)
                    .offset(x: x(surf.openedAt, span: span))
            }
        }
        .frame(width: span, height: Self.rowHeight, alignment: .leading)
        .clipped()
    }

    private func detail(_ program: EPGProgram, channel: LiveTVChannel) -> String {
        if program.start > surf.openedAt {
            return "Starts \(program.start.formatted(date: .omitted, time: .shortened))"
        }
        if program.end <= surf.openedAt {
            return rules(channel).availability(program, now: surf.openedAt).isPlayable ? "Replay" : "Not available"
        }
        let until = "Until \(program.end.formatted(date: .omitted, time: .shortened))"
        return channel.id == playingID && !isReplaying ? "\(until) · watching" : until
    }

    private func cell(title: String, detail: String?, isSelected: Bool, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 27, weight: .semibold)).lineLimit(1)
            if let detail {
                Text(detail).font(.system(size: 23)).opacity(0.75).lineLimit(1)
            }
        }
        .foregroundStyle(isSelected ? TVKyroFocus.focusedInk : .white)
        .padding(.horizontal, 18)
        .frame(width: width, height: Self.rowHeight, alignment: .leading)
        .background(isSelected ? Color.white : Color.white.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipped()
    }
}
#endif
