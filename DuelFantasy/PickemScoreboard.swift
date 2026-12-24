import SwiftUI

/// A market-only pick (total, spread or prop) belongs to its game in every filter.
struct PickemBoard {
    let games: [Match]
    let pickedIDs: Set<String>

    init(matches: [Match], pickIDs: Dictionary<String, String>.Keys) {
        let picked = Set(pickIDs.compactMap { $0.split(separator: "|", maxSplits: 1).first.map(String.init) })
        self.pickedIDs = picked
        games = matches.filter {
            !isDerivedPickemMatchID($0.id) && (picked.contains($0.id) || (!$0.isLive && !$0.isFinal))
        }
    }

    func games(for filter: String?) -> [Match] {
        switch filter {
        case nil: games
        case "Live": games.filter(\.isLive)
        case "Final": games.filter(\.isFinal)
        case "My picks": games.filter { pickedIDs.contains($0.id) }
        default: games.filter { $0.league == filter }
        }
    }
}

struct DuelPickemHero: View {
    let name: String
    let rr: Int?
    let record: String
    let winRate: String
    let streak: String
    let breakdown: [(String, Int)]
    @State private var expanded = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(spacing: 12) {
            Button {
                Haptics.light()
                expanded.toggle()
            } label: {
                let layout = textSize >= .xxLarge
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                    : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    HStack(spacing: 9) {
                        Image(systemName: "trophy.fill").font(.subheadline)
                            .foregroundStyle(DuelStyle.ink).frame(width: 31, height: 31)
                            .background(DuelStyle.lime, in: RoundedRectangle(cornerRadius: 9))
                        Text(name.isEmpty ? "Pick’em" : name)
                            .font(.headline.weight(.heavy)).lineLimit(2).minimumScaleFactor(0.85)
                    }
                    if textSize < .xxLarge { Spacer(minLength: 0) }
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(rr?.formatted() ?? "—").font(.duelScore(.title)).foregroundStyle(DuelStyle.lime)
                        Text("RR").font(.caption.weight(.black))
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.black))
                    }.fixedSize(horizontal: true, vertical: false)
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded ? "Hide RR breakdown" : "Show RR breakdown by game mode")
            if expanded {
                ForEach(breakdown, id: \.0) { label, delta in
                    HStack {
                        Text(label)
                        Spacer()
                        Text(ProfileResultStyle.signed(delta)).monospacedDigit()
                            .foregroundStyle(delta < 0 ? Color.pink.mix(with: .white, by: 0.55) : DuelStyle.lime)
                    }.font(.subheadline.bold())
                }
            }
            Rectangle().fill(.white.opacity(0.18)).frame(height: 1)
            let metrics = textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(spacing: 8))
            metrics {
                metric("Record", record)
                metric("Win rate", winRate)
                metric("Streak", streak)
            }
        }
        .foregroundStyle(.white).padding(.horizontal, 18).padding(.vertical, 14)
        .background(DuelHeroBackground()).clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased()).font(.caption2.weight(.bold)).tracking(0.7).foregroundStyle(.white.opacity(0.78))
                .lineLimit(1).minimumScaleFactor(0.75)
            Text(value).font(.duelScore(.title3)).lineLimit(1).minimumScaleFactor(0.65)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct PickemScoreboard: View {
    let match: Match
    let pickedTeam: String?
    var awayStarter: String? = nil
    var homeStarter: String? = nil

    @Environment(\.dynamicTypeSize) private var textSize

    private var status: String {
        if match.isLive {
            let detail = match.statusDetail.trimmingCharacters(in: .whitespaces)
            return ["IN", "LIVE", ""].contains(detail.uppercased()) ? "LIVE" : "LIVE  ·  \(detail)"
        }
        if match.isFinal { return "FINAL" }
        if match.state != "pre", !match.statusDetail.isEmpty { return match.statusDetail }
        let time = match.startsAt.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(match.startsAt) { return "Today  ·  \(time)" }
        if Calendar.current.isDateInTomorrow(match.startsAt) { return "Tomorrow  ·  \(time)" }
        return match.startsAt.formatted(.dateTime.weekday(.abbreviated).month().day().hour().minute())
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                DuelSportIcon(sport: match.league)
                Text(displaySportLabel(match.league)).fontWeight(.black)
                Spacer(minLength: 3)
                if match.isLive { Circle().fill(DuelStyle.live).frame(width: 7, height: 7) }
                Text(status).monospacedDigit().multilineTextAlignment(.trailing)
                    .foregroundStyle(match.isLive ? DuelStyle.live : .secondary)
                if match.isLocked && !match.isLive && !match.isFinal {
                    Image(systemName: "lock.fill").accessibilityLabel("Locked")
                }
            }.font(.caption.weight(.bold))
            side(match.awayTeam, identity: match.awayIdentity, record: match.awayRecord,
                 score: match.awayScore, opponent: match.homeScore, starter: awayStarter, home: false)
            side(match.homeTeam, identity: match.homeIdentity, record: match.homeRecord,
                 score: match.homeScore, opponent: match.awayScore, starter: homeStarter, home: true)
        }
        .accessibilityElement(children: .contain)
    }

    private func side(_ name: String, identity: PickemTeamIdentity?, record: String?,
                      score: Int?, opponent: Int?, starter: String?, home: Bool) -> some View {
        let winner = match.isFinal && score.map { value in opponent.map { value > $0 } ?? false } == true
        let teamSport = !["ATP", "WTA", "UFC", "MMA"].contains(match.league)
        let info = [teamSport ? (home ? "Home" : "Away") : nil, record, starter].compactMap { $0 }.filter { !$0.isEmpty }
        return HStack(spacing: 10) {
            PickemTeamBadge(name: name, identity: identity, home: home)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.headline.weight(.heavy)).fontWidth(.condensed)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
                if !info.isEmpty {
                    Text(info.joined(separator: "  ·  ")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if pickedTeam == name && textSize < .xxLarge {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(DuelStyle.purple).accessibilityLabel("Your pick")
            }
            if match.isLive || match.isFinal {
                HStack(spacing: 5) {
                    if winner {
                        Image(systemName: "arrowtriangle.right.fill").font(.caption2).foregroundStyle(DuelStyle.gain)
                            .accessibilityLabel("Winner")
                    }
                    Text(score.map(String.init) ?? "—").font(.duelScore(.title))
                        .foregroundStyle(winner ? DuelStyle.gain : .primary)
                        .contentTransition(.numericText())
                }.fixedSize()
            }
        }.accessibilityElement(children: .combine)
    }
}

private struct PickemTeamBadge: View {
    let name: String
    let identity: PickemTeamIdentity?
    let home: Bool

    private var tint: Color {
        if let hex = identity?.color, hex.count == 6, let rgb = Int(hex, radix: 16) {
            return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
        }
        return home ? DuelStyle.violet : .indigo
    }

    var body: some View {
        let initials = name.split(separator: " ").prefix(2).compactMap(\.first)
        let label = identity?.abbreviation ?? String(initials).uppercased()
        ZStack {
            RoundedRectangle(cornerRadius: 11).fill(tint.opacity(0.14))
            AsyncImage(url: identity?.logo.flatMap { URL(string: $0) }) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit().padding(3)
                        .background(.white.opacity(0.94), in: RoundedRectangle(cornerRadius: 10))
                } else {
                    Text(label).lineLimit(1).minimumScaleFactor(0.55)
                        .font(.system(size: 14, weight: .black).width(.condensed)).padding(3)
                }
            }
        }
        .frame(width: 40, height: 40)
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(tint.opacity(0.28)))
        .accessibilityHidden(true)
    }
}

/// Keep an accepted price readable even when the game locks mid-gesture.
private struct PickemButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.76 : 1)
    }
}

struct PickemSelection: View {
    let title: String
    let option: PickOption
    let selected: Bool
    let locked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                HStack(spacing: 3) {
                    if selected {
                        Image(systemName: locked ? "lock.fill" : "checkmark")
                            .font(.caption2.weight(.black)).accessibilityHidden(true)
                    }
                    Text(title).font(.subheadline.weight(.bold)).fontWidth(.condensed)
                        .multilineTextAlignment(.center).minimumScaleFactor(0.88)
                }
                Text("+\(option.gainRR) / −\(option.lossRR)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(selected ? .white.opacity(0.9) : .secondary)
            }
            .foregroundStyle(selected ? Color.white : .primary)
            .padding(.horizontal, 4).padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(selected ? DuelStyle.logoPurple : Color.chip, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? .clear : DuelStyle.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(PickemButtonStyle())
        .disabled(locked)
        .accessibilityLabel("\(title), gain \(option.gainRR) RR or lose \(option.lossRR) RR")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct PickemMarketRow: View {
    let game: Match
    let market: Match
    let label: String
    let selection: String?
    let resolved: Bool
    let action: (PickOption) -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    /// Only shorten a team when it is unambiguous. The button action always
    /// gets the provider's original option, including the user's accepted line.
    static func title(_ raw: String, game: Match) -> String {
        if raw.hasPrefix("Over ") { return "More " + raw.dropFirst(5) }
        if raw.hasPrefix("Under ") { return "Less " + raw.dropFirst(6) }
        if game.awayIdentity?.abbreviation != game.homeIdentity?.abbreviation {
            for (name, identity) in [(game.awayTeam, game.awayIdentity), (game.homeTeam, game.homeIdentity)] {
                if !name.isEmpty, let code = identity?.abbreviation, !code.isEmpty,
                   raw == name || raw.hasPrefix(name + " ") {
                    return code + raw.dropFirst(name.count)
                }
            }
        }
        return raw
    }

    var body: some View {
        let stacked = textSize.isAccessibilitySize || market.options.count > 2
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5)) : AnyLayout(HStackLayout(spacing: 6))
        layout {
            Text(label).font(.caption2.weight(.heavy)).fontWidth(.condensed)
                .foregroundStyle(.secondary)
                .frame(width: stacked ? nil : 49, alignment: .leading)
                .accessibilityLabel(PickemTeamTotalMarket.displayName(for: market) ?? label)
            let choices = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
            choices {
                ForEach(market.options) { option in
                    PickemSelection(title: Self.title(option.team, game: game), option: option,
                                    selected: selection == option.team, locked: market.isLocked || resolved) {
                        action(option)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Show only the prices the user actually accepted once a game locks.
struct PickemReceipt: View {
    let market: String
    let pick: String
    let price: PickOption?
    let settled: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            VStack(alignment: .leading, spacing: 3) {
                Label(settled ? "Settled · \(market)" : market, systemImage: settled ? "checkmark.circle.fill" : "lock.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(pick).font(.subheadline.bold()).foregroundStyle(DuelStyle.purple)
            }
            if textSize < .xxLarge { Spacer(minLength: 0) }
            if let price, !settled {
                Text("+\(price.gainRR) / −\(price.lossRR) RR")
                    .font(.caption.weight(.bold).monospacedDigit()).fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4).accessibilityElement(children: .combine)
    }
}
