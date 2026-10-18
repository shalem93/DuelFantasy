import SwiftUI

struct DFSPlayerDetailView: View {
    let player: DFSPlayer
    let isSelected: Bool
    /// false when opened from a settled standings row — there is no lineup
    /// to add the player to, so the Add/Selected pill is hidden.
    var showsToggle: Bool = true
    let onToggle: () -> Void

    @State private var gameLogs: [DFSPlayerGameLog] = []
    @State private var newsItems: [ESPNPlayerNews] = []
    @State private var expandedNews: Set<UUID> = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    /// Season the game log shows. ESPN's gamelog endpoint without a season
    /// sometimes serves the previous year for college players until deep
    /// into the new season, so the current season is always requested
    /// explicitly; an empty current season falls back to last season once.
    @State private var showLastSeason = false
    @State private var autoFellBack = false

    /// Season year ESPN expects for this sport. Football (NFL/CFB) is
    /// labeled by its kickoff year, so Jan–Jul still belongs to last year.
    private var currentSeasonYear: Int {
        let now = Date()
        let year = Calendar.current.component(.year, from: now)
        let month = Calendar.current.component(.month, from: now)
        if isFootball, month < 8 { return year - 1 }
        // ESPN labels split seasons by their END year (2026 = 2025-26), so
        // from August on the current hockey/basketball season is next year's.
        if isSplitSeason, month >= 8 { return year + 1 }
        return year
    }
    private var isSplitSeason: Bool {
        isNHL || player.id.hasPrefix("nba-") || player.id.hasPrefix("ncaam-")
    }
    /// "25-26" for split seasons, "2026" otherwise.
    private func seasonLabel(_ year: Int) -> String {
        guard isSplitSeason else { return String(year) }
        return String(format: "%02d-%02d", (year - 1) % 100, year % 100)
    }
    /// The id the game log is fetched with. Pools sometimes carry an id ESPN's
    /// gamelog doesn't know (DK-only pool entries, roster-feed gaps — Ovechkin
    /// came back empty); resolved once by name through ESPN search.
    @State private var resolvedLogID: String?
    private var supportsSeasonToggle: Bool { !isUFC && !isNASCAR }
    @Environment(\.dismiss) private var dismiss

    private var brandPurple: Color {
        Color(red: 0.48, green: 0.23, blue: 0.93)
    }

    private var isMLB: Bool { player.id.hasPrefix("mlb-") }
    private var isMLBPitcher: Bool {
        isMLB && ["SP", "RP", "P"].contains(player.position.uppercased())
    }

    private var isNHL: Bool { player.id.hasPrefix("nhl-") }
    private var isNHLGoalie: Bool {
        isNHL && player.position.uppercased() == "G"
    }

    private var isUFC: Bool { player.id.hasPrefix("ufc-") }

    private var isSoccer: Bool { player.id.hasPrefix("epl-") || player.id.hasPrefix("ucl-") || player.id.hasPrefix("wc-") }
    private var isFootball: Bool { player.id.hasPrefix("nfl-") || player.id.hasPrefix("cfb-") }
    private var isQB: Bool { player.position.uppercased() == "QB" }
    private var isKicker: Bool { player.position.uppercased() == "K" }
    private var isDST: Bool { player.position.uppercased() == "DST" || player.id.hasPrefix("nfl-def-") }
    private var isNASCAR: Bool { player.id.hasPrefix("nascar-") }
    private var isSoccerGK: Bool {
        isSoccer && player.position.uppercased() == "GK"
    }

    private var averages: (pts: Double, reb: Double, ast: Double, fpts: Double)? {
        guard !gameLogs.isEmpty else { return nil }
        let count = Double(gameLogs.count)
        return (
            pts: gameLogs.reduce(0.0) { $0 + Double($1.points) } / count,
            reb: gameLogs.reduce(0.0) { $0 + Double($1.rebounds) } / count,
            ast: gameLogs.reduce(0.0) { $0 + Double($1.assists) } / count,
            fpts: gameLogs.reduce(0.0) { $0 + $1.fantasyPoints } / count
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    playerHeader
                    if !newsItems.isEmpty {
                        newsSection
                    }
                    if isSoccer {
                        if let avgs = averages {
                            soccerAveragesCard(avgs)
                        }
                        soccerGameLogSection
                    } else if isNHL {
                        if let avgs = averages {
                            nhlAveragesCard(avgs)
                        }
                        nhlGameLogSection
                    } else if isMLB {
                        if let avgs = averages {
                            mlbAveragesCard(avgs)
                        }
                        mlbGameLogSection
                    } else if isUFC {
                        if let avgs = averages {
                            ufcAveragesCard(avgs)
                        }
                        ufcGameLogSection
                    } else if isNASCAR {
                        if let avgs = averages {
                            nascarAveragesCard(avgs)
                        }
                        nascarGameLogSection
                    } else if isFootball {
                        if !gameLogs.isEmpty {
                            footballAveragesCard
                        }
                        footballGameLogSection
                    } else {
                        if let avgs = averages {
                            averagesCard(avgs)
                        }
                        gameLogSection
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 0.94, green: 0.98, blue: 0.95),
                        Color(red: 0.95, green: 0.97, blue: 1.00),
                        Color(red: 0.98, green: 0.99, blue: 1.00)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()
            )
            .navigationTitle(player.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task {
            await loadGameLogs()
        }
        .task {
            newsItems = await ESPNPlayerGameLogProvider().fetchPlayerNotes(playerID: player.id)
        }
    }

    // MARK: - Player Header

    private var playerHeader: some View {
        VStack(spacing: 14) {
            HStack(spacing: 16) {
                // Position badge
                Text(player.position)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(brandPurple)
                    .clipShape(Circle())

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(player.name)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                        if let status = player.injuryStatus {
                            Text(status)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(injuryColor(for: status))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    Text("\(player.team) • \(player.position)")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                }
                Spacer()
            }

            HStack(spacing: 20) {
                VStack(spacing: 2) {
                    Text("SALARY")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.6))
                    Text("$\(formatted(player.salary))")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.white)
                }
                VStack(spacing: 2) {
                    Text("PROJ")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.6))
                    Text(String(format: "%.1f", player.projectedPoints))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(brandPurple)
                }
                Spacer()

                if showsToggle {
                Button {
                    Haptics.medium()
                    onToggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "plus.circle")
                        Text(isSelected ? "Selected" : "Add")
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(isSelected ? brandPurple : Color(.systemGray5))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .clipShape(Capsule())
                }
                .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(20)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.10, green: 0.12, blue: 0.22),
                    Color(red: 0.15, green: 0.20, blue: 0.35)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
    }

    // MARK: - News

    private var newsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "newspaper")
                    .foregroundStyle(brandPurple)
                Text("Player News")
                    .font(.headline)
            }

            ForEach(newsItems) { item in
                let expanded = expandedNews.contains(item.id)
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.headline)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if let story = item.story ?? item.description {
                        Text(story)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(expanded ? nil : 3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !item.published.isEmpty {
                        Text(item.published)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard item.story ?? item.description != nil else { return }
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if expanded { expandedNews.remove(item.id) } else { expandedNews.insert(item.id) }
                    }
                }
                if item.id != newsItems.last?.id {
                    Divider()
                }
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    // MARK: - Averages

    private func averagesCard(_ avgs: (pts: Double, reb: Double, ast: Double, fpts: Double)) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Last \(gameLogs.count) Games Avg")
                .font(.headline)

            HStack(spacing: 0) {
                avgStat(label: "PTS", value: String(format: "%.1f", avgs.pts))
                Spacer()
                avgStat(label: "REB", value: String(format: "%.1f", avgs.reb))
                Spacer()
                avgStat(label: "AST", value: String(format: "%.1f", avgs.ast))
                Spacer()
                avgStat(label: "FPTS", value: String(format: "%.1f", avgs.fpts), highlight: true)
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    private func avgStat(label: String, value: String, highlight: Bool = false) -> some View {
        VStack(spacing: 4) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(highlight ? brandPurple : .primary)
        }
        .frame(minWidth: 60)
    }

    // MARK: - Game Log

    /// "Game Log" title + the season toggle, shared by every sport's log
    /// section (football/MLB/NHL/soccer each render their own columns).
    private var gameLogHeader: some View {
        HStack {
            Text("Game Log")
                .font(.headline)
            Spacer()
            if supportsSeasonToggle {
                Picker("Season", selection: $showLastSeason) {
                    Text(seasonLabel(currentSeasonYear)).tag(false)
                    Text(seasonLabel(currentSeasonYear - 1)).tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 140)
                .onChange(of: showLastSeason) { _, _ in
                    Task { await loadGameLogs() }
                }
            }
        }
    }

    private var gameLogSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            gameLogHeader

            if isLoading {
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Loading stats...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 20)
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else if gameLogs.isEmpty {
                Text("No recent game data available.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                // Header
                HStack(spacing: 0) {
                    Text("DATE")
                        .frame(width: 44, alignment: .leading)
                    Text("OPP")
                        .frame(width: 56, alignment: .leading)
                    Text("MIN")
                        .frame(width: 36, alignment: .trailing)
                    Text("PTS")
                        .frame(width: 32, alignment: .trailing)
                    Text("REB")
                        .frame(width: 32, alignment: .trailing)
                    Text("AST")
                        .frame(width: 32, alignment: .trailing)
                    Text("STL")
                        .frame(width: 28, alignment: .trailing)
                    Text("BLK")
                        .frame(width: 28, alignment: .trailing)
                    Spacer()
                    Text("FPTS")
                        .frame(width: 44, alignment: .trailing)
                }
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)

                ForEach(gameLogs) { log in
                    gameLogRow(log)
                }
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    private func gameLogRow(_ log: DFSPlayerGameLog) -> some View {
        HStack(spacing: 0) {
            Text(log.date)
                .frame(width: 44, alignment: .leading)
            Text(log.opponent)
                .frame(width: 56, alignment: .leading)
                .lineLimit(1)
            Text(log.minutes)
                .frame(width: 36, alignment: .trailing)
            Text("\(log.points)")
                .frame(width: 32, alignment: .trailing)
                .fontWeight(log.points >= 25 ? .bold : .regular)
            Text("\(log.rebounds)")
                .frame(width: 32, alignment: .trailing)
            Text("\(log.assists)")
                .frame(width: 32, alignment: .trailing)
            Text("\(log.steals)")
                .frame(width: 28, alignment: .trailing)
            Text("\(log.blocks)")
                .frame(width: 28, alignment: .trailing)
            Spacer()
            Text(String(format: "%.1f", log.fantasyPoints))
                .frame(width: 44, alignment: .trailing)
                .foregroundStyle(log.fantasyPoints >= 35 ? brandPurple : .primary)
                .fontWeight(log.fantasyPoints >= 35 ? .semibold : .regular)
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(log.fantasyPoints >= 40 ? brandPurple.opacity(0.06) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - MLB Averages

    private func mlbAveragesCard(_ avgs: (pts: Double, reb: Double, ast: Double, fpts: Double)) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Last \(gameLogs.count) Games Avg")
                .font(.headline)

            if isMLBPitcher {
                // Pitcher: IP avg, K avg, ER avg, FPTS avg
                let avgIP = gameLogs.reduce(0.0) { total, log in
                    let parts = log.minutes.split(separator: ".")
                    let full = Double(parts.first ?? "0") ?? 0
                    let partial = parts.count > 1 ? (Double(parts[1]) ?? 0) / 3.0 : 0
                    return total + full + partial
                } / Double(gameLogs.count)
                HStack(spacing: 0) {
                    avgStat(label: "IP", value: String(format: "%.1f", avgIP))
                    Spacer()
                    avgStat(label: "K", value: String(format: "%.1f", avgs.pts))
                    Spacer()
                    avgStat(label: "ER", value: String(format: "%.1f", avgs.reb))
                    Spacer()
                    avgStat(label: "FPTS", value: String(format: "%.1f", avgs.fpts), highlight: true)
                }
            } else {
                // Batter: AVG, HR avg, RBI avg, FPTS avg
                let totalH = gameLogs.reduce(0) { $0 + $1.points }
                let totalAB = gameLogs.reduce(0) { $0 + (Int($1.minutes) ?? 0) }
                let avg = totalAB > 0 ? Double(totalH) / Double(totalAB) : 0
                HStack(spacing: 0) {
                    avgStat(label: "AVG", value: String(format: ".%03d", Int(avg * 1000)))
                    Spacer()
                    avgStat(label: "HR", value: String(format: "%.1f", avgs.reb))
                    Spacer()
                    avgStat(label: "RBI", value: String(format: "%.1f", avgs.ast))
                    Spacer()
                    avgStat(label: "FPTS", value: String(format: "%.1f", avgs.fpts), highlight: true)
                }
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    // MARK: - NHL Averages

    private func nhlAveragesCard(_ avgs: (pts: Double, reb: Double, ast: Double, fpts: Double)) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Last \(gameLogs.count) Games Avg")
                .font(.headline)

            if isNHLGoalie {
                // Goalie averages: SV* (estimated ~30-GA), GA, W count, SO count, FPTS
                HStack(spacing: 0) {
                    avgStat(label: "SV", value: String(format: "%.0f", avgs.pts))
                    Spacer()
                    avgStat(label: "GA", value: String(format: "%.1f", avgs.reb))
                    Spacer()
                    avgStat(label: "W", value: "\(gameLogs.filter { $0.assists > 0 }.count)")
                    Spacer()
                    avgStat(label: "SO", value: "\(gameLogs.filter { $0.steals > 0 }.count)")
                    Spacer()
                    avgStat(label: "FPTS", value: String(format: "%.1f", avgs.fpts), highlight: true)
                }
            } else {
                // Skater: G avg, A avg, PTS avg, S avg, FPTS avg
                HStack(spacing: 0) {
                    avgStat(label: "G", value: String(format: "%.1f", avgs.pts))
                    Spacer()
                    avgStat(label: "A", value: String(format: "%.1f", avgs.reb))
                    Spacer()
                    avgStat(label: "PTS", value: String(format: "%.1f", avgs.pts + avgs.reb))
                    Spacer()
                    avgStat(label: "S", value: String(format: "%.1f", avgs.ast))
                    Spacer()
                    avgStat(label: "BLK", value: String(format: "%.1f",
                        gameLogs.isEmpty ? 0 : Double(gameLogs.reduce(0) { $0 + $1.steals }) / Double(gameLogs.count)))
                    Spacer()
                    avgStat(label: "FPTS", value: String(format: "%.1f", avgs.fpts), highlight: true)
                }
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    // MARK: - MLB Game Log

    private var mlbGameLogSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            gameLogHeader

            if isLoading {
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Loading stats...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 20)
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else if gameLogs.isEmpty {
                Text("No recent game data available.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                if isMLBPitcher {
                    mlbPitcherGameLogContent
                } else {
                    mlbBatterGameLogContent
                }
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    private var mlbBatterGameLogContent: some View {
        VStack(spacing: 0) {
            // Header: DATE, OPP, AB, H, HR, RBI, R, BB, FPTS
            HStack(spacing: 0) {
                Text("DATE")
                    .frame(width: 38, alignment: .leading)
                Text("OPP")
                    .frame(width: 52, alignment: .leading)
                Text("AB")
                    .frame(width: 26, alignment: .trailing)
                Text("H")
                    .frame(width: 24, alignment: .trailing)
                Text("HR")
                    .frame(width: 26, alignment: .trailing)
                Text("RBI")
                    .frame(width: 28, alignment: .trailing)
                Text("R")
                    .frame(width: 22, alignment: .trailing)
                Text("BB")
                    .frame(width: 26, alignment: .trailing)
                Text("SB")
                    .frame(width: 24, alignment: .trailing)
                Spacer()
                Text("FPTS")
                    .frame(width: 42, alignment: .trailing)
            }
            .font(.caption2.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)

            ForEach(gameLogs) { log in
                mlbBatterRow(log)
            }
        }
    }

    private func mlbBatterRow(_ log: DFSPlayerGameLog) -> some View {
        // minutes=AB, points=H, rebounds=HR, assists=RBI, steals=R, blocks=BB, fgm=SB
        HStack(spacing: 0) {
            Text(log.date)
                .frame(width: 38, alignment: .leading)
            Text(log.opponent)
                .frame(width: 52, alignment: .leading)
                .lineLimit(1)
            Text(log.minutes)
                .frame(width: 26, alignment: .trailing)
            Text("\(log.points)")
                .frame(width: 24, alignment: .trailing)
            Text("\(log.rebounds)")
                .frame(width: 26, alignment: .trailing)
                .fontWeight(log.rebounds > 0 ? .bold : .regular)
                .foregroundStyle(log.rebounds > 0 ? brandPurple : .primary)
            Text("\(log.assists)")
                .frame(width: 28, alignment: .trailing)
            Text("\(log.steals)")
                .frame(width: 22, alignment: .trailing)
            Text("\(log.blocks)")
                .frame(width: 26, alignment: .trailing)
            Text("\(log.fgm)")
                .frame(width: 24, alignment: .trailing)
            Spacer()
            Text(String(format: "%.1f", log.fantasyPoints))
                .frame(width: 42, alignment: .trailing)
                .foregroundStyle(log.fantasyPoints >= 20 ? brandPurple : .primary)
                .fontWeight(log.fantasyPoints >= 20 ? .semibold : .regular)
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(log.fantasyPoints >= 25 ? brandPurple.opacity(0.06) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var mlbPitcherGameLogContent: some View {
        VStack(spacing: 0) {
            // Header: DATE, OPP, IP, K, ER, H, BB, DEC, FPTS
            HStack(spacing: 0) {
                Text("DATE")
                    .frame(width: 38, alignment: .leading)
                Text("OPP")
                    .frame(width: 52, alignment: .leading)
                Text("IP")
                    .frame(width: 28, alignment: .trailing)
                Text("K")
                    .frame(width: 24, alignment: .trailing)
                Text("ER")
                    .frame(width: 26, alignment: .trailing)
                Text("H")
                    .frame(width: 24, alignment: .trailing)
                Text("BB")
                    .frame(width: 26, alignment: .trailing)
                Text("DEC")
                    .frame(width: 28, alignment: .trailing)
                Spacer()
                Text("FPTS")
                    .frame(width: 42, alignment: .trailing)
            }
            .font(.caption2.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)

            ForEach(gameLogs) { log in
                mlbPitcherRow(log)
            }
        }
    }

    private func mlbPitcherRow(_ log: DFSPlayerGameLog) -> some View {
        // minutes=IP, points=K, rebounds=ER, assists=W/L decision (1=W,-1=L,0=-),
        // steals=H, blocks=BB, turnovers=HR allowed
        let dec = log.assists == 1 ? "W" : (log.assists == -1 ? "L" : "-")
        return HStack(spacing: 0) {
            Text(log.date)
                .frame(width: 38, alignment: .leading)
            Text(log.opponent)
                .frame(width: 52, alignment: .leading)
                .lineLimit(1)
            Text(log.minutes)
                .frame(width: 28, alignment: .trailing)
            Text("\(log.points)")
                .frame(width: 24, alignment: .trailing)
                .fontWeight(log.points >= 8 ? .bold : .regular)
            Text("\(log.rebounds)")
                .frame(width: 26, alignment: .trailing)
                .foregroundStyle(log.rebounds >= 4 ? .red : .primary)
            Text("\(log.steals)")
                .frame(width: 24, alignment: .trailing)
            Text("\(log.blocks)")
                .frame(width: 26, alignment: .trailing)
            Text(dec)
                .frame(width: 28, alignment: .trailing)
                .foregroundStyle(dec == "W" ? brandPurple : (dec == "L" ? .red : .secondary))
                .fontWeight(dec != "-" ? .semibold : .regular)
            Spacer()
            Text(String(format: "%.1f", log.fantasyPoints))
                .frame(width: 42, alignment: .trailing)
                .foregroundStyle(log.fantasyPoints >= 25 ? brandPurple : .primary)
                .fontWeight(log.fantasyPoints >= 25 ? .semibold : .regular)
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(log.fantasyPoints >= 30 ? brandPurple.opacity(0.06) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - NHL Game Log

    private var nhlGameLogSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            gameLogHeader

            if isLoading {
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Loading stats...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 20)
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else if gameLogs.isEmpty {
                Text("No recent game data available.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                if isNHLGoalie {
                    nhlGoalieGameLogContent
                } else {
                    nhlSkaterGameLogContent
                }
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    private var nhlSkaterGameLogContent: some View {
        VStack(spacing: 0) {
            // Header: DATE, OPP, G, A, PTS, S, FPTS
            HStack(spacing: 0) {
                Text("DATE")
                    .frame(width: 38, alignment: .leading)
                Text("OPP")
                    .frame(width: 52, alignment: .leading)
                Text("G")
                    .frame(width: 26, alignment: .trailing)
                Text("A")
                    .frame(width: 26, alignment: .trailing)
                Text("PTS")
                    .frame(width: 30, alignment: .trailing)
                Text("S")
                    .frame(width: 26, alignment: .trailing)
                Text("BLK")
                    .frame(width: 32, alignment: .trailing)
                Spacer()
                Text("FPTS")
                    .frame(width: 42, alignment: .trailing)
            }
            .font(.caption2.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)

            ForEach(gameLogs) { log in
                nhlSkaterRow(log)
            }
        }
    }

    private func nhlSkaterRow(_ log: DFSPlayerGameLog) -> some View {
        // points=Goals, rebounds=Assists, assists=Shots
        let pts = log.points + log.rebounds // G + A = PTS
        return HStack(spacing: 0) {
            Text(log.date)
                .frame(width: 38, alignment: .leading)
                .foregroundStyle(log.date == "LIVE" ? Color.red : Color.primary)
                .fontWeight(log.date == "LIVE" ? .bold : .regular)
            Text(log.opponent)
                .frame(width: 52, alignment: .leading)
                .lineLimit(1)
            Text("\(log.points)")
                .frame(width: 26, alignment: .trailing)
                .fontWeight(log.points > 0 ? .bold : .regular)
                .foregroundStyle(log.points > 0 ? brandPurple : .primary)
            Text("\(log.rebounds)")
                .frame(width: 26, alignment: .trailing)
                .fontWeight(log.rebounds > 0 ? .bold : .regular)
            Text("\(pts)")
                .frame(width: 30, alignment: .trailing)
                .fontWeight(pts > 0 ? .semibold : .regular)
            Text("\(log.assists)")
                .frame(width: 26, alignment: .trailing)
            Text("\(log.steals)")
                .frame(width: 32, alignment: .trailing)
            Spacer()
            Text(String(format: "%.1f", log.fantasyPoints))
                .frame(width: 42, alignment: .trailing)
                .foregroundStyle(log.fantasyPoints >= 20 ? brandPurple : .primary)
                .fontWeight(log.fantasyPoints >= 20 ? .semibold : .regular)
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(log.fantasyPoints >= 25 ? brandPurple.opacity(0.06) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var nhlGoalieGameLogContent: some View {
        VStack(spacing: 0) {
            // Header: DATE, OPP, SCORE, SV, GA, W/L, FPTS
            HStack(spacing: 0) {
                Text("DATE")
                    .frame(width: 34, alignment: .leading)
                Text("OPP")
                    .frame(width: 44, alignment: .leading)
                Text("SCORE")
                    .frame(width: 50, alignment: .trailing)
                    .lineLimit(1)
                Text("SV")
                    .frame(width: 24, alignment: .trailing)
                Text("GA")
                    .frame(width: 22, alignment: .trailing)
                Text("W/L")
                    .frame(width: 26, alignment: .trailing)
                Spacer()
                Text("FPTS")
                    .frame(width: 42, alignment: .trailing)
            }
            .font(.caption2.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)

            ForEach(gameLogs) { log in
                nhlGoalieRow(log)
            }
        }
    }

    private func nhlGoalieRow(_ log: DFSPlayerGameLog) -> some View {
        // points=Saves, minutes=score, rebounds=Goals Against, assists=Win(1/0), steals=Shutout(1/0), turnovers=Loss(1/0)
        let result = log.assists > 0 ? "W" : (log.turnovers > 0 ? "L" : "-")
        let score = log.minutes.isEmpty ? "-" : log.minutes
        return HStack(spacing: 0) {
            Text(log.date)
                .frame(width: 34, alignment: .leading)
                .foregroundStyle(log.date == "LIVE" ? Color.red : Color.primary)
                .fontWeight(log.date == "LIVE" ? .bold : .regular)
            Text(log.opponent)
                .frame(width: 44, alignment: .leading)
                .lineLimit(1)
            Text(score)
                .frame(width: 50, alignment: .trailing)
                .lineLimit(1)
                .fontWeight(.medium)
            Text("\(log.points)")
                .frame(width: 24, alignment: .trailing)
            Text("\(log.rebounds)")
                .frame(width: 22, alignment: .trailing)
                .foregroundStyle(log.rebounds >= 4 ? .red : .primary)
            Text(result)
                .frame(width: 26, alignment: .trailing)
                .foregroundStyle(result == "W" ? brandPurple : (result == "L" ? .red : .secondary))
                .fontWeight(result != "-" ? .semibold : .regular)
            Spacer()
            Text(String(format: "%.1f", log.fantasyPoints))
                .frame(width: 42, alignment: .trailing)
                .foregroundStyle(log.fantasyPoints >= 25 ? brandPurple : .primary)
                .fontWeight(log.fantasyPoints >= 25 ? .semibold : .regular)
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(log.fantasyPoints >= 30 ? brandPurple.opacity(0.06) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Soccer Averages

    private func soccerAveragesCard(_ avgs: (pts: Double, reb: Double, ast: Double, fpts: Double)) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Last \(gameLogs.count) Games Avg")
                .font(.headline)

            if isSoccerGK {
                // GK: SV avg, GA avg (from turnovers-goals), CS count, FPTS
                let avgSaves = gameLogs.reduce(0.0) { $0 + Double($1.blocks) } / Double(gameLogs.count)
                let csCount = gameLogs.filter { $0.ftm > 0 }.count
                HStack(spacing: 0) {
                    avgStat(label: "SV", value: String(format: "%.1f", avgSaves))
                    Spacer()
                    avgStat(label: "G", value: String(format: "%.1f", avgs.pts))
                    Spacer()
                    avgStat(label: "CS", value: "\(csCount)")
                    Spacer()
                    avgStat(label: "FPTS", value: String(format: "%.1f", avgs.fpts), highlight: true)
                }
            } else {
                // Outfield: G avg, A avg, SOT avg, FD avg, FPTS avg
                HStack(spacing: 0) {
                    avgStat(label: "G", value: String(format: "%.1f", avgs.pts))
                    Spacer()
                    avgStat(label: "A", value: String(format: "%.1f", avgs.ast))
                    Spacer()
                    avgStat(label: "SOT", value: String(format: "%.1f", avgs.reb))
                    Spacer()
                    avgStat(label: "FD", value: String(format: "%.1f", gameLogs.reduce(0.0) { $0 + Double($1.steals) } / Double(gameLogs.count)))
                    Spacer()
                    avgStat(label: "FPTS", value: String(format: "%.1f", avgs.fpts), highlight: true)
                }
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    // MARK: - Soccer Game Log

    private var soccerGameLogSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            gameLogHeader

            if isLoading {
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Loading stats...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 20)
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else if gameLogs.isEmpty {
                Text("No recent game data available.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                if isSoccerGK {
                    soccerGKGameLogContent
                } else {
                    soccerOutfieldGameLogContent
                }
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    /// Column spec for the outfield log: (label, width). Every DK-scored
    /// category is a real column and the whole table scrolls horizontally —
    /// the old layout squeezed 8 columns in and dumped the rest ("4 SH · 1
    /// INT · 1 SA · 7 PAS") on a second line under each row.
    private static let soccerOutfieldColumns: [(String, CGFloat)] = [
        ("DATE", 40), ("OPP", 54), ("MIN", 34), ("G", 26), ("A", 26), ("SOT", 34),
        ("SH", 30), ("TK", 30), ("INT", 32), ("DEF", 34), ("CRS", 34), ("SA", 30),
        ("PAS", 36), ("FD", 30), ("FC", 30), ("YC", 28), ("RC", 28), ("FPTS", 46)
    ]

    private var soccerOutfieldGameLogContent: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Array(Self.soccerOutfieldColumns.enumerated()), id: \.offset) { i, col in
                        Text(col.0)
                            .frame(width: col.1, alignment: i < 2 ? .leading : .trailing)
                    }
                }
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)

                ForEach(gameLogs) { log in
                    soccerOutfieldRow(log)
                }
            }
        }
    }

    private func soccerOutfieldRow(_ log: DFSPlayerGameLog) -> some View {
        // points=Goals, rebounds=SOT, assists=Assists, turnovers=total shots,
        // threePM=tackles, threePA=defensive actions sum, fgm=YC, fga=RC;
        // INT/CRS/SA/PAS/FD/FC ride in extraStats.
        let ex = log.extraStats ?? [:]
        let w = Self.soccerOutfieldColumns.map(\.1)
        func cell(_ value: Int, _ idx: Int, hot: Bool = false, color: Color? = nil) -> some View {
            Text("\(value)")
                .frame(width: w[idx], alignment: .trailing)
                .fontWeight(hot ? .bold : .regular)
                .foregroundStyle(color ?? (hot ? brandPurple : .primary))
        }
        return HStack(spacing: 0) {
            Text(log.date).frame(width: w[0], alignment: .leading)
            Text(log.opponent).frame(width: w[1], alignment: .leading).lineLimit(1)
            Text(log.minutes).frame(width: w[2], alignment: .trailing)
            cell(log.points, 3, hot: log.points > 0)
            cell(log.assists, 4, hot: log.assists > 0)
            cell(log.rebounds, 5)
            cell(log.turnovers, 6)
            cell(log.threePM, 7, hot: log.threePM >= 3)
            cell(ex["INT"] ?? 0, 8)
            cell(log.threePA, 9, hot: log.threePA >= 6)
            cell(ex["CRS"] ?? 0, 10)
            cell(ex["SA"] ?? 0, 11)
            cell(ex["PAS"] ?? 0, 12)
            cell(ex["FD"] ?? 0, 13)
            cell(ex["FC"] ?? 0, 14)
            cell(log.fgm, 15, color: log.fgm > 0 ? .yellow : .primary)
            cell(log.fga, 16, color: log.fga > 0 ? .red : .primary)
            Text(String(format: "%.1f", log.fantasyPoints))
                .frame(width: w[17], alignment: .trailing)
                .foregroundStyle(log.fantasyPoints >= 15 ? brandPurple : .primary)
                .fontWeight(log.fantasyPoints >= 15 ? .semibold : .regular)
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(log.fantasyPoints >= 20 ? brandPurple.opacity(0.06) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var soccerGKGameLogContent: some View {
        VStack(spacing: 0) {
            // Header: DATE, OPP, MIN, SV, GA, CS, YC, FPTS
            HStack(spacing: 0) {
                Text("DATE")
                    .frame(width: 38, alignment: .leading)
                Text("OPP")
                    .frame(width: 52, alignment: .leading)
                Text("MIN")
                    .frame(width: 30, alignment: .trailing)
                Text("SV")
                    .frame(width: 26, alignment: .trailing)
                Text("G")
                    .frame(width: 22, alignment: .trailing)
                Text("A")
                    .frame(width: 22, alignment: .trailing)
                Text("CS")
                    .frame(width: 24, alignment: .trailing)
                Spacer()
                Text("FPTS")
                    .frame(width: 42, alignment: .trailing)
            }
            .font(.caption2.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)

            ForEach(gameLogs) { log in
                soccerGKRow(log)
            }
        }
    }

    private func soccerGKRow(_ log: DFSPlayerGameLog) -> some View {
        // blocks=Saves, points=Goals, assists=Assists, ftm=CleanSheet
        let cs = log.ftm > 0
        return HStack(spacing: 0) {
            Text(log.date)
                .frame(width: 38, alignment: .leading)
            Text(log.opponent)
                .frame(width: 52, alignment: .leading)
                .lineLimit(1)
            Text(log.minutes)
                .frame(width: 30, alignment: .trailing)
            Text("\(log.blocks)")
                .frame(width: 26, alignment: .trailing)
            Text("\(log.points)")
                .frame(width: 22, alignment: .trailing)
                .fontWeight(log.points > 0 ? .bold : .regular)
                .foregroundStyle(log.points > 0 ? brandPurple : .primary)
            Text("\(log.assists)")
                .frame(width: 22, alignment: .trailing)
                .fontWeight(log.assists > 0 ? .bold : .regular)
            Text(cs ? "✓" : "-")
                .frame(width: 24, alignment: .trailing)
                .foregroundStyle(cs ? brandPurple : .secondary)
                .fontWeight(cs ? .bold : .regular)
            Spacer()
            Text(String(format: "%.1f", log.fantasyPoints))
                .frame(width: 42, alignment: .trailing)
                .foregroundStyle(log.fantasyPoints >= 15 ? brandPurple : .primary)
                .fontWeight(log.fantasyPoints >= 15 ? .semibold : .regular)
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(log.fantasyPoints >= 20 ? brandPurple.opacity(0.06) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - UFC Averages

    private func ufcAveragesCard(_ avgs: (pts: Double, reb: Double, ast: Double, fpts: Double)) -> some View {
        // pts=SigStrikes, reb=Takedowns, ast=Knockdowns
        VStack(alignment: .leading, spacing: 10) {
            Text("Last \(gameLogs.count) Fights Avg")
                .font(.headline)

            HStack(spacing: 0) {
                avgStat(label: "SIG STR", value: String(format: "%.1f", avgs.pts))
                Spacer()
                avgStat(label: "TD", value: String(format: "%.1f", avgs.reb))
                Spacer()
                avgStat(label: "KD", value: String(format: "%.1f", avgs.ast))
                Spacer()
                avgStat(label: "FPTS", value: String(format: "%.1f", avgs.fpts), highlight: true)
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    // MARK: - UFC Game Log

    private var ufcGameLogSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Fight Log")
                .font(.headline)

            if isLoading {
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Loading stats...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 20)
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else if gameLogs.isEmpty {
                Text("No recent fight data available.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                // Header: DATE, OPP, RD, SIG, TD, KD, SUB, FPTS
                HStack(spacing: 0) {
                    Text("DATE")
                        .frame(width: 44, alignment: .leading)
                    Text("OPP")
                        .frame(width: 56, alignment: .leading)
                    Text("RD")
                        .frame(width: 24, alignment: .trailing)
                    Text("SIG")
                        .frame(width: 32, alignment: .trailing)
                    Text("TD")
                        .frame(width: 28, alignment: .trailing)
                    Text("KD")
                        .frame(width: 28, alignment: .trailing)
                    Text("SUB")
                        .frame(width: 28, alignment: .trailing)
                    Spacer()
                    Text("FPTS")
                        .frame(width: 44, alignment: .trailing)
                }
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)

                ForEach(gameLogs) { log in
                    ufcGameLogRow(log)
                }
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    private func ufcGameLogRow(_ log: DFSPlayerGameLog) -> some View {
        // points=SigStrikes, rebounds=Takedowns, assists=Knockdowns,
        // steals=SubAttempts, minutes=Round, ftm=win flag
        let isWin = log.ftm > 0
        return HStack(spacing: 0) {
            Text(log.date)
                .frame(width: 38, alignment: .leading)
            HStack(spacing: 2) {
                Text(isWin ? "W" : "L")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(isWin ? .green : .red)
                Text(log.opponent)
                    .lineLimit(1)
            }
            .frame(width: 62, alignment: .leading)
            Text("R\(log.minutes)")
                .frame(width: 24, alignment: .trailing)
            Text("\(log.points)")
                .frame(width: 32, alignment: .trailing)
                .fontWeight(log.points >= 50 ? .bold : .regular)
            Text("\(log.rebounds)")
                .frame(width: 28, alignment: .trailing)
            Text("\(log.assists)")
                .frame(width: 28, alignment: .trailing)
                .fontWeight(log.assists > 0 ? .bold : .regular)
                .foregroundStyle(log.assists > 0 ? brandPurple : .primary)
            Text("\(log.steals)")
                .frame(width: 28, alignment: .trailing)
            Spacer()
            Text(String(format: "%.1f", log.fantasyPoints))
                .frame(width: 44, alignment: .trailing)
                .foregroundStyle(log.fantasyPoints >= 60 ? brandPurple : .primary)
                .fontWeight(log.fantasyPoints >= 60 ? .semibold : .regular)
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(log.fantasyPoints >= 80 ? brandPurple.opacity(0.06) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - NASCAR Race Log

    private func nascarAveragesCard(_ avgs: (pts: Double, reb: Double, ast: Double, fpts: Double)) -> some View {
        // pts=finish position, reb=laps led
        VStack(alignment: .leading, spacing: 10) {
            Text("Last \(gameLogs.count) Races Avg")
                .font(.headline)

            HStack(spacing: 0) {
                avgStat(label: "AVG FIN", value: String(format: "%.1f", avgs.pts))
                Spacer()
                avgStat(label: "LAPS LED", value: String(format: "%.1f", avgs.reb))
                Spacer()
                avgStat(label: "FPTS", value: String(format: "%.1f", avgs.fpts), highlight: true)
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    private var nascarGameLogSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Race Log")
                .font(.headline)

            if isLoading {
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Loading races...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 20)
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else if gameLogs.isEmpty {
                Text("No recent race data available.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                HStack(spacing: 0) {
                    Text("DATE")
                        .frame(width: 40, alignment: .leading)
                    Text("RACE")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("ST")
                        .frame(width: 30, alignment: .trailing)
                    Text("FIN")
                        .frame(width: 34, alignment: .trailing)
                    Text("LL")
                        .frame(width: 34, alignment: .trailing)
                    Text("FPTS")
                        .frame(width: 44, alignment: .trailing)
                }
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)

                ForEach(gameLogs) { log in
                    nascarGameLogRow(log)
                }
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    private func nascarGameLogRow(_ log: DFSPlayerGameLog) -> some View {
        // points=finish, ftm=start, rebounds=laps led
        let podium = log.points <= 3
        return HStack(spacing: 0) {
            Text(log.date)
                .frame(width: 40, alignment: .leading)
            Text(log.opponent)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(log.ftm >= 1 ? "\(log.ftm)" : "-")
                .frame(width: 30, alignment: .trailing)
            Text("P\(log.points)")
                .frame(width: 34, alignment: .trailing)
                .fontWeight(podium ? .bold : .regular)
                .foregroundStyle(podium ? brandPurple : .primary)
            Text("\(log.rebounds)")
                .frame(width: 34, alignment: .trailing)
            Text(String(format: "%.1f", log.fantasyPoints))
                .frame(width: 44, alignment: .trailing)
                .foregroundStyle(log.fantasyPoints >= 50 ? brandPurple : .primary)
                .fontWeight(log.fantasyPoints >= 50 ? .semibold : .regular)
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(log.fantasyPoints >= 60 ? brandPurple.opacity(0.06) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Data Loading

    // MARK: - Football (NFL/CFB)
    // Field mapping from parseFootballGameLog: points=passYds,
    // rebounds=passTD, assists=INT, steals=rushYds, blocks=rushTD,
    // turnovers=REC, fgm=recYds, fga=recTD.

    private var footballAveragesCard: some View {
        let count = Double(max(gameLogs.count, 1))
        let passYds = gameLogs.reduce(0.0) { $0 + Double($1.points) } / count
        let rushYds = gameLogs.reduce(0.0) { $0 + Double($1.steals) } / count
        let recYds = gameLogs.reduce(0.0) { $0 + Double($1.fgm) } / count
        let recs = gameLogs.reduce(0.0) { $0 + Double($1.turnovers) } / count
        let passTDs = gameLogs.reduce(0.0) { $0 + Double($1.rebounds) } / count
        let rushTDs = gameLogs.reduce(0.0) { $0 + Double($1.blocks) } / count
        let recTDs = gameLogs.reduce(0.0) { $0 + Double($1.fga) } / count
        let fpts = gameLogs.reduce(0.0) { $0 + $1.fantasyPoints } / count
        return VStack(alignment: .leading, spacing: 12) {
            Text("Last \(gameLogs.count) Games Avg")
                .font(.headline)
            HStack(spacing: 0) {
                if isKicker {
                    // Kicker fields: points=FGM, rebounds=FGA, assists=XPM, blocks=40–49, turnovers=50+
                    let fgm = gameLogs.reduce(0.0) { $0 + Double($1.points) } / count
                    let fga = gameLogs.reduce(0.0) { $0 + Double($1.rebounds) } / count
                    let xpm = gameLogs.reduce(0.0) { $0 + Double($1.assists) } / count
                    let long = gameLogs.reduce(0.0) { $0 + Double($1.blocks + $1.turnovers) } / count
                    avgStat(label: "FGM", value: String(format: "%.1f", fgm))
                    avgStat(label: "FGA", value: String(format: "%.1f", fga))
                    avgStat(label: "40+", value: String(format: "%.1f", long))
                    avgStat(label: "XP", value: String(format: "%.1f", xpm))
                } else if isDST {
                    // DST fields: steals=SACK, blocks=INT, turnovers=FR, fgm=TD, fta=PA
                    let sacks = gameLogs.reduce(0.0) { $0 + Double($1.steals) } / count
                    let ints = gameLogs.reduce(0.0) { $0 + Double($1.blocks) } / count
                    let fr = gameLogs.reduce(0.0) { $0 + Double($1.turnovers) } / count
                    let tds = gameLogs.reduce(0.0) { $0 + Double($1.fgm) } / count
                    let pa = gameLogs.reduce(0.0) { $0 + Double($1.fta) } / count
                    avgStat(label: "SACK", value: String(format: "%.1f", sacks))
                    avgStat(label: "INT", value: String(format: "%.1f", ints))
                    avgStat(label: "FR", value: String(format: "%.1f", fr))
                    avgStat(label: "TD", value: String(format: "%.1f", tds))
                    avgStat(label: "PA", value: String(format: "%.0f", pa))
                } else if isQB {
                    avgStat(label: "PaYD", value: String(format: "%.0f", passYds))
                    avgStat(label: "PaTD", value: String(format: "%.1f", passTDs))
                    avgStat(label: "RuYD", value: String(format: "%.0f", rushYds))
                    avgStat(label: "RuTD", value: String(format: "%.1f", rushTDs))
                } else {
                    avgStat(label: "RuYD", value: String(format: "%.0f", rushYds))
                    avgStat(label: "RuTD", value: String(format: "%.1f", rushTDs))
                    avgStat(label: "REC", value: String(format: "%.1f", recs))
                    avgStat(label: "ReYD", value: String(format: "%.0f", recYds))
                    avgStat(label: "ReTD", value: String(format: "%.1f", recTDs))
                }
                avgStat(label: "FPTS", value: String(format: "%.1f", fpts), highlight: true)
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.05), radius: 6, y: 3)
    }

    private var footballGameLogSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            gameLogHeader

            if isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 24)
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                HStack(spacing: 0) {
                    Text("DATE").frame(width: 40, alignment: .leading)
                    Text("OPP").frame(width: 52, alignment: .leading)
                    Spacer()
                    if isKicker {
                        Text("FG").frame(width: 44, alignment: .trailing)
                        Text("40+").frame(width: 32, alignment: .trailing)
                        Text("50+").frame(width: 32, alignment: .trailing)
                        Text("LNG").frame(width: 34, alignment: .trailing)
                        Text("XP").frame(width: 44, alignment: .trailing)
                    } else if isDST {
                        Text("SACK").frame(width: 36, alignment: .trailing)
                        Text("INT").frame(width: 28, alignment: .trailing)
                        Text("FR").frame(width: 28, alignment: .trailing)
                        Text("TD").frame(width: 28, alignment: .trailing)
                        Text("SAF").frame(width: 30, alignment: .trailing)
                        Text("PA").frame(width: 30, alignment: .trailing)
                    } else if isQB {
                        Text("PaYD").frame(width: 40, alignment: .trailing)
                        Text("PaTD").frame(width: 34, alignment: .trailing)
                        Text("INT").frame(width: 26, alignment: .trailing)
                        Text("RuYD").frame(width: 36, alignment: .trailing)
                        Text("RuTD").frame(width: 34, alignment: .trailing)
                    } else {
                        // Carries next to rushing yards — volume is the read
                        // yardage alone hides (14 for 40 vs 4 for 40).
                        Text("CAR").frame(width: 28, alignment: .trailing)
                        Text("RuYD").frame(width: 36, alignment: .trailing)
                        Text("RuTD").frame(width: 34, alignment: .trailing)
                        Text("REC").frame(width: 28, alignment: .trailing)
                        Text("ReYD").frame(width: 36, alignment: .trailing)
                        Text("ReTD").frame(width: 34, alignment: .trailing)
                    }
                    Text("FPTS").frame(width: 44, alignment: .trailing)
                }
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)

                ForEach(gameLogs) { log in
                    let isLiveRow = (log.extraStats?["_LIVE"] ?? 0) == 1
                    HStack(spacing: 0) {
                        Text(log.date)
                            .font(.caption.weight(isLiveRow ? .bold : .regular))
                            .foregroundStyle(isLiveRow ? Color.red : Color.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .frame(width: 40, alignment: .leading)
                        Text(log.opponent)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .frame(width: 52, alignment: .leading)
                        Spacer()
                        if isKicker {
                            Text("\(log.points)/\(log.rebounds)").frame(width: 44, alignment: .trailing)
                            Text("\(log.blocks)").frame(width: 32, alignment: .trailing)
                            Text("\(log.turnovers)").frame(width: 32, alignment: .trailing)
                            Text(log.fgm > 0 ? "\(log.fgm)" : "-").frame(width: 34, alignment: .trailing)
                            Text("\(log.assists)/\(log.steals)").frame(width: 44, alignment: .trailing)
                        } else if isDST {
                            Text("\(log.steals)").frame(width: 36, alignment: .trailing)
                            Text("\(log.blocks)").frame(width: 28, alignment: .trailing)
                            Text("\(log.turnovers)").frame(width: 28, alignment: .trailing)
                            Text("\(log.fgm)").frame(width: 28, alignment: .trailing)
                            Text("\(log.fga)").frame(width: 30, alignment: .trailing)
                            Text("\(log.fta)").frame(width: 30, alignment: .trailing)
                        } else if isQB {
                            Text("\(log.points)").frame(width: 40, alignment: .trailing)
                            Text("\(log.rebounds)").frame(width: 34, alignment: .trailing)
                            Text("\(log.assists)").frame(width: 26, alignment: .trailing)
                            Text("\(log.steals)").frame(width: 36, alignment: .trailing)
                            Text("\(log.blocks)").frame(width: 34, alignment: .trailing)
                        } else {
                            Text("\(log.extraStats?["CAR"] ?? 0)").frame(width: 28, alignment: .trailing)
                            Text("\(log.steals)").frame(width: 36, alignment: .trailing)
                            Text("\(log.blocks)").frame(width: 34, alignment: .trailing)
                            Text("\(log.turnovers)").frame(width: 28, alignment: .trailing)
                            Text("\(log.fgm)").frame(width: 36, alignment: .trailing)
                            Text("\(log.fga)").frame(width: 34, alignment: .trailing)
                        }
                        Text(String(format: "%.1f", log.fantasyPoints))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(brandPurple)
                            .frame(width: 44, alignment: .trailing)
                    }
                    .font(.caption.monospacedDigit())
                    .padding(.vertical, 5)
                    if log.id != gameLogs.last?.id {
                        Divider()
                    }
                }
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.05), radius: 6, y: 3)
    }

    /// ESPN athlete id for a player name via ESPN's public search.
    nonisolated static func searchESPNAthleteID(name: String, sportPrefix: String) async -> String? {
        let league: String
        switch sportPrefix {
        case "nhl": league = "l:90"
        case "nba": league = "l:46"
        case "mlb": league = "l:10"
        case "nfl": league = "l:28"
        default: return nil
        }
        var comps = URLComponents(string: "https://site.web.api.espn.com/apis/search/v2")
        comps?.queryItems = [URLQueryItem(name: "query", value: name), URLQueryItem(name: "limit", value: "5"), URLQueryItem(name: "type", value: "player")]
        guard let url = comps?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        for group in (json["results"] as? [[String: Any]]) ?? [] {
            for item in (group["contents"] as? [[String: Any]]) ?? [] {
                // uid "s:70~l:90~a:3101"
                guard let uid = item["uid"] as? String, uid.contains("~\(league)~"),
                      let a = uid.range(of: "~a:") else { continue }
                return String(uid[a.upperBound...])
            }
        }
        return nil
    }

    private func loadGameLogs() async {
        isLoading = true
        errorMessage = nil
        let provider = ESPNPlayerGameLogProvider()
        let season: Int? = supportsSeasonToggle
            ? (showLastSeason ? currentSeasonYear - 1 : currentSeasonYear)
            : nil
        do {
            let logID = resolvedLogID ?? player.id
            gameLogs = try await provider.fetchGameLog(playerID: logID, position: player.position, season: season)
            if gameLogs.isEmpty, resolvedLogID == nil,
               let espnID = await Self.searchESPNAthleteID(name: player.name, sportPrefix: String(player.id.prefix { $0 != "-" })),
               "\(player.id.prefix { $0 != "-" })-\(espnID)" != player.id {
                let id = "\(player.id.prefix { $0 != "-" })-\(espnID)"
                resolvedLogID = id
                print("[GameLog] \(player.name): \(player.id) empty — retrying as \(id)")
                gameLogs = try await provider.fetchGameLog(playerID: id, position: player.position, season: season)
            }
            let fetchID = resolvedLogID ?? player.id
            if gameLogs.isEmpty, supportsSeasonToggle, !showLastSeason, !autoFellBack {
                // Nothing this season yet (preseason, or ESPN hasn't posted
                // the first game) — show last season once, and flip the
                // toggle so it's obvious which year is on screen.
                autoFellBack = true
                let lastSeason = try await provider.fetchGameLog(playerID: fetchID, position: player.position, season: currentSeasonYear - 1)
                if !lastSeason.isEmpty {
                    gameLogs = lastSeason
                    showLastSeason = true
                }
            }
            if gameLogs.isEmpty {
                errorMessage = "No game log data found for this player."
            }
        } catch {
            errorMessage = "Unable to load game stats."
        }
        isLoading = false
    }

    private func formatted(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private func injuryColor(for status: String) -> Color {
        switch status {
        case "O", "IL10", "IL15", "IL60": return .red
        case "D": return .red.opacity(0.8)
        case "Q": return .orange
        case "GTD": return .orange
        case "P": return .green
        default: return .gray
        }
    }
}
