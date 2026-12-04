#if os(tvOS)
import SwiftUI

/// The featured event on the Sports page: teams and score on the left, team colors and logos on
/// the right. No photograph is used because the providers supply none.
struct TVSportsHero<Actions: View>: View {
    let game: KyroSportsGame
    let isPlaying: Bool
    @ViewBuilder let actions: Actions

    var body: some View {
        let colors = TVTeamColor.pair(away: game.away.team, home: game.home.team)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                TVSportsStatusLine(game: game)
                team(game.away)
                team(game.home)
                HStack(spacing: 24) { actions }.padding(.top, 14)
            }
            .frame(width: 720, alignment: .leading)
            Spacer(minLength: 40)
            HStack(spacing: 70) {
                TVSportsTeamLogo(team: game.away.team, size: 230)
                TVSportsTeamLogo(team: game.home.team, size: 230)
            }
            .padding(.trailing, 40)
        }
        .padding(44)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                Color.siloSurface
                HStack(spacing: 0) { colors.away; colors.home }
                    .padding(.leading, 700)
                LinearGradient(stops: [.init(color: Color.siloSurface, location: 0.38), .init(color: .clear, location: 0.78)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .overlay(alignment: .topTrailing) { if isPlaying { TVKyroPlayingBadge().padding(24) } }
        .focusSection()
    }

    private func team(_ side: KyroGameTeam) -> some View {
        HStack(spacing: 24) {
            TVSportsTeamLogo(team: side.team, size: 68)
            Text(side.team.shortName).font(.system(size: 48, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
            Spacer(minLength: 20)
            if game.hasScore, let score = side.score {
                Text("\(score)").font(.system(size: 66, weight: .bold).monospacedDigit())
            }
        }
        .foregroundStyle(Color.siloOnSurface)
        .accessibilityElement(children: .combine)
    }
}

/// A red dot and the clock for live events; the start time or result otherwise.
struct TVSportsStatusLine: View {
    let game: KyroSportsGame

    var body: some View {
        HStack(spacing: 12) {
            if game.status.isLive {
                Circle().fill(KyroTheme.live).frame(width: 13, height: 13)
                Text("Live").fontWeight(.bold)
            }
            Text(TVSportsFormat.statusText(game)).foregroundStyle(.white.opacity(0.85))
            if let broadcast = game.broadcast, !broadcast.isEmpty {
                Text(broadcast).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
            }
        }
        .font(.system(size: 27, weight: .medium))
        .foregroundStyle(.white)
    }
}

/// The full-width team-color scoreboard at the top of an event.
struct TVSportsScoreboard<Actions: View>: View {
    let game: KyroSportsGame
    @ViewBuilder let actions: Actions

    private static var height: CGFloat { 390 }

    var body: some View {
        let colors = TVTeamColor.pair(away: game.away.team, home: game.home.team)
        ZStack {
            HStack(spacing: 0) {
                side(game.away, isAway: true)
                side(game.home, isAway: false)
            }
            VStack {
                Spacer()
                HStack(alignment: .center, spacing: 24) {
                    actions
                    Spacer(minLength: 20)
                    TVSportsStatusLine(game: game)
                }
            }
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
            .padding(.bottom, 34)
        }
        .frame(height: Self.height)
        // The colors continue under the menu bar to the top of the screen.
        .background(alignment: .bottom) {
            HStack(spacing: 0) { colors.away; colors.home }
                .frame(height: Self.height + TVTopMenuLayout.contentTopInset)
                .overlay {
                    LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .center)
                }
        }
    }

    private func side(_ side: KyroGameTeam, isAway: Bool) -> some View {
        HStack(alignment: .top, spacing: 26) {
            if isAway {
                TVSportsTeamLogo(team: side.team, size: 100)
                name(side, alignment: .leading)
                Spacer(minLength: 0)
                score(side)
            } else {
                score(side)
                Spacer(minLength: 0)
                name(side, alignment: .trailing)
                TVSportsTeamLogo(team: side.team, size: 100)
            }
        }
        .padding(.top, 40)
        .padding(isAway ? .leading : .trailing, TVScreenLayout.pageHorizontalInset)
        .padding(isAway ? .trailing : .leading, 70)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
    }

    private func name(_ side: KyroGameTeam, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 4) {
            Text(side.team.shortName).font(.system(size: 46, weight: .bold)).lineLimit(2).minimumScaleFactor(0.6)
            if let record = side.displayRecord {
                Text(record).font(.system(size: 27)).opacity(0.85)
            }
        }
        .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
    }

    @ViewBuilder
    private func score(_ side: KyroGameTeam) -> some View {
        if game.hasScore, let score = side.score {
            Text("\(score)")
                .font(.system(size: 210, weight: .bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, -34)
        }
    }
}
#endif
