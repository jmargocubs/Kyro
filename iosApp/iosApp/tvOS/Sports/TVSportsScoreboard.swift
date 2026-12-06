#if os(tvOS)
import SwiftUI

/// The matchup shared by the Sports page's featured event and the event page: each team owns half,
/// with its logo at the outer edge and its score beside the status in the middle.
struct TVSportsMatchup: View {
    let game: KyroSportsGame

    var body: some View {
        HStack(spacing: 0) {
            side(game.away, isAway: true)
            center.frame(width: 340)
            side(game.home, isAway: false)
        }
        .foregroundStyle(.white)
    }

    private func side(_ side: KyroGameTeam, isAway: Bool) -> some View {
        HStack(spacing: 28) {
            if isAway {
                TVSportsTeamLogo(team: side.team, size: 156)
                name(side, alignment: .leading)
                Spacer(minLength: 0)
                score(side)
            } else {
                score(side)
                Spacer(minLength: 0)
                name(side, alignment: .trailing)
                TVSportsTeamLogo(team: side.team, size: 156)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func name(_ side: KyroGameTeam, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 6) {
            if let rank = side.rank, rank > 0 {
                Text("No. \(rank)").font(.system(size: 25, weight: .semibold)).opacity(0.8)
            }
            Text(side.team.shortName)
                .font(.system(size: 46, weight: .bold))
                .lineLimit(2)
                .minimumScaleFactor(0.65)
            if let record = side.displayRecord {
                Text(record).font(.system(size: 27, weight: .medium)).opacity(0.8)
            }
        }
        .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
    }

    @ViewBuilder
    private func score(_ side: KyroGameTeam) -> some View {
        if game.hasScore, let score = side.score {
            Text("\(score)")
                .font(.system(size: 116, weight: .bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .opacity(game.status.isFinal && side.isWinner == false ? 0.6 : 1)
                .layoutPriority(1)
        }
    }

    /// The clock while live, the start time before, the result after.
    private var center: some View {
        VStack(spacing: 10) {
            if game.status.isLive {
                Text("LIVE")
                    .font(.system(size: 23, weight: .heavy))
                    .padding(.horizontal, 14).padding(.vertical, 4)
                    .background(KyroTheme.live, in: RoundedRectangle(cornerRadius: 8))
            }
            ForEach(Array(TVSportsFormat.centerLines(game).enumerated()), id: \.offset) { index, line in
                Text(line)
                    .font(.system(size: index == 0 ? 36 : 29, weight: index == 0 ? .bold : .medium))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
            }
            if let broadcast = game.broadcast, !broadcast.isEmpty {
                Text(broadcast).font(.system(size: 25)).opacity(0.8).lineLimit(1)
            }
        }
        .padding(.horizontal, 16)
    }
}

/// Each team's color enters from its own edge and fades to charcoal behind the status, so neither
/// clashes with the other.
struct TVSportsTeamGradient: View {
    let game: KyroSportsGame

    var body: some View {
        let colors = TVTeamColor.pair(away: game.away.team, home: game.home.team)
        ZStack {
            Color.siloSurface
            LinearGradient(stops: [.init(color: colors.away, location: 0), .init(color: colors.away.opacity(0.55), location: 0.22),
                                   .init(color: .clear, location: 0.5)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: colors.home, location: 0), .init(color: colors.home.opacity(0.55), location: 0.22),
                                   .init(color: .clear, location: 0.5)], startPoint: .trailing, endPoint: .leading)
        }
    }
}

/// The rotating event at the top of the Sports page. Only the matchup changes as it rotates; the
/// buttons stay where they are, so focus has nothing to lose. No photograph is used because the
/// providers supply none.
struct TVSportsHero<Actions: View>: View {
    let game: KyroSportsGame
    let isPlaying: Bool
    let position: Int
    let count: Int
    @ViewBuilder let actions: Actions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 34) {
            TVSportsMatchup(game: game)
                // Fixed, so a rotation never moves the page below it.
                .frame(height: 264)
                .id(game.id)
                .transition(.opacity)
            HStack(spacing: 24) { actions }
        }
        .padding(.horizontal, 44)
        .padding(.vertical, 36)
        .background {
            TVSportsTeamGradient(game: game)
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.56)], startPoint: .center, endPoint: .bottom)
                }
                .id(game.id)
                .transition(.opacity)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(game.status.isLive ? KyroTheme.live.opacity(0.48) : Color.siloOutline)
        }
        .overlay(alignment: .topLeading) {
            Text([game.league.displayName, game.note].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 25, weight: .semibold)).opacity(0.85).lineLimit(1)
                .padding(26)
        }
        .overlay(alignment: .topTrailing) { if isPlaying { TVKyroPlayingBadge().padding(24) } }
        .overlay(alignment: .bottom) {
            if count > 1 {
                HStack(spacing: 10) {
                    ForEach(0..<count, id: \.self) { index in
                        Capsule().fill(Color.white.opacity(index == position ? 1 : 0.35))
                            .frame(width: index == position ? 34 : 10, height: 10)
                    }
                }
                .padding(.bottom, 14)
                .accessibilityElement()
                .accessibilityLabel("Game \(position + 1) of \(count)")
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: game.id)
        .focusSection()
    }
}

/// The full-width matchup at the top of an event.
struct TVSportsScoreboard<Actions: View>: View {
    let game: KyroSportsGame
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 26) {
            TVSportsMatchup(game: game)
            HStack(spacing: 24) { actions }
        }
        .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        .padding(.top, 24)
        .padding(.bottom, 34)
        // The colors continue under the menu bar to the top of the screen.
        .background(alignment: .bottom) {
            TVSportsTeamGradient(game: game)
                .overlay { LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .center) }
                .padding(.top, -TVTopMenuLayout.contentTopInset)
        }
    }
}
#endif
