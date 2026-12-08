#if os(tvOS)
import SwiftUI

/// The bottom of the live player (Experimental 6, after IMG_9117): a restrained gradient, a small
/// logo tile and LIVE badge, the program in large type with its schedule and what is next, one thin
/// line, then playback controls centered and the secondary controls compact on the right. Drawn from
/// state; the player's single focus owner moves the selection.
///
/// Live, the line is how far the broadcast has got and has no handle or clock: it is not a seek
/// position. Only a replay shows a seekable timeline with elapsed and remaining time.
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
    /// Measured stream facts (`TVLiveStreamFacts.chips`), shown with the controls. Never invented.
    var chips: [String] = []
    /// Experimental 9: the playing stream's score from the shared summary (the same one as Sports
    /// and Alternate Feeds), nil during a replay. Never a number without measurements.
    var score: TVSmartStreamSelection.Summary? = nil
    /// The focused control's caption, such as "Last · ESPN" for Previous Channel.
    var caption: (TVLivePlayerAction) -> String = { $0.title }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if !actions.isEmpty, !chips.isEmpty || score != nil { chipRow }
            HStack(alignment: .center, spacing: 28) {
                LiveTVChannelLogo(channel: channel, size: CGSize(width: 132, height: 74), placeholderStyle: .clear)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        TVLiveOrReplayBadge(archive: archive)
                        Text(channel.name).lineLimit(1).foregroundStyle(Color.white.opacity(0.78))
                    }
                    .font(.system(size: 22, weight: .semibold))
                    Text(archive?.programmeTitle ?? program.current?.title ?? channel.name)
                        .font(.system(size: 42, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
                    scheduleLine
                }
                Spacer(minLength: 0)
            }
            progress
            if !actions.isEmpty { controls }
        }
        .padding(.horizontal, TVScreenLayout.overscan.leading)
        .padding(.bottom, TVScreenLayout.overscan.bottom)
        .padding(.top, 170)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(stops: [.init(color: .clear, location: 0),
                                           .init(color: .black.opacity(0.45), location: 0.45),
                                           .init(color: .black.opacity(0.82), location: 1)],
                                   startPoint: .top, endPoint: .bottom))
        .accessibilityHidden(true)
    }

    // MARK: Text

    private var scheduleLine: some View {
        HStack(spacing: 18) {
            if let notice {
                Text(notice).foregroundStyle(KyroTheme.accentInk)
            } else if let archive {
                Text(replayDetail(archive))
            } else {
                if let current = program.current {
                    Text(current.startsAt.formatted(date: .omitted, time: .shortened) + " – "
                         + current.endsAt.formatted(date: .omitted, time: .shortened))
                }
                if let next = program.next {
                    Text("Up next").foregroundStyle(Color.white.opacity(0.55))
                    Text(next.title).foregroundStyle(Color.white.opacity(0.85))
                } else if program.current == nil {
                    Text("No program information").foregroundStyle(Color.white.opacity(0.6))
                }
            }
        }
        .font(.system(size: 24, weight: .medium))
        .lineLimit(1)
    }

    private func replayDetail(_ archive: LiveTVArchiveRequest) -> String {
        let day = Calendar.current.isDateInToday(archive.programmeStart) ? ""
            : archive.programmeStart.formatted(.dateTime.weekday(.wide)) + " "
        let aired = "Aired \(day)\(archive.programmeStart.formatted(date: .omitted, time: .shortened))"
        return [aired, position?.behindLiveText].compactMap(\.self).joined(separator: " · ")
    }

    /// The score leads the technical row. When the row is too wide, the score takes a line of its
    /// own above the facts instead of anything being cut (Experimental 9).
    private var chipRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                scoreChip
                factChips
            }
            VStack(alignment: .leading, spacing: 10) {
                scoreChip
                factChips
            }
        }
    }

    @ViewBuilder
    private var scoreChip: some View {
        if let score {
            TVStreamScoreBadge(summary: score)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.55), in: Capsule())
        }
    }

    private var factChips: some View {
        HStack(spacing: 12) {
            ForEach(chips, id: \.self) { chip in
                Text(chip)
                    .font(.system(size: 21, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 16).padding(.vertical, 7)
                    .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    // MARK: Progress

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
            .font(.system(size: 23, weight: .semibold).monospacedDigit())
        } else if archive == nil, let current = program.current {
            // Broadcast progress only: thin, no handle, no clock.
            TVKyroProgressLine(value: current.progress(), height: 4)
        }
    }

    // MARK: Controls

    /// Playback centered; browsing, shortcuts and settings compact on the right. Only the selected
    /// control is named, in a label above it.
    private var controls: some View {
        ZStack {
            HStack(spacing: 22) {
                ForEach(actions.filter(\.isTransport)) { control($0, prominent: true) }
            }
            .frame(maxWidth: .infinity)
            HStack(spacing: 16) {
                Spacer(minLength: 0)
                ForEach(actions.filter { !$0.isTransport }) { control($0, prominent: false) }
            }
        }
        .padding(.top, 52)
    }

    private func control(_ action: TVLivePlayerAction, prominent: Bool) -> some View {
        let isSelected = action == selected
        let side: CGFloat = prominent ? 76 : 62
        let shape = RoundedRectangle(cornerRadius: prominent ? side / 2 : 16, style: .continuous)
        return Image(systemName: action.symbol)
            .font(.system(size: prominent ? 30 : 24, weight: .semibold))
            .foregroundStyle(isSelected ? TVKyroFocus.focusedInk : .white)
            .frame(width: side, height: side)
            .background(isSelected ? Color.white : Color.white.opacity(0.16), in: shape)
            .scaleEffect(isSelected ? 1.1 : 1)
            .overlay(alignment: captionAlignment(action)) {
                if isSelected {
                    Text(caption(action))
                        .font(.system(size: 22, weight: .semibold))
                        .padding(.horizontal, 14).padding(.vertical, 5)
                        .background(Color.black.opacity(0.7), in: Capsule())
                        .fixedSize()
                        .offset(y: -(side / 2 + 30))
                }
            }
    }

    /// The last caption on the right grows inward, so none runs off the screen.
    private func captionAlignment(_ action: TVLivePlayerAction) -> Alignment {
        if !action.isTransport, action == actions.last { return .trailing }
        return .center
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
