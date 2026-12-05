#if os(tvOS)
import SwiftUI

/// Every channel against time, over the picture. Independent of one channel's earlier programs.
struct TVChannelGuideOverlay: View {
    let surf: TVChannelSurf
    let channels: [LiveTVChannel]
    let playingID: String
    let isReplaying: Bool
    let notice: String?
    let service: LiveTVService
    let listings: (Int) -> [EPGProgram]
    let rules: (LiveTVChannel) -> TVReplayRules
    let isLoadingReplays: (String) -> Bool

    private static let nameWidth: CGFloat = 420
    private static let rowHeight: CGFloat = 98
    private static let gap: CGFloat = 10
    private static let inset: CGFloat = 80

    var body: some View {
        GeometryReader { proxy in
            let span = proxy.size.width - 2 * Self.inset - Self.nameWidth
            VStack(alignment: .leading, spacing: Self.gap) {
                Spacer(minLength: 0)
                header.padding(.bottom, 18)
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
                LinearGradient(stops: [.init(color: KyroTheme.background.opacity(0.35), location: 0),
                                       .init(color: KyroTheme.background.opacity(0.90), location: 0.22),
                                       .init(color: KyroTheme.background.opacity(0.98), location: 0.45)],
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

    /// The selected program in full; the grid can only show a short title.
    @ViewBuilder
    private var header: some View {
        if channels.indices.contains(surf.row) {
            let program = surf.selected(in: listings(surf.row))
            VStack(alignment: .leading, spacing: 8) {
                Text([channels[surf.row].name, program.map {
                    LiveTVWatchNowPlaying.window($0.start, $0.end)
                }].compactMap(\.self).joined(separator: " · "))
                    .font(.system(size: 25, weight: .semibold)).foregroundStyle(KyroTheme.accentInk)
                Text(program?.title ?? "No program information")
                    .font(.system(size: 46, weight: .bold)).lineLimit(1)
                Text(program?.summary ?? program?.subtitle ?? " ")
                    .font(.system(size: 25)).foregroundStyle(KyroTheme.textSecondary)
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: 1200, alignment: .leading)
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
            .padding(.horizontal, 16)
            .frame(width: Self.nameWidth - Self.gap, height: Self.rowHeight)
            .background(isSelectedRow ? KyroTheme.selectedFill : Color.siloSurface,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.trailing, Self.gap)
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
        .background(isSelected ? Color.white : Color.siloSurfaceElevated,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipped()
    }
}
#endif
