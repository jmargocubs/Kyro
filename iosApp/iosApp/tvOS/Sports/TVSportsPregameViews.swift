#if os(tvOS)
import SwiftUI

/// Two teams' figures side by side, one readable row per label.
struct TVSportsComparisonTable: View {
    let left: String
    let right: String
    let rows: [TVSportsComparison.Row]

    var body: some View {
        VStack(spacing: 4) {
            line(left, "", right).foregroundStyle(KyroTheme.textSecondary).accessibilityHidden(true)
            ForEach(rows) { row in
                line(row.left, row.label, row.right)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(row.label), \(left) \(row.left), \(right) \(row.right)")
                    .tvReadableRowFocus()
            }
        }
        .frame(maxWidth: 1300)
        .frame(maxWidth: .infinity)
    }

    private func line(_ leading: String, _ label: String, _ trailing: String) -> some View {
        HStack(spacing: 20) {
            Text(leading).monospacedDigit().frame(width: 300, alignment: .leading)
            Text(label).foregroundStyle(KyroTheme.textSecondary).frame(maxWidth: .infinity)
            Text(trailing).monospacedDigit().frame(width: 300, alignment: .trailing)
        }
        .font(.system(size: 27, weight: .semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

/// What ESPN publishes before the start: records, recent results, the season series and injuries.
struct TVSportsPregameOverview: View {
    let context: KyroSportsPregameContext
    let game: KyroSportsGame

    private var teams: [KyroSportsPregameContext.Team] { [context.away, context.home].compactMap(\.self) }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if let away = context.away, let home = context.home, !away.records.isEmpty || !home.records.isEmpty {
                TVSportsComparisonTable(
                    left: away.abbreviation, right: home.abbreviation,
                    rows: TVSportsComparison.rows(away.records.map { .init(label: $0.label, value: $0.value) },
                                                  home.records.map { .init(label: $0.label, value: $0.value) }))
            }
            ForEach(context.series) { series in
                if let summary = series.summary {
                    Text("\(series.title): \(summary)").font(.system(size: 27, weight: .semibold)).tvReadableRowFocus()
                }
            }
            if teams.contains(where: { !$0.recent.isEmpty }) {
                columns("Recent games") { team in
                    team.recent.prefix(5).map { recent in
                        let result = [recent.outcome?.rawValue, recent.scoreLine].compactMap(\.self).joined(separator: " ")
                        return (recent.id, "\(recent.isHome ? "vs" : "at") \(recent.opponent)", result)
                    }
                }
            }
            if teams.contains(where: { !$0.injuries.isEmpty }) {
                columns("Injuries") { team in
                    team.injuries.prefix(6).map { injury in
                        (injury.id, [injury.name, injury.position].compactMap(\.self).joined(separator: ", "), injury.status)
                    }
                }
            }
        }
    }

    private func columns(_ title: String,
                         lines: @escaping (KyroSportsPregameContext.Team) -> [(id: String, name: String, value: String)]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 31, weight: .bold))
            HStack(alignment: .top, spacing: 40) {
                ForEach(teams, id: \.providerTeamID) { team in
                    TVSportsTeamColumn(title: team.abbreviation, lines: lines(team))
                }
            }
        }
    }
}

struct TVSportsLeaderList: View {
    let team: KyroSportsPregameContext.Team

    var body: some View {
        TVSportsTeamColumn(title: team.abbreviation,
                           lines: team.leaders.map { ($0.id, "\($0.athlete) · \($0.category)", $0.value) })
    }
}

/// One team's lines in a two-column section. The column is one readable block for the remote.
private struct TVSportsTeamColumn: View {
    let title: String
    let lines: [(id: String, name: String, value: String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 25, weight: .semibold)).foregroundStyle(KyroTheme.textSecondary)
            if lines.isEmpty { Text("None listed").foregroundStyle(KyroTheme.textSecondary) }
            ForEach(lines, id: \.id) { line in
                HStack(spacing: 16) {
                    Text(line.name).lineLimit(1)
                    Spacer(minLength: 12)
                    Text(line.value).monospacedDigit().lineLimit(1)
                }
            }
        }
        .font(.system(size: 26, weight: .medium))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .tvReadableRowFocus()
    }
}
#endif
