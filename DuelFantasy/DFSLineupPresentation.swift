import SwiftUI

/// A recognizable player first; salary/score stays readable beneath the portrait.
struct DFSLineupPlayerTile: View {
    let playerID: String
    let name: String
    let team: String
    let position: String
    let value: String
    var isMVP = false
    var compact = false
    var portraitPosition: String? = nil

    var body: some View {
        VStack(spacing: compact ? 3 : 5) {
            PlayerPortrait(playerID: playerID, name: name, team: team, position: portraitPosition ?? position, size: compact ? 34 : 42)
                .overlay(alignment: compact ? .topLeading : .topTrailing) {
                    if isMVP {
                        Image(systemName: "crown.fill")
                            .font(.system(size: 9, weight: .bold)).foregroundStyle(.black)
                            .padding(4).background(DuelStyle.lime, in: Circle()).offset(x: compact ? -5 : 5, y: -3)
                    }
                }
            Text(DFSLobbyView.chipSurname(name))
                .font(.caption2.weight(.bold)).lineLimit(1)
            Text(isMVP ? "MVP · 1.5×" : [position, team].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 9, weight: .semibold)).foregroundStyle(isMVP ? DuelStyle.purple : .secondary)
                .lineLimit(1)
            Text(value).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: compact ? 80 : 76).padding(.vertical, compact ? 8 : 10)
        .background(isMVP ? DuelStyle.purple.opacity(0.09) : Color.chip.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(isMVP ? DuelStyle.purple.opacity(0.3) : .clear))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(isMVP ? "MVP, one point five times" : position), \(team), \(value)")
    }
}

struct DFSScoreMetric: View {
    let title: String
    let value: String
    let detail: String
    var color: Color = .white

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased()).font(.caption2.weight(.bold)).tracking(1).foregroundStyle(.white.opacity(0.65))
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(value).font(.title2.weight(.heavy).monospacedDigit()).foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.65)
            Text(detail).font(.caption2).foregroundStyle(.white.opacity(0.65)).lineLimit(2)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
