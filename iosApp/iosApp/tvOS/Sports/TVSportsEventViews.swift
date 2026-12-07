#if os(tvOS)
import SwiftUI
import NukeUI

// MARK: - Shared pieces

enum TVSportsFormat {
    /// "Today · 7:30 PM" in the Apple TV's own time zone. Never a clock time the provider did not give.
    static func startText(_ game: KyroSportsGame) -> String {
        guard let start = game.startTime else { return "Time TBD" }
        return KyroSportsStartTimeText.line(start: start, isTimeTBD: game.isStartTimeTBD, now: .now,
                                            calendar: .autoupdatingCurrent)
    }

    /// The same, naming the zone, so a wrong Apple TV clock setting is visible.
    static func startTextWithZone(_ game: KyroSportsGame) -> String {
        guard let start = game.startTime, !game.isStartTimeTBD else { return startText(game) }
        let zone = TimeZone.autoupdatingCurrent.abbreviation(for: start) ?? ""
        return "\(startText(game)) \(zone)"
    }

    /// The matchup's middle: "Today" over "7:30 PM", or the clock or result.
    static func centerLines(_ game: KyroSportsGame) -> [String] {
        guard game.status.isScheduled else { return [game.statusLine] }
        return startText(game).components(separatedBy: " · ")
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
    let favorites: Set<String>
    let select: () -> Void
    let openDetails: () -> Void
    let toggleFavorite: (KyroSportsTeam) -> Void

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 16) {
                status
                teamRow(game.away)
                teamRow(game.home)
                Text(footer)
                    .font(.system(size: 23)).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                let colors = TVTeamColor.pair(away: game.away.team, home: game.home.team)
                LinearGradient(colors: [colors.away.opacity(0.42), Color.siloSurfaceVariant, colors.home.opacity(0.34)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .background(Color.siloSurfaceVariant)
                    .clipShape(RoundedRectangle(cornerRadius: SiloTheme.cardCornerRadius, style: .continuous))
            }
            .overlay {
                RoundedRectangle(cornerRadius: SiloTheme.cardCornerRadius)
                    .strokeBorder(game.status.isLive ? KyroTheme.live.opacity(0.40) : .white.opacity(0.12))
            }
            .overlay(alignment: .topTrailing) {
                if isPlaying { TVKyroPlayingBadge().padding(14) }
            }
        }
        .buttonStyle(TVKyroCardFocusStyle(cornerRadius: SiloTheme.cardCornerRadius))
        .contextMenu {
            Button("Game Details", systemImage: "info.circle", action: openDetails)
            ForEach([game.away.team, game.home.team]) { team in
                let follows = favorites.contains(TVSportsFavorites.key(team))
                Button(follows ? "Unfollow \(team.shortName)" : "Follow \(team.shortName)",
                       systemImage: follows ? "star.slash" : "star") { toggleFavorite(team) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var status: some View {
        HStack(spacing: 10) {
            if game.status.isLive {
                Label("LIVE", systemImage: "dot.radiowaves.left.and.right")
                    .font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(KyroTheme.live.opacity(0.70), in: Capsule())
                    .accessibilityHidden(true)
            }
            Text(TVSportsFormat.statusText(game))
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(game.status.isLive ? Color.siloOnSurface : KyroTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    /// The league, then where it is on.
    private var footer: String {
        [game.league.shortName, game.broadcast].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func teamRow(_ side: KyroGameTeam) -> some View {
        HStack(spacing: 16) {
            TVSportsTeamLogo(team: side.team, size: 56)
            Text(side.team.shortName)
                .font(.system(size: 29, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if favorites.contains(TVSportsFavorites.key(side.team)) {
                Image(systemName: "star.fill").font(.system(size: 20)).foregroundStyle(KyroTheme.highlight)
            }
            Spacer(minLength: 8)
            if game.hasScore, let score = side.score {
                Text("\(score)").font(.system(size: 40, weight: .bold).monospacedDigit())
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
    let favorites: Set<String>
    let toggleFavorite: (KyroSportsTeam) -> Void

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
        HStack(spacing: 18) {
            ForEach([game.away.team, game.home.team]) { team in
                let follows = favorites.contains(TVSportsFavorites.key(team))
                Button { toggleFavorite(team) } label: {
                    Label(follows ? "Following \(team.shortName)" : "Follow \(team.shortName)",
                          systemImage: follows ? "star.fill" : "star")
                }
                .buttonStyle(TVKyroChipStyle(isSelected: follows))
            }
        }
        .padding(.vertical, 8)
        if game.status.isScheduled {
            row("Starts", TVSportsFormat.startTextWithZone(game))
        } else {
            row("Status", TVSportsFormat.statusText(game))
        }
        if let venue = game.venue, !venue.isEmpty { row("Venue", venue) }
        if let broadcast = game.broadcast, !broadcast.isEmpty { row("Broadcast", broadcast) }
        if let note = game.note, !note.isEmpty { row("Event", note) }
        if let tournament = game.tournament, !tournament.isEmpty, tournament != game.note {
            row("Tournament", [tournament, game.round].compactMap { $0 }.joined(separator: " · "))
        }
        if let situation = game.situation, !situation.isEmpty { row("Situation", situation) }
        if !game.periods.isEmpty {
            row("Scoring", game.periods.map { "\($0.label) \($0.awayScore ?? 0)-\($0.homeScore ?? 0)" }.joined(separator: "   "))
        }
        if let pregame = loaded?.pregame, pregame.hasGameContent {
            TVSportsPregameOverview(context: pregame, game: game)
        } else {
            notice
        }
    }

    /// The game's own statistics once it starts. Before that, season figures, labeled as such.
    @ViewBuilder
    private var teamStats: some View {
        let teams = loaded?.teamStatistics ?? []
        if teams.count >= 2 {
            TVSportsComparisonTable(left: teams[0].abbreviation, right: teams[1].abbreviation,
                                    rows: TVSportsComparison.rows(teams[0].statistics, teams[1].statistics))
        } else if let away = loaded?.pregame?.away, let home = loaded?.pregame?.home,
                  !away.seasonStatistics.isEmpty || !home.seasonStatistics.isEmpty {
            heading("Season averages")
            TVSportsComparisonTable(left: away.abbreviation, right: home.abbreviation,
                                    rows: TVSportsComparison.rows(away.seasonStatistics, home.seasonStatistics))
        } else {
            notice
        }
    }

    @ViewBuilder
    private var playerStats: some View {
        let teams = loaded?.playerBoxScores ?? []
        if let pregame = loaded?.pregame, teams.isEmpty, let away = pregame.away, let home = pregame.home,
           !away.leaders.isEmpty || !home.leaders.isEmpty {
            heading("Season leaders")
            HStack(alignment: .top, spacing: 40) {
                TVSportsLeaderList(team: away)
                TVSportsLeaderList(team: home)
            }
        } else if teams.isEmpty {
            notice
        } else {
            let index = min(playerTeamIndex, teams.count - 1)
            HStack(spacing: 18) {
                ForEach(Array(teams.enumerated()), id: \.element.id) { offset, team in
                    Button(team.displayName) { playerTeamIndex = offset }
                        .buttonStyle(TVKyroChipStyle(isSelected: index == offset))
                }
            }
            ForEach(teams[index].groups) { group in
                heading(group.name)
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

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 31, weight: .bold)).foregroundStyle(.white).padding(.top, 12)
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
            notice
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
            // Experimental 8: the same measurements and confidence states as Alternate Feeds.
            // Reading the revision re-evaluates this list when a play is measured.
            let _ = service.smartStreamRevision
            let summaries = AppEdition.current == .marqueeTV
                ? service.tvStreamSummaries(for: result.matches.map(\.channel)) : [:]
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
                            if let summary = summaries[match.channel.id] {
                                Text(TVSmartStreamSelection.cardLine(summary))
                                    .font(.system(size: 21, weight: .medium)).foregroundStyle(Color.siloSecondaryText)
                                    .lineLimit(1)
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

    /// Says why a tab has nothing to show: still loading, refused, not started, or not published.
    @ViewBuilder
    private var notice: some View {
        let message = TVSportsDetailNotice.make(tab: tab, status: game.status, phase: details.phase,
                                                hasDetails: loaded != nil)
        if let message {
            HStack(spacing: 24) {
                if message.isLoading { ProgressView() }
                Text(message.text).font(.system(size: 27)).foregroundStyle(KyroTheme.textSecondary)
                if message.canRetry {
                    Button("Try Again") { Task { await details.load(for: game, force: true) } }
                        .buttonStyle(TVKyroActionStyle())
                }
            }
            .padding(.vertical, 20)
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
