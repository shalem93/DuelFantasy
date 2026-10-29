import SwiftUI

/// Presentation only; availability and entry state stay owned by each mode's VM.
enum FantasyCompetitionStatus {
    case open, live, locked, settled, comingSoon

    var label: String {
        switch self {
        case .open: "Open"
        case .live: "Live"
        case .locked: "Locked"
        case .settled: "Final"
        case .comingSoon: "Soon"
        }
    }

    var color: Color {
        switch self {
        case .open: DuelStyle.purple
        case .live: Color(light: Color(red: 0.77, green: 0.15, blue: 0.21), dark: Color(red: 1, green: 0.42, blue: 0.47))
        case .locked: Color(light: Color(red: 0.60, green: 0.32, blue: 0.05), dark: .orange)
        case .settled, .comingSoon: .secondary
        }
    }

    var action: String {
        switch self {
        case .open: "Explore"
        case .live, .locked: "View contest"
        case .settled: "View results"
        case .comingSoon: "Preview"
        }
    }
}

struct FantasyCompetitionBadge: View {
    let status: FantasyCompetitionStatus
    var onHero = false

    var body: some View {
        HStack(spacing: 5) {
            if status == .live { Circle().fill(status.color).frame(width: 5, height: 5) }
            Text(status.label).font(.caption2.weight(.bold))
        }
        .foregroundStyle(onHero ? DuelStyle.ink : status.color)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(onHero ? DuelStyle.lime : status.color.opacity(0.11), in: Capsule())
        .fixedSize()
    }
}

struct FantasyLeagueFeatureCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                DuelEyebrow(text: "Season-long / 7 sports", color: DuelStyle.lime)
                Spacer(minLength: 6)
                FantasyCompetitionBadge(status: .open, onHero: true)
            }
            Text("Best Ball Fantasy")
                .font(.title.weight(.heavy)).fontWidth(.condensed)
                .foregroundStyle(.white)
            Text("Draft your team. Your best lineup scores automatically, every week.")
                .font(.subheadline).foregroundStyle(.white.opacity(0.78))
                .fixedSize(horizontal: false, vertical: true)
            Text("NFL · CFB · EPL · MLB · NBA · NCAAB · NHL")
                .font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.65))
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack {
                    autoLineups
                    Spacer(minLength: 12)
                    leagueAction
                }
                VStack(alignment: .leading, spacing: 12) {
                    autoLineups
                    leagueAction
                }
            }
            .padding(.top, 2)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            DuelHeroBackground()
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "trophy.fill")
                        .font(.system(size: 92, weight: .bold))
                        .foregroundStyle(.white.opacity(0.045))
                        .rotationEffect(.degrees(12))
                        .offset(x: 8, y: 42)
                        .accessibilityHidden(true)
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.08)))
        .accessibilityElement(children: .combine)
    }

    private var autoLineups: some View {
        Label("Auto lineups", systemImage: "bolt.fill")
            .font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
            .fixedSize(horizontal: true, vertical: false)
    }

    private var leagueAction: some View {
        HStack(spacing: 8) {
            Text("Find a league")
            Image(systemName: "arrow.up.right")
        }
        .font(.caption.weight(.bold))
        .foregroundStyle(DuelStyle.ink)
        .padding(.horizontal, 12).frame(minHeight: 40)
        .background(DuelStyle.lime, in: RoundedRectangle(cornerRadius: 12))
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct FantasyTournamentCard: View {
    let config: BBTConfig
    let status: FantasyCompetitionStatus
    var entryCount = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var action: String {
        if status == .settled { return "View results" }
        if entryCount > 0 { return "View my teams" }
        return status == .open ? "Build a team" : "View tournament"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                FantasySportEmblem(icon: config.icon, accent: config.sport == "NBA" ? .orange : DuelStyle.purple)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(config.sport) Best Ball").font(.headline.weight(.bold))
                        .foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    Text(config.seasonLabel).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                FantasyCompetitionBadge(status: status)
            }

            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            layout {
                metric(value: "\(config.rosterSize)", label: "Players")
                metric(value: "$\(config.budget)", label: "Draft budget")
                metric(value: config.botCount.formatted(), label: "Bots")
            }
            .padding(10)
            .background(DuelStyle.page, in: RoundedRectangle(cornerRadius: 12))

            ViewThatFits(in: .horizontal) {
                HStack {
                    entryDetail
                    Spacer(minLength: 12)
                    actionLabel
                }
                VStack(alignment: .leading, spacing: 10) {
                    entryDetail
                    actionLabel
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(DuelStyle.border))
        .accessibilityElement(children: .combine)
    }

    private func metric(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value).font(.headline.weight(.heavy).monospacedDigit()).foregroundStyle(.primary)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var entryDetail: some View {
        Text(entryCount > 0 ? "\(entryCount) of \(config.maxEntriesPerUser) teams" : "Up to \(config.maxEntriesPerUser) entries")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var actionLabel: some View {
        HStack(spacing: 6) {
            Text(action)
            Image(systemName: "arrow.up.right")
        }
        .font(.caption.weight(.bold)).foregroundStyle(DuelStyle.purple)
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct FantasyCompetitionCard: View {
    let title: String
    let subtitle: String
    let icon: String
    let accent: Color
    let status: FantasyCompetitionStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                FantasySportEmblem(icon: icon, accent: accent)
                Text(title).font(.headline.weight(.bold)).foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                FantasyCompetitionBadge(status: status)
            }
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                HStack(spacing: 6) {
                    Text(status.action)
                    Image(systemName: "arrow.up.right")
                }
                .font(.caption.weight(.bold)).foregroundStyle(DuelStyle.purple)
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(DuelStyle.border))
        .accessibilityElement(children: .combine)
    }
}

private struct FantasySportEmblem: View {
    let icon: String
    let accent: Color
    var body: some View {
        Image(systemName: icon)
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(accent)
            .frame(width: 44, height: 44)
            .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityHidden(true)
    }
}

struct FantasyHubHistoryState: View {
    var isLoading = false
    var body: some View {
        HStack(spacing: 12) {
            Group {
                if isLoading { ProgressView().tint(DuelStyle.purple) }
                else { Image(systemName: "trophy").font(.title3).foregroundStyle(DuelStyle.purple) }
            }
            .frame(width: 42, height: 42)
            .background(DuelStyle.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 4) {
                Text(isLoading ? "Loading your results…" : "No results yet")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(isLoading ? "Gathering your finished competitions." : "Finished competitions will appear here.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(15).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card.opacity(0.6), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(DuelStyle.border, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .accessibilityElement(children: .combine)
    }
}
