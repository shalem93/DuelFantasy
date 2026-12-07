import SwiftUI

enum ProfilePage: String, CaseIterable {
    case overview = "Overview", history = "History", rankings = "Rankings"
    var icon: String {
        switch self {
        case .overview: "person.crop.rectangle"
        case .history: "clock.arrow.circlepath"
        case .rankings: "chart.bar.xaxis"
        }
    }
}

enum ProfileHistoryCategory: String, CaseIterable {
    case all = "All", pickem = "Pick'em", dfs = "DFS", fantasy = "Fantasy"
}

struct ProfilePageTabs: View {
    @Binding var selection: ProfilePage
    var pages: [ProfilePage] = ProfilePage.allCases
    @Environment(\.dynamicTypeSize) private var textSize
    var body: some View {
        HStack(spacing: 4) {
            ForEach(pages, id: \.self) { page in
                Button { Haptics.light(); selection = page } label: {
                    VStack(spacing: 8) {
                        HStack(spacing: 6) {
                            if !textSize.isAccessibilitySize { Image(systemName: page.icon) }
                            Text(page.rawValue).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        Capsule().fill(selection == page ? DuelStyle.purple : .clear).frame(height: 3)
                    }
                    .foregroundStyle(selection == page ? DuelStyle.purple : .secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == page ? .isSelected : [])
                .accessibilityIdentifier("profile-page-\(page.rawValue.lowercased())")
            }
        }
        .padding(.top, 6)
        .background(DuelStyle.page)
    }
}

struct ProfileSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(16)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(DuelStyle.border, lineWidth: 1))
    }
}
extension View {
    func profileSurface() -> some View { modifier(ProfileSurface()) }
}

struct ProfileSectionTitle: View {
    let title: String
    let icon: String
    var subtitle: String? = nil
    var count: Int? = nil
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 14, weight: .bold))
                .foregroundStyle(DuelStyle.purple)
                .frame(width: 34, height: 34)
                .background(DuelStyle.purple.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline.weight(.bold))
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            if let count {
                Text(count.formatted()).font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(.secondary).padding(.horizontal, 9).padding(.vertical, 5)
                    .background(DuelStyle.page, in: Capsule())
            }
        }
    }
}

enum ProfileResultStyle {
    static let positive = Color(light: Color(red: 0.10, green: 0.43, blue: 0.29), dark: Color(red: 0.47, green: 0.88, blue: 0.65))
    static let negative = Color(light: Color(red: 0.76, green: 0.22, blue: 0.27), dark: Color(red: 1, green: 0.53, blue: 0.57))
    static func color(_ change: Int) -> Color { change > 0 ? positive : change < 0 ? negative : .secondary }
    static func signed(_ value: Int) -> String { (value > 0 ? "+" : "") + value.formatted() }
    static func sport(_ tournamentID: String?) -> String {
        guard let prefix = tournamentID?.components(separatedBy: "-").first?.uppercased() else { return "DFS" }
        return prefix == "CFB" ? "NCAAF" : prefix
    }
    static func icon(_ sport: String) -> String {
        switch sport.uppercased() {
        case "NBA", "WNBA", "NCAAM", "NCAAB": "basketball.fill"
        case "NFL", "CFB", "NCAAF": "american.football.fill"
        case "MLB": "baseball.fill"
        case "NHL": "hockey.puck.fill"
        case "PGA": "figure.golf"
        case "EPL", "UCL", "WC": "soccerball"
        case "UFC": "figure.boxing"
        case "NASCAR": "flag.checkered"
        default: "trophy.fill"
        }
    }
}

struct ProfileRRChange: View {
    let value: Int
    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(ProfileResultStyle.signed(value)).font(.headline.weight(.bold).monospacedDigit())
                .foregroundStyle(ProfileResultStyle.color(value))
            Text("RR").font(.system(.caption2, design: .rounded, weight: .bold)).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value > 0 ? "Plus " : "")\(value) RR")
    }
}

struct ProfileContestHistoryRow: View {
    let title: String
    let category: String
    let rank: Int
    let total: Int
    let points: Double
    var date: Date? = nil
    var rrChange: Int? = nil
    var detail: String? = nil
    var status: String = "Final"
    var isActive: Bool = false
    var showsChevron = false
    var showsPoints = true
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: ProfileResultStyle.icon(category))
                .font(.system(size: 18, weight: .semibold)).foregroundStyle(DuelStyle.purple)
                .frame(width: 40, height: 44)
                .background(DuelStyle.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 13))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(category.uppercased()).foregroundStyle(DuelStyle.purple)
                    Text("· \(status)").foregroundStyle(isActive ? ProfileResultStyle.positive : .secondary)
                }.font(.caption2.weight(.bold))
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { placement; if showsPoints { Text("·").foregroundStyle(.tertiary); score } }
                    VStack(alignment: .leading, spacing: 3) { placement; if showsPoints { score } }
                }
                if let date {
                    Text(date.formatted(.dateTime.month(.abbreviated).day().year()))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 6) {
                if let rrChange { ProfileRRChange(value: rrChange) }
                if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
            }.frame(minWidth: 42, alignment: .trailing)
            if showsChevron {
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary).padding(.top, 28)
            }
        }
        .padding(.vertical, 12).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
    private var placement: some View {
        Text(total > 0 ? "#\(rank.formatted()) of \(total.formatted())" : "#\(rank.formatted())")
            .font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(DuelStyle.purple)
    }
    private var score: some View {
        Text(points.formatted(.number.precision(.fractionLength(1))) + " pts")
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
}

enum ProfilePickStatus {
    case active, live, upcoming, won, lost, settled
    var label: String {
        switch self { case .active: "Active"; case .live: "Live"; case .upcoming: "Upcoming"; case .won: "Won"; case .lost: "Lost"; case .settled: "Settled" }
    }
    var color: Color {
        switch self { case .active: .orange; case .live: .red; case .upcoming: DuelStyle.purple; case .won: ProfileResultStyle.positive; case .lost: ProfileResultStyle.negative; case .settled: .secondary }
    }
    var icon: String {
        switch self { case .active: "clock"; case .live: "dot.radiowaves.left.and.right"; case .upcoming: "clock"; case .won: "checkmark"; case .lost: "xmark"; case .settled: "minus" }
    }

    func scoreLabel(_ score: PickemFinalScore, matchID: String?) -> String? {
        guard let matchID, !isDerivedPickemMatchID(matchID) else { return nil }
        switch self {
        case .won: return "W \(score.highScoreFirst)"
        case .lost: return "L \(score.highScoreFirst)"
        default: return nil
        }
    }
}

struct ProfilePickHistoryRow: View {
    let title: String
    let pick: String
    var date: String = ""
    let status: ProfilePickStatus
    var rrChange: Int? = nil
    var rrDetail: String = ""
    var category: String? = nil
    var finalScoreMatchID: String? = nil
    var finalScores: PickemFinalScores = .shared
    var dateStyle: Date.FormatStyle = .dateTime.month(.abbreviated).day()
    @State private var loadedScore: PickemFinalScore?
    @Environment(\.dynamicTypeSize) private var textSize
    var body: some View {
        let event = finalScoreMatchID.flatMap { PickemScoreEvent(matchID: $0) }
        let score = loadedScore.flatMap { $0.event == event ? $0 : nil }
        let result = score.flatMap { status.scoreLabel($0, matchID: finalScoreMatchID) }
        let resultDate = score?.startsAt?.formatted(dateStyle) ?? date
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: status.icon).font(.caption.weight(.bold)).foregroundStyle(status.color)
                .frame(width: 28, height: 28).background(status.color.opacity(0.10), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(textSize.isAccessibilitySize ? nil : 2).fixedSize(horizontal: false, vertical: true)
                if let score, result == nil {
                    Text(score.label)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                (Text("Picked ").foregroundStyle(.secondary) + Text(pick).foregroundStyle(DuelStyle.purple).bold())
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) { statusLabel(result: result, date: resultDate); if !rrDetail.isEmpty { Text("·"); Text(rrDetail + " RR") } }
                    VStack(alignment: .leading, spacing: 3) { statusLabel(result: result, date: resultDate); if !rrDetail.isEmpty { Text(rrDetail + " RR") } }
                }.font(.caption2).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let rrChange { ProfileRRChange(value: rrChange) }
        }
        .padding(.vertical, 10).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .task(id: event) {
            guard let event else { return }
            let score = await finalScores.score(for: event)
            if !Task.isCancelled { loadedScore = score }
        }
    }
    private func statusLabel(result: String?, date: String) -> some View {
        HStack(spacing: 5) {
            if let category { Text(category).fontWeight(.semibold); Text("·") }
            Text(result ?? status.label)
                .fontWeight(result == nil ? .regular : .semibold)
                .foregroundStyle(status.color)
            if !date.isEmpty { Text("· " + date) }
        }
    }
}

struct ProfileStandingRow: View {
    let rank: Int
    let profile: LeaderboardProfile
    var isMe = false
    var showsRecord = true
    var scoreIsChange = false
    @Environment(\.dynamicTypeSize) private var textSize
    var body: some View {
        HStack(spacing: 10) {
            Text(rank.formatted()).font(.caption.weight(.heavy).monospacedDigit())
                .foregroundStyle(rank <= 3 ? medalColor : .secondary)
                .frame(width: 26, height: 28)
                .background(rank <= 3 ? medalColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9))
            DuelAvatar(name: profile.username, size: 36, url: profile.avatarUrl.flatMap(URL.init(string:)))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(profile.username).font(.subheadline.weight(isMe ? .bold : .semibold))
                        .foregroundStyle(isMe ? DuelStyle.purple : .primary)
                        .lineLimit(textSize.isAccessibilitySize ? 2 : 1).fixedSize(horizontal: false, vertical: true)
                    if isMe { Text("YOU").font(.system(size: 8, weight: .heavy)).foregroundStyle(DuelStyle.purple) }
                }
                if showsRecord {
                    Text("\(profile.wins.formatted())–\(profile.losses.formatted()) W–L")
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                Text(scoreIsChange ? ProfileResultStyle.signed(profile.rrScore) : profile.rrScore.formatted())
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(scoreIsChange ? ProfileResultStyle.color(profile.rrScore) : (isMe ? DuelStyle.purple : .primary))
                Text(scoreIsChange ? "RR CHANGE" : "RR").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
            }.fixedSize(horizontal: true, vertical: false)
            if !isMe { Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 10).padding(.vertical, 10).frame(minHeight: 60)
        .background(isMe ? DuelStyle.purple.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(isMe ? DuelStyle.purple.opacity(0.18) : .clear))
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
    private var medalColor: Color {
        switch rank {
        case 1: Color(light: Color(red: 0.58, green: 0.39, blue: 0.04), dark: .yellow)
        case 2: Color(light: Color(red: 0.35, green: 0.41, blue: 0.50), dark: Color(red: 0.76, green: 0.81, blue: 0.90))
        default: Color(light: Color(red: 0.57, green: 0.30, blue: 0.13), dark: .orange)
        }
    }
}

struct ProfileMoreLabel: View {
    let title: String
    var body: some View {
        HStack {
            Text(title).font(.caption.weight(.bold))
            Spacer()
            Image(systemName: "arrow.right").font(.caption.weight(.bold))
        }
        .foregroundStyle(DuelStyle.purple).padding(.horizontal, 12).frame(minHeight: 44)
        .background(DuelStyle.purple.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }
}

struct ProfileJumpCard: View {
    let title: String
    let subtitle: String
    let icon: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: icon).foregroundStyle(DuelStyle.purple)
                Spacer()
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.bold)).foregroundStyle(.primary)
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).profileSurface()
    }
}

struct ProfileRankingSummary: View {
    let rank: Int?
    let score: Int?
    let mode: String
    let period: String
    var scoreIsChange = false
    var isLoading = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                DuelEyebrow(text: "\(mode) / \(period)", color: DuelStyle.lime)
                Spacer(minLength: 0)
                Image(systemName: "trophy.fill").foregroundStyle(DuelStyle.lime)
            }
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(rank.map { "#" + $0.formatted() } ?? "—")
                        .font(.system(.largeTitle, design: .rounded, weight: .black).monospacedDigit())
                    Text(isLoading ? "Updating rankings…" : rank == nil ? "Not in this Top 100" : "Your position")
                        .font(.caption).foregroundStyle(.white.opacity(0.7))
                }
                Spacer(minLength: 0)
                if let score {
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(scoreIsChange ? ProfileResultStyle.signed(score) : score.formatted())
                            .font(.title2.weight(.heavy).monospacedDigit()).foregroundStyle(DuelStyle.lime)
                        Text(scoreIsChange ? "RR change" : "Total RR").font(.caption).foregroundStyle(.white.opacity(0.7))
                    }
                }
                if isLoading { ProgressView().tint(DuelStyle.lime) }
            }
            .foregroundStyle(.white)
        }
        .padding(20).background(DuelHeroBackground()).clipShape(RoundedRectangle(cornerRadius: 22))
        .accessibilityElement(children: .combine)
    }
}
