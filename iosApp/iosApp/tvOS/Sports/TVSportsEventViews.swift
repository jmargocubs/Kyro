#if os(tvOS)
import SwiftUI
import NukeUI

// MARK: - Shared pieces

enum TVSportsFormat {
    /// "Today 7:30 PM" style start text. Never shows a clock time the provider did not give.
    static func startText(_ game: KyroSportsGame) -> String {
        guard let start = game.startTime else { return "Time TBD" }
        if game.isStartTimeTBD { return start.formatted(.dateTime.weekday(.abbreviated).month().day()) + " · Time TBD" }
        return start.formatted(.dateTime.weekday(.abbreviated).month().day().hour().minute())
    }

    static func statusText(_ game: KyroSportsGame) -> String {
        switch game.status {
        case .live: game.statusLine
        case .scheduled: startText(game)
        default: game.statusLine
        }
    }
}

struct TVSportsTeamLogo: View {
    let team: KyroSportsTeam
    var size: CGFloat = 64

    var body: some View {
        LazyImage(url: team.darkLogoURL ?? team.logoURL ?? team.flagURL) { state in
            if let image = state.image {
                image.resizable().scaledToFit()
            } else {
                Text(team.abbreviation.prefix(3))
                    .font(.system(size: max(size * 0.34, 17), weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(TVTeamColor.solid(team), in: RoundedRectangle(cornerRadius: size * 0.2))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Card

struct TVSportsEventCard: View {
    let game: KyroSportsGame
    let isPlaying: Bool
    let select: () -> Void
    let openDetails: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 14) {
                status
                teamRow(game.away)
                teamRow(game.home)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.siloSurfaceVariant, in: RoundedRectangle(cornerRadius: SiloTheme.cornerRadius, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if isPlaying { TVKyroPlayingBadge().padding(14) }
            }
        }
        .buttonStyle(TVKyroCardFocusStyle(cornerRadius: SiloTheme.cornerRadius))
        .contextMenu { Button("Event Details", systemImage: "info.circle", action: openDetails) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var status: some View {
        HStack(spacing: 10) {
            if game.status.isLive { Circle().fill(KyroTheme.live).frame(width: 13, height: 13) }
            Text(statusText)
                .font(.system(size: 25, weight: game.status.isLive ? .semibold : .regular))
                .foregroundStyle(game.status.isLive ? Color.siloOnSurface : KyroTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    private var statusText: String {
        guard !game.status.isLive, let broadcast = game.broadcast, !broadcast.isEmpty else {
            return TVSportsFormat.statusText(game)
        }
        return "\(TVSportsFormat.statusText(game)) · \(broadcast)"
    }

    private func teamRow(_ side: KyroGameTeam) -> some View {
        HStack(spacing: 16) {
            TVSportsTeamLogo(team: side.team, size: 50)
            Text(side.team.shortName)
                .font(.system(size: 29, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 8)
            if game.hasScore, let score = side.score {
                Text("\(score)").font(.system(size: 34, weight: .bold).monospacedDigit())
            }
        }
        .foregroundStyle(game.status.isFinal && side.isWinner == false ? KyroTheme.textSecondary : Color.siloOnSurface)
    }

    private var accessibilityText: String {
        let score = game.hasScore ? ", \(game.away.score ?? 0) to \(game.home.score ?? 0)" : ""
        return "\(game.away.team.fullName) at \(game.home.team.fullName)\(score), \(TVSportsFormat.statusText(game))"
    }
}

// MARK: - Details

enum TVSportsDetailTab: String, CaseIterable, Identifiable {
    case overview, stats, players, news, streams
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: "Overview"
        case .stats: "Team Stats"
        case .players: "Player Stats"
        case .news: "News"
        case .streams: "Streams"
        }
    }
}

struct TVSportsEventDetailView: View {
    let game: KyroSportsGame
    @Bindable var service: LiveTVService
    let close: () -> Void

    @State private var details = TVSportsStores.details
    @State private var tab: TVSportsDetailTab = .overview
    @State private var streamResult: KyroSportsStreamMatchResult?
    @State private var isSearchingStreams = false
    @State private var playerTeamIndex = 0
    @FocusState private var focusedTab: TVSportsDetailTab?
    @FocusState private var watchFocused: Bool

    private var loaded: KyroSportsEventDetails? {
        details.details?.gameID == game.id ? details.details : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TVScreenLayout.sectionSpacing) {
            matchupHeader.padding(.horizontal, -TVScreenLayout.pageHorizontalInset)
            tabRow
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    switch tab {
                    case .overview: overview
                    case .stats: teamStats
                    case .players: playerStats
                    case .news: news
                    case .streams: streams
                    }
                }
            }
            .tvEdgeToEdgeScroll(horizontalBleed: TVScreenLayout.pageHorizontalInset,
                                topRoom: TVScreenLayout.sectionSpacing)
            .focusSection()
        }
        .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        .padding(.top, TVTopMenuLayout.contentTopInset)
        .onExitCommand(perform: close)
        // Reloads only when the event changes; a live event refreshes itself on the shared cadence
        // and stops when this screen leaves.
        .task(id: game.id) { await details.keepCurrent(for: game) }
        .task(id: game.id) { await findStreams() }
        .task {
            if KyroSportsPlaybackEligibility.isInProgress(game) { watchFocused = true } else { focusedTab = tab }
        }
    }

    private var bestMatch: KyroSportsStreamMatch? { streamResult?.matches.first }

    private var matchupHeader: some View {
        TVSportsScoreboard(game: game) {
            if KyroSportsPlaybackEligibility.isInProgress(game) {
                // Present from the first frame, so it can hold focus while channels are matched.
                Button {
                    if let match = bestMatch, let streamResult {
                        service.playSportsStream(match, for: game, result: streamResult)
                    } else {
                        service.playSportsEvent(game)
                    }
                } label: {
                    Label(bestMatch.map { "Watch on \($0.channel.name)" } ?? "Watch Live", systemImage: "play.fill")
                }
                .buttonStyle(TVKyroActionStyle(isPrimary: true))
                .focused($watchFocused)
                if let count = streamResult?.matches.count, count > 1 {
                    Button("\(count - 1) other \(count == 2 ? "channel" : "channels")") {
                        tab = .streams
                        focusedTab = .streams
                    }
                    .buttonStyle(TVKyroActionStyle())
                }
            }
        }
        .focusSection()
    }

    private var tabRow: some View {
        HStack(spacing: 18) {
            ForEach(TVSportsDetailTab.allCases) { option in
                Button(option.title) { tab = option }
                    .buttonStyle(TVKyroChipStyle(isSelected: tab == option))
                    .focused($focusedTab, equals: option)
                    .accessibilityAddTraits(tab == option ? .isSelected : [])
            }
        }
        .focusSection()
    }

    // MARK: Tabs

    @ViewBuilder
    private var overview: some View {
        row("Status", TVSportsFormat.statusText(game))
        if let venue = game.venue, !venue.isEmpty { row("Venue", venue) }
        if let broadcast = game.broadcast, !broadcast.isEmpty { row("Broadcast", broadcast) }
        if let note = game.note, !note.isEmpty { row("Event", note) }
        if let tournament = game.tournament, !tournament.isEmpty {
            row("Tournament", [tournament, game.round].compactMap { $0 }.joined(separator: " · "))
        }
        if let situation = game.situation, !situation.isEmpty { row("Situation", situation) }
        if !game.periods.isEmpty {
            row("Scoring", game.periods.map { "\($0.label) \($0.awayScore ?? 0)-\($0.homeScore ?? 0)" }.joined(separator: "   "))
        }
        loadStateRow
    }

    @ViewBuilder
    private var teamStats: some View {
        let teams = loaded?.teamStatistics ?? []
        if teams.count >= 2 {
            let first = teams[0], second = teams[1]
            ForEach(first.statistics) { stat in
                HStack {
                    Text(stat.value).frame(width: 220, alignment: .leading)
                    Text(stat.label).frame(maxWidth: .infinity)
                    Text(second.statistics.first { $0.label == stat.label }?.value ?? "–")
                        .frame(width: 220, alignment: .trailing)
                }
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Color.siloOnSurface)
                .tvReadableRowFocus()
            }
        } else {
            loadStateRow
        }
    }

    @ViewBuilder
    private var playerStats: some View {
        let teams = loaded?.playerBoxScores ?? []
        if teams.isEmpty {
            loadStateRow
        } else {
            let index = min(playerTeamIndex, teams.count - 1)
            HStack(spacing: 18) {
                ForEach(Array(teams.enumerated()), id: \.element.id) { offset, team in
                    Button(team.abbreviation) { playerTeamIndex = offset }
                        .buttonStyle(TVKyroChipStyle(isSelected: index == offset))
                }
            }
            ForEach(teams[index].groups) { group in
                Text(group.name).font(.system(size: 28, weight: .bold)).foregroundStyle(KyroTheme.accentInk)
                    .padding(.top, 12)
                ForEach(group.tables(maximumColumns: 12)) { table in
                    statColumns(name: "Player", values: table.labels)
                        .foregroundStyle(Color.siloSecondaryText)
                        .accessibilityHidden(true)
                    ForEach(table.rows) { athlete in
                        statColumns(name: athlete.name, values: athlete.values)
                            .foregroundStyle(Color.siloOnSurface)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(([athlete.name] + zip(table.labels, athlete.values).map { "\($0) \($1)" })
                                .joined(separator: ", "))
                            .tvReadableRowFocus()
                    }
                }
            }
        }
    }

    private func statColumns(name: String, values: [String]) -> some View {
        HStack(spacing: 8) {
            Text(name).frame(width: 330, alignment: .leading).lineLimit(1)
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                Text(value).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .font(.system(size: 23, weight: .medium))
    }

    @ViewBuilder
    private var news: some View {
        let items = loaded?.news ?? []
        if items.isEmpty {
            loadStateRow
        } else {
            ForEach(items.prefix(20)) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.headline).font(.system(size: 26, weight: .semibold)).lineLimit(3)
                    Text(item.source).font(.system(size: 23)).foregroundStyle(Color.siloSecondaryText)
                }
                .foregroundStyle(Color.siloOnSurface)
                .frame(maxWidth: .infinity, alignment: .leading)
                .tvReadableRowFocus()
            }
        }
    }

    @ViewBuilder
    private var streams: some View {
        if !KyroSportsPlaybackEligibility.isInProgress(game) {
            row("Streams", "Matching streams are offered once the event is live.")
            if let broadcast = game.broadcast, !broadcast.isEmpty { row("Broadcast", broadcast) }
        } else if isSearchingStreams {
            HStack(spacing: 14) { ProgressView(); Text("Searching your Live TV channels…") }
                .font(.system(size: 25)).foregroundStyle(Color.siloSecondaryText)
        } else if let result = streamResult, !result.matches.isEmpty {
            ForEach(result.matches) { match in
                Button {
                    service.playSportsStream(match, for: game, result: result)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(match.channel.name).font(.system(size: 26, weight: .semibold))
                            if let reason = match.reasons.first {
                                Text(reason).font(.system(size: 23)).foregroundStyle(Color.siloSecondaryText)
                            }
                        }
                        Spacer()
                        Image(systemName: "play.fill")
                    }
                    .padding(20)
                    .background(Color.siloSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(TVKyroCardFocusStyle(cornerRadius: 16))
            }
        } else {
            row("Streams", "No channel in your Live TV provider matches this event.")
            if service.providers.isEmpty { row("Setup", "Add a provider in Live TV to find streams.") }
        }
    }

    // MARK: Helpers

    @ViewBuilder
    private var loadStateRow: some View {
        switch details.phase {
        case .loading, .idle:
            HStack(spacing: 14) { ProgressView(); Text("Loading event details…") }
                .font(.system(size: 25)).foregroundStyle(Color.siloSecondaryText).tvReadableRowFocus()
        case .failed(let error):
            if tab != .overview {
                Text(error.userMessage).font(.system(size: 25)).foregroundStyle(Color.siloSecondaryText).tvReadableRowFocus()
            }
        case .loaded:
            if loaded?.hasStatistics == false, tab != .overview, tab != .news {
                Text("Statistics are not published for this event yet.")
                    .font(.system(size: 25)).foregroundStyle(Color.siloSecondaryText).tvReadableRowFocus()
            } else if tab == .news, (loaded?.news ?? []).isEmpty {
                Text("No news for this event.").font(.system(size: 25)).foregroundStyle(Color.siloSecondaryText).tvReadableRowFocus()
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 24) {
            Text(label).font(.system(size: 25, weight: .semibold)).foregroundStyle(Color.siloSecondaryText)
                .frame(width: 200, alignment: .leading)
            Text(value).font(.system(size: 26, weight: .medium)).foregroundStyle(Color.siloOnSurface)
            Spacer()
        }
        .tvReadableRowFocus()
    }

    /// One local match pass per opened event: no network, and not repeated by focus changes.
    private func findStreams() async {
        guard KyroSportsPlaybackEligibility.isInProgress(game) else { return }
        isSearchingStreams = true
        streamResult = await service.sportsStreamMatches(for: game)
        isSearchingStreams = false
    }
}
#endif
