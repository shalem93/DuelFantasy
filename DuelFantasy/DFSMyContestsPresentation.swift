import SwiftUI

/// Display the existing history totals together, without inventing a trend.
struct DFSContestRecordCard: View {
    let played: Int
    let netRR: Int
    let bestRank: Int
    let averagePoints: Double
    var sport = "All"
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Your public record").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 7) { netValue; netLabel }
                        VStack(alignment: .leading, spacing: 3) { netValue; netLabel }
                    }
                }
                Spacer(minLength: 8)
                Text(sport == "All" ? "All sports" : displaySportLabel(sport))
                    .font(.caption2.weight(.bold)).foregroundStyle(DuelStyle.purple)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(DuelStyle.purple.opacity(0.08), in: Capsule())
                    .fixedSize(horizontal: false, vertical: true)
            }
            Rectangle().fill(DuelStyle.border).frame(height: 1)
            let layout = textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            layout {
                metric(value: played.formatted(), label: "Played", icon: "square.stack.3d.up")
                metric(value: bestRank > 0 ? "#\(bestRank.formatted())" : "—", label: "Best finish", icon: "trophy")
                metric(value: String(format: "%.1f", averagePoints), label: "Avg FPTS", icon: "chart.bar.xaxis")
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(DuelStyle.border))
        .accessibilityElement(children: .combine)
    }

    private var netValue: some View {
        Text(ProfileResultStyle.signed(netRR))
            .font(.largeTitle.weight(.heavy).monospacedDigit())
            .foregroundStyle(ProfileResultStyle.color(netRR))
    }
    private var netLabel: some View { Text("Net RR").font(.caption).foregroundStyle(.secondary) }

    private func metric(value: String, label: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value).font(.headline.weight(.bold).monospacedDigit()).foregroundStyle(.primary)
            Label(label, systemImage: icon).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct DFSHistorySportFilters: View {
    let sports: [String]
    @Binding var selection: String
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(sports, id: \.self) { sport in
                    Button {
                        Haptics.light()
                        withAnimation(.easeInOut(duration: 0.15)) { selection = sport }
                    } label: {
                        Text(displaySportLabel(sport)).font(.caption.weight(.bold))
                            .padding(.horizontal, 14).frame(minHeight: 44)
                            .foregroundStyle(selection == sport ? DuelStyle.lime : .secondary)
                            .background(selection == sport ? DuelStyle.ink : Color.card, in: Capsule())
                            .overlay(Capsule().strokeBorder(selection == sport ? .clear : DuelStyle.border))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == sport ? .isSelected : [])
                }
            }
        }
        .accessibilityLabel("Filter finished contests by sport")
    }
}

/// Both public and private history use the same score/rank hierarchy.
struct DFSContestHistoryCard: View {
    let title: String
    let sport: String
    let rank: Int?
    let totalEntries: Int
    let points: Double?
    let dateLabel: String
    var lineupNumber: Int? = nil
    var rrChange: Int? = nil
    var isPrivate = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            if !textSize.isAccessibilitySize {
                Image(systemName: ProfileResultStyle.icon(sport))
                    .font(.system(size: 18, weight: .semibold)).foregroundStyle(DuelStyle.purple)
                    .frame(width: 38, height: 42)
                    .background(DuelStyle.purple.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top) { identity; Spacer(minLength: 8); resultChange }
                    VStack(alignment: .leading, spacing: 7) { identity; resultChange }
                }
                Text(title).font(.subheadline.weight(.bold)).foregroundStyle(.primary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { placement; if let points { Text("·").font(.caption).foregroundStyle(.tertiary); score(points) } }
                    VStack(alignment: .leading, spacing: 4) { placement; if let points { score(points) } }
                }
                if textSize.isAccessibilitySize, !dateLabel.isEmpty {
                    Text(dateLabel).font(.caption2).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                .foregroundStyle(.tertiary).padding(.top, 28)
                .accessibilityHidden(true)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(DuelStyle.border))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var identity: some View {
        let label = Text([displaySportLabel(sport), isPrivate ? "Private" : nil,
                          lineupNumber.map { "Lineup \($0)" }].compactMap { $0 }.joined(separator: " · "))
            .font(.caption2.weight(.bold)).foregroundStyle(DuelStyle.purple)
        if !textSize.isAccessibilitySize, !dateLabel.isEmpty {
            (label + Text(" · \(dateLabel)").font(.caption2).foregroundStyle(.secondary))
                .fixedSize(horizontal: false, vertical: true)
        } else {
            label.fixedSize(horizontal: false, vertical: true)
        }
    }
    @ViewBuilder private var resultChange: some View {
        if let rrChange {
            Text("\(ProfileResultStyle.signed(rrChange)) RR")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(ProfileResultStyle.color(rrChange))
                .fixedSize(horizontal: true, vertical: false)
        }
    }
    private var placement: some View {
        Text(rank.map { "#\($0.formatted())" } ?? "—")
            .font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(DuelStyle.purple)
        + Text(totalEntries > 0 ? " of \(totalEntries.formatted())" : "")
            .font(.caption).foregroundStyle(.secondary)
    }
    private func score(_ points: Double) -> some View {
        Text("\(String(format: "%.1f", points)) FPTS").font(.caption).foregroundStyle(.secondary)
    }
}

struct DFSUpcomingContestSummary: View {
    let title: String
    let sport: String
    let format: String
    let lineupNumber: Int
    let lockTime: Date?
    let entryCount: Int
    var players: [DFSContestPlayerPreview] = []
    let edit: () -> Void
    let withdraw: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    private var lockLabel: String {
        guard let lockTime else { return "Locks soon" }
        let time = lockTime.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(lockTime) { return "Locks \(time)" }
        if Calendar.current.isDateInTomorrow(lockTime) { return "Tomorrow · \(time)" }
        return lockTime.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Upcoming", systemImage: "clock")
                        .font(.caption2.weight(.bold)).foregroundStyle(DuelStyle.purple)
                    Text(title).font(.headline.weight(.bold)).foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(action: withdraw) {
                    Label("Withdraw", systemImage: "minus.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary).frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Withdraw lineup \(lineupNumber) from \(title)")
            }
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("\(sport) · \(format) · Lineup \(lineupNumber)")
                    Spacer(minLength: 5)
                    Text("\(entryCount.formatted()) entries")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(sport) · \(format) · Lineup \(lineupNumber)")
                    Text("\(entryCount.formatted()) entries")
                }
            }
            .font(.caption2).foregroundStyle(.secondary)
            let actionsLayout = textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 10))
            actionsLayout {
                Label(lockLabel, systemImage: "clock.arrow.circlepath")
                    .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: edit) {
                    Label("Edit", systemImage: "pencil")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 14).frame(minHeight: 44)
                        .foregroundStyle(DuelStyle.purple)
                        .background(DuelStyle.purple.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit lineup \(lineupNumber) for \(title)")
            }
            if !players.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(players) { player in
                            VStack(spacing: 4) {
                                portrait(player)
                                    .overlay(alignment: .topTrailing) {
                                        if player.isMVP {
                                            Image(systemName: "crown.fill").font(.system(size: 7, weight: .bold))
                                                .foregroundStyle(.black).padding(3).background(DuelStyle.lime, in: Circle())
                                                .offset(x: 5, y: -3)
                                        }
                                    }
                                Text(DFSLobbyView.chipSurname(player.name))
                                    .font(textSize.isAccessibilitySize ? .caption2 : .system(size: 9, weight: .medium))
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(width: textSize.isAccessibilitySize ? 80 : 44)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(player.name), \(player.isMVP ? "MVP" : player.position)")
                        }
                    }.padding(.vertical, 4)
                }
                .accessibilityLabel("Your saved lineup")
            }
        }
    }
    @ViewBuilder private func portrait(_ player: DFSContestPlayerPreview) -> some View {
        if player.id.hasPrefix("nascar-") {
            // The shared athlete feed has no NASCAR portraits. Use an honest
            // driver monogram instead of presenting a basketball/football jersey.
            DuelAvatar(name: DFSLobbyView.chipSurname(player.name), size: 30)
        } else {
            PlayerPortrait(playerID: player.id, name: player.name, team: player.team, position: player.position, size: 30)
        }
    }

}
