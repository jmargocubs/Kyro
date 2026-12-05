#if os(tvOS)
import SwiftUI

/// The bottom of the live player: what is on, how far along it is, and the playback controls. Drawn
/// from state; the player's single focus owner moves the selection.
struct TVLivePlayerChrome: View {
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
        VStack(alignment: .leading, spacing: 28) {
            HStack(alignment: .bottom, spacing: 34) {
                LiveTVChannelLogo(channel: channel, size: CGSize(width: 176, height: 100), placeholderStyle: .clear)
                    .padding(.horizontal, 18).padding(.vertical, 14)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 14) {
                        TVLiveOrReplayBadge(archive: archive)
                        Text(channel.name).lineLimit(1)
                        if archive == nil, !channel.category.isEmpty {
                            Text(channel.category).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
                        }
                    }
                    .font(.system(size: 25, weight: .semibold))
                    Text(archive?.programmeTitle ?? program.current?.title ?? channel.name)
                        .font(.system(size: 50, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                    Text(detail)
                        .font(.system(size: 26)).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            progress
            if !actions.isEmpty { controls }
        }
        .padding(.horizontal, TVScreenLayout.overscan.leading)
        .padding(.bottom, TVScreenLayout.overscan.bottom)
        .padding(.top, 220)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(stops: [.init(color: .clear, location: 0),
                                           .init(color: KyroTheme.background.opacity(0.70), location: 0.42),
                                           .init(color: KyroTheme.background.opacity(0.96), location: 1)],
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
        return program.current == nil ? "No program information" : ""
    }

    // MARK: Progress

    /// Live, the line is how far the broadcast has got: thin, red, between clock times, with nothing
    /// to move. A replay's is the viewer's own place: a thicker white line with a handle.
    @ViewBuilder
    private var progress: some View {
        if let position, position.programmeDuration > 0 {
            let offset = pendingSeek ?? position.programmeOffset
            HStack(spacing: 22) {
                Text(LiveTVNowPlayingInfo.clock(offset))
                TVReplaySeekLine(value: min(1, max(0, offset / position.programmeDuration)),
                                 reachable: position.reachableProgress, isSeeking: pendingSeek != nil)
                Text("-" + LiveTVNowPlayingInfo.clock(max(0, position.programmeDuration - offset)))
            }
            .font(.system(size: 25, weight: .semibold).monospacedDigit())
        } else if archive == nil, let current = program.current {
            HStack(spacing: 22) {
                Text(current.startsAt, style: .time)
                TVKyroProgressLine(value: current.progress(), height: 5)
                Text(current.endsAt, style: .time)
            }
            .font(.system(size: 25, weight: .medium))
            .foregroundStyle(KyroTheme.textSecondary)
        }
    }

    // MARK: Controls

    /// Playback on the left, browsing and settings on the right. Only the selected control is named,
    /// so the longest set still fits on one line.
    private var controls: some View {
        HStack(spacing: 20) {
            ForEach(actions.filter(\.isTransport)) { control($0) }
            Spacer(minLength: 40)
            ForEach(actions.filter { !$0.isTransport }) { control($0) }
        }
        .padding(.bottom, 44)
    }

    private func control(_ action: TVLivePlayerAction) -> some View {
        let isSelected = action == selected
        return Image(systemName: action.symbol)
            .font(.system(size: 32, weight: .semibold))
            .foregroundStyle(isSelected ? TVKyroFocus.focusedInk : .white)
            .frame(width: 80, height: 80)
            .background(isSelected ? Color.white : Color.white.opacity(0.14), in: Circle())
            .scaleEffect(isSelected ? 1.08 : 1)
            .overlay(alignment: captionAlignment(action)) {
                if isSelected {
                    Text(action.title)
                        .font(.system(size: 25, weight: .semibold))
                        .fixedSize()
                        .offset(y: 46)
                }
            }
    }

    /// Captions at either end of the row grow inward, so none runs off the screen.
    private func captionAlignment(_ action: TVLivePlayerAction) -> Alignment {
        if action == actions.first { return .bottomLeading }
        if action == actions.last { return .bottomTrailing }
        return .bottom
    }
}

private struct TVReplaySeekLine: View {
    let value: Double
    let reachable: Double
    let isSeeking: Bool

    var body: some View {
        let height: CGFloat = isSeeking ? 14 : 10
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.20))
                Capsule().fill(Color.white.opacity(0.28)).frame(width: width * reachable)
                Capsule().fill(Color.white).frame(width: max(height, width * value))
                Circle().fill(Color.white)
                    .frame(width: isSeeking ? 34 : 24, height: isSeeking ? 34 : 24)
                    .shadow(color: .black.opacity(0.5), radius: 6)
                    .offset(x: width * value - (isSeeking ? 17 : 12))
            }
            .frame(height: height)
            .frame(maxHeight: .infinity)
        }
        .frame(height: 34)
    }
}

/// LIVE in red, or what kind of replay is on. Words, so it never relies on color.
struct TVLiveOrReplayBadge: View {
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

/// Why a channel isn't playing, in words. Technical detail stays in Player Settings.
struct TVLivePlayerFailureCard: View {
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "tv.slash")
                .font(.system(size: 58, weight: .medium))
                .foregroundStyle(KyroTheme.accentInk)
            Text(title).font(.system(size: 40, weight: .bold)).multilineTextAlignment(.center)
            Text(message)
                .font(.siloBody).foregroundStyle(KyroTheme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 860)
        .padding(.horizontal, 60).padding(.vertical, 48)
        .background(Color.siloSurface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Color.siloOutline) }
        .padding(.bottom, 380)
    }
}
#endif
