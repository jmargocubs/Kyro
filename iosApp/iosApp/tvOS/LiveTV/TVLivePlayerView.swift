#if os(tvOS)
import AetherEngine
import SwiftUI

/// The Apple TV live player. One full-screen control owns the remote for the whole time a channel
/// plays, and the overlays are drawn from state, so focus cannot be lost while they come and go.
///
/// Up or Down opens the channel guide over the picture. Moving through it only reads guide data;
/// the stream changes when Select is pressed. Back closes an open overlay first, then the player.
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
    @State private var action: TVLivePlayerAction = .guide
    @State private var isShowingOptions = false
    /// Restarts the timer that hides the banner and the controls.
    @State private var interaction = 0
    @FocusState private var ownsRemote: Bool

    init(channel: LiveTVChannel, channels: [LiveTVChannel], session: LiveTVPlayerSession, service: LiveTVService) {
        _channel = State(initialValue: channel)
        self.channels = channels
        self.session = session
        self.service = service
    }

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
        }
        .onChange(of: session.state) { _, state in
            if state == .failed, layer != .guide {
                action = session.canRetry ? .retry : .guide
                show(.controls)
            } else {
                if !actions.contains(action) { action = actions.first ?? .guide }
                interaction += 1
            }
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
            openGuide()
        case .controls:
            switch direction {
            case .left: stepAction(-1)
            case .right: stepAction(1)
            default: openGuide()
            }
        case .guide:
            guard var next = surf else { return }
            switch direction {
            case .up: next.moveRow(by: -1)
            case .down: next.moveRow(by: 1)
            case .left: next.moveEarlier(in: listings(at: next.row))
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
            guard let surf, channels.indices.contains(surf.row) else { return }
            let selected = channels[surf.row]
            if selected.id != channel.id {
                guard service.playFromPlayerPicker(selected) else { return }
                channel = selected
            }
            show(.banner)
        }
    }

    private func back() {
        if layer.closesOnBack {
            layer = .none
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
        show(.guide)
    }

    // MARK: Controls

    private var actions: [TVLivePlayerAction] {
        let hasPicture = session.state == .playing || session.state == .paused || session.state == .buffering
        return TVLivePlayerAction.available(state: session.state, canRetry: session.canRetry,
                                            isFavorite: service.isFavorite(channel), hasOptions: hasPicture)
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
        case .pause, .resume:
            session.togglePlayback()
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
        case .none, .banner: return channel.name
        }
    }

    private func listings(at row: Int) -> [EPGProgram] {
        guard let surf, channels.indices.contains(row) else { return [] }
        return service.guidePrograms(
            for: channels[row],
            overlapping: DateInterval(start: surf.openedAt, duration: TVChannelSurf.horizon))
    }

    // MARK: Overlays

    @ViewBuilder
    private var overlays: some View {
        ZStack(alignment: .bottom) {
            status.frame(maxWidth: .infinity, maxHeight: .infinity)
            switch layer {
            case .none:
                EmptyView()
            case .banner, .controls:
                TVLivePlayerBanner(channel: channel, program: service.programPair(for: channel),
                                   actions: layer == .controls ? actions : [], selected: action)
                    .transition(.opacity)
            case .guide:
                if let surf {
                    TVChannelSurfOverlay(surf: surf, channels: channels, playingID: channel.id, service: service,
                                         listings: listings(at:))
                        .transition(.opacity)
                }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch session.state {
        case .connecting, .buffering:
            ProgressView().controlSize(.large).tint(.white)
                .accessibilityLabel(session.state == .connecting ? "Connecting" : "Buffering")
        case .failed:
            VStack(spacing: 14) {
                Text("\(channel.name) is not playing").font(.siloHeadline)
                Text(session.errorMessage ?? LiveTVPlaybackFailure.unknown.message)
                    .font(.siloBody).foregroundStyle(KyroTheme.textSecondary)
                    .multilineTextAlignment(.center)
                if let detail = session.failureDetail {
                    Text(detail).font(.system(size: 23)).foregroundStyle(KyroTheme.textSecondary)
                }
            }
            .frame(maxWidth: 900)
            .padding(44)
            .background(Color.siloSurface.opacity(0.94), in: RoundedRectangle(cornerRadius: 20))
            .padding(.bottom, 180)
        case .playing, .paused, .stopped:
            EmptyView()
        }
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
    let actions: [TVLivePlayerAction]
    let selected: TVLivePlayerAction

    var body: some View {
        VStack(alignment: .leading, spacing: 34) {
            HStack(alignment: .bottom, spacing: 40) {
                LiveTVChannelLogo(channel: channel, size: CGSize(width: 190, height: 106), placeholderStyle: .clear)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Circle().fill(KyroTheme.live).frame(width: 13, height: 13)
                        Text(channel.name)
                    }
                    .font(.system(size: 25, weight: .semibold))
                    Text(program.current?.title ?? channel.category)
                        .font(.system(size: 48, weight: .bold)).lineLimit(1)
                    if let next = program.next {
                        Text("Next at \(next.startsAt.formatted(date: .omitted, time: .shortened)): \(next.title)")
                            .font(.system(size: 25)).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            if let current = program.current {
                HStack(spacing: 22) {
                    Text(current.startsAt, style: .time)
                    TVKyroProgressLine(value: current.progress())
                    Text(current.endsAt, style: .time)
                }
                .font(.system(size: 25, weight: .medium))
            }
            if !actions.isEmpty {
                HStack(spacing: 18) {
                    ForEach(actions) { action in
                        let isSelected = action == selected
                        Label(action.title, systemImage: action.symbol)
                            .font(.system(size: 27, weight: .semibold))
                            .foregroundStyle(isSelected ? TVKyroFocus.focusedInk : .white)
                            .padding(.horizontal, 30)
                            .frame(height: 68)
                            .background(isSelected ? Color.white : Color.white.opacity(0.14), in: Capsule())
                            .scaleEffect(isSelected ? 1.05 : 1)
                    }
                }
            }
        }
        .padding(.horizontal, 80)
        .padding(.bottom, 64)
        .padding(.top, 220)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.92)], startPoint: .top, endPoint: .bottom))
        .accessibilityHidden(true)
    }
}

// MARK: - Channel guide

private struct TVChannelSurfOverlay: View {
    let surf: TVChannelSurf
    let channels: [LiveTVChannel]
    let playingID: String
    let service: LiveTVService
    let listings: (Int) -> [EPGProgram]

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
        guard channels.indices.contains(surf.row) else { return "" }
        let selected = channels[surf.row]
        return selected.id == playingID ? "You are watching \(selected.name). Press Back to close."
            : "Press Select to watch \(selected.name)."
    }

    private func x(_ date: Date, span: CGFloat) -> CGFloat {
        span * min(max(date.timeIntervalSince(surf.windowStart) / TVChannelSurf.window, 0), 1)
    }

    private func timeHeader(span: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            ForEach(0..<5, id: \.self) { slot in
                let date = surf.windowStart.addingTimeInterval(Double(slot) * 30 * 60)
                Text(date, style: .time)
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(KyroTheme.textSecondary)
                    .offset(x: Self.nameWidth + x(date, span: span))
            }
            if surf.openedAt >= surf.windowStart {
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
            if surf.openedAt >= surf.windowStart {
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
        let until = "Until \(program.end.formatted(date: .omitted, time: .shortened))"
        return channel.id == playingID ? "\(until) · watching" : until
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
