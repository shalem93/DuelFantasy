import SwiftUI

/// Identifies a tapped Best Ball player for the game-log sheet. The
/// playerID is the prefixed DFS-style id ("nfl-4262921") that both
/// `BestBallPlayer.id` and `BestBallPick.playerID` already carry.
struct BBPlayerRef: Identifiable, Hashable {
    let playerID: String
    let name: String
    let team: String
    let position: String
    var id: String { playerID }
}

/// Player card with this season's and last season's game logs plus
/// fantasy-point totals, scored with the Best Ball scoring model for
/// NFL/CFB. Presented from the draft board, the draft roster/inspect
/// sheets, and the post-draft roster view.
struct BestBallPlayerDetailSheet: View {
    /// League view model (sport + bye labels). nil when opened from the
    /// NFL Best Ball Tournament builder, which has no league.
    var viewModel: BestBallViewModel?
    let player: BBPlayerRef
    /// Sport when there's no league view model.
    var sportOverride: String? = nil
    /// Non-nil when opened from the draft board while drafting is
    /// possible — renders a Draft button pinned to the bottom.
    var onDraft: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var logsBySeason: [Int: [DFSPlayerGameLog]] = [:]
    @State private var selectedSeason: Int = 0
    @State private var isLoading = true
    @State private var newsItems: [ESPNPlayerNews] = []

    private var brandPurple: Color {
        Color(red: 0.48, green: 0.23, blue: 0.93)
    }

    private var sport: String { sportOverride ?? viewModel?.currentLeague?.sport ?? "NFL" }

    /// [thisSeason, lastSeason] in ESPN season-year terms.
    private var seasons: [Int] {
        let current = Self.currentSeason(for: sport)
        return [current, current - 1]
    }

    /// ESPN's season year for "this season": NFL/CFB roll in March
    /// (Jan/Feb still belong to the prior season), NBA uses the year the
    /// season ends, MLB is the calendar year.
    static func currentSeason(for sport: String) -> Int {
        let now = Date()
        let year = Calendar.current.component(.year, from: now)
        let month = Calendar.current.component(.month, from: now)
        switch sport {
        case "NFL", "CFB": return month <= 2 ? year - 1 : year
        // NBA/NHL seasons are keyed by the year they END, and both roll
        // over in the autumn (Oct/Sep respectively).
        case "NBA": return month >= 10 ? year + 1 : year
        case "NHL": return month >= 9 ? year + 1 : year
        case "EPL": return month >= 7 ? year : year - 1   // labeled by August start year
        default: return year
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    header
                    if !newsItems.isEmpty {
                        PlayerNewsCard(items: newsItems)
                    }
                    if !isLoading, !selectedLogs.isEmpty {
                        averagesCard(selectedLogs)
                    }
                    gameLogCard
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
            .safeAreaInset(edge: .bottom) {
                if let onDraft {
                    Button {
                        Haptics.medium()
                        onDraft()
                        dismiss()
                    } label: {
                        Text("Draft \(player.name)")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(brandPurple)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial)
                }
            }
            .navigationTitle(player.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                newsItems = await ESPNPlayerGameLogProvider().fetchPlayerNotes(playerID: player.playerID)
            }
            .task {
                selectedSeason = seasons[0]
                let provider = ESPNPlayerGameLogProvider()
                var loaded: [Int: [DFSPlayerGameLog]] = [:]
                for season in seasons {
                    // A 40-game cap silently truncated an 82-game NHL/NBA
                    // season to its last few months, which read as "the log
                    // is only showing part of the year".
                    let logLimit: Int = {
                        switch sport {
                        case "NBA", "NHL": return 90
                        case "MLB": return 170
                        case "NFL", "CFB": return 25
                        default: return 45
                        }
                    }()
                    let logs = (try? await provider.fetchGameLog(
                        playerID: player.playerID, position: player.position,
                        limit: logLimit, season: season
                    )) ?? []
                    loaded[season] = logs
                }
                logsBySeason = loaded
                // Land on the season that actually has games (preseason
                // opens on last year's log instead of an empty screen).
                if loaded[seasons[0]]?.isEmpty != false,
                   loaded[seasons[1]]?.isEmpty == false {
                    selectedSeason = seasons[1]
                }
                isLoading = false
            }
        }
        .presentationDetents([.large])
    }

    private var selectedLogs: [DFSPlayerGameLog] { logsBySeason[selectedSeason] ?? [] }

    // MARK: - Header

    private var header: some View {
        let logs = selectedLogs
        let total = logs.reduce(0.0) { $0 + fantasyPoints($1) }
        let bye = viewModel?.byeLabel(forTeam: player.team)
        return VStack(spacing: 14) {
            HStack(spacing: 16) {
                Text(player.position)
                    .font(.system(size: player.position.count > 2 ? 15 : 20, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(brandPurple)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(player.name)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text("\(player.team) • \(player.position)\(bye.map { " • Bye \($0)" } ?? "")")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                }
                Spacer()
            }
            HStack(spacing: 20) {
                headerStat("GP", isLoading ? "–" : "\(logs.count)", highlight: false)
                headerStat("TOTAL", isLoading ? "–" : String(format: "%.1f", total), highlight: true)
                headerStat("AVG", isLoading || logs.isEmpty ? "–" : String(format: "%.1f", total / Double(logs.count)), highlight: true)
                Spacer()
                Text(seasonLabel(selectedSeason))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.6))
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

    private func headerStat(_ label: String, _ value: String, highlight: Bool) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.6))
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(highlight ? Color(red: 0.70, green: 0.58, blue: 1.0) : .white)
        }
    }

    // MARK: - Averages

    private func averagesCard(_ logs: [DFSPlayerGameLog]) -> some View {
        let count = Double(logs.count)
        let cols = averageColumns
        let fpts = logs.reduce(0.0) { $0 + fantasyPoints($1) } / count
        return VStack(alignment: .leading, spacing: 12) {
            Text("Season Averages")
                .font(.headline)
            HStack(spacing: 0) {
                ForEach(cols, id: \.label) { col in
                    let avg = logs.reduce(0.0) { $0 + col.value($1) } / count
                    avgStat(col.label, String(format: col.decimals ? "%.1f" : "%.0f", avg))
                    Spacer(minLength: 0)
                }
                avgStat("FPTS", String(format: "%.1f", fpts), highlight: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.05), radius: 6, y: 3)
    }

    private func avgStat(_ label: String, _ value: String, highlight: Bool = false) -> some View {
        VStack(spacing: 4) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(highlight ? brandPurple : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(minWidth: 52)
    }

    // MARK: - Game Log

    private var gameLogCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Game Log")
                    .font(.headline)
                Spacer()
                Picker("Season", selection: $selectedSeason) {
                    ForEach(seasons, id: \.self) { season in
                        Text(seasonLabel(season)).tag(season)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: sport == "NBA" || sport == "NHL" || sport == "EPL" ? 180 : 140)
            }

            if isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 24)
            } else if selectedLogs.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("No games in \(seasonLabel(selectedSeason))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                let cols = logColumns
                HStack(spacing: 0) {
                    Text("DATE").frame(width: 40, alignment: .leading)
                    Text("OPP").frame(width: 52, alignment: .leading)
                    Spacer(minLength: 0)
                    ForEach(cols, id: \.label) { col in
                        Text(col.label).frame(width: col.width, alignment: .trailing)
                    }
                    Text("FPTS").frame(width: 44, alignment: .trailing)
                }
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)

                let logs = selectedLogs
                LazyVStack(spacing: 0) {
                    ForEach(logs) { log in
                        let pts = fantasyPoints(log)
                        HStack(spacing: 0) {
                            Text(log.date)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .frame(width: 40, alignment: .leading)
                            Text(log.opponent)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(width: 52, alignment: .leading)
                            Spacer(minLength: 0)
                            ForEach(cols, id: \.label) { col in
                                Text(col.text(log))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                    .frame(width: col.width, alignment: .trailing)
                            }
                            Text(String(format: "%.1f", pts))
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(brandPurple)
                                .frame(width: 44, alignment: .trailing)
                        }
                        .font(.caption.monospacedDigit())
                        .padding(.vertical, 6)
                        // No room for a fumbles column next to six football
                        // stats — a note under the game instead.
                        if isFootball, fumbles(log) > 0 {
                            Text("\(fumbles(log)) fumble\(fumbles(log) == 1 ? "" : "s") lost")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 40)
                                .padding(.top, -4)
                                .padding(.bottom, 4)
                        }
                        if log.id != logs.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.05), radius: 6, y: 3)
    }

    // MARK: - Columns

    /// One stat column in the game log. `value` feeds the season averages;
    /// `text` overrides the cell (IP strings, W/L marks, FG-style splits).
    private struct StatColumn {
        let label: String
        var width: CGFloat = 32
        var decimals = true
        let value: (DFSPlayerGameLog) -> Double
        var display: ((DFSPlayerGameLog) -> String)? = nil
        func text(_ g: DFSPlayerGameLog) -> String { display?(g) ?? "\(Int(value(g)))" }
    }

    private var isFootball: Bool { sport == "NFL" || sport == "CFB" }
    private var isMLBPitcher: Bool { sport == "MLB" && ["SP", "RP", "P"].contains(player.position.uppercased()) }
    private var isGoalie: Bool { sport == "NHL" && player.position.uppercased() == "G" }
    private var isKeeper: Bool { sport == "EPL" && player.position.uppercased() == "GK" }

    /// Lost fumbles: ESPN's log has none, so the league's box-score count
    /// fills the current week's game (see `leagueWeekPoints`).
    private func fumbles(_ g: DFSPlayerGameLog) -> Int {
        if let lw = leagueWeekPoints, isInLeagueWeek(g), lw.fumbles > 0 { return lw.fumbles }
        return g.threePM
    }

    /// Field mappings per sport are documented on `fantasyPoints`/the
    /// provider parsers (football: points=PaYd, rebounds=PaTD, assists=INT,
    /// steals=RuYd, blocks=RuTD, turnovers=REC, fgm=ReYd, fga=ReTD).
    private var logColumns: [StatColumn] {
        switch sport {
        case "NFL", "CFB":
            if player.position.uppercased() == "QB" {
                return [
                    StatColumn(label: "PaYD", width: 40, value: { Double($0.points) }),
                    StatColumn(label: "PaTD", width: 34, value: { Double($0.rebounds) }),
                    StatColumn(label: "INT", width: 26, value: { Double($0.assists) }),
                    StatColumn(label: "RuYD", width: 36, value: { Double($0.steals) }),
                    StatColumn(label: "RuTD", width: 34, value: { Double($0.blocks) })
                ]
            }
            return [
                    StatColumn(label: "CAR", width: 28, value: { Double($0.extraStats?["CAR"] ?? 0) }),
                    StatColumn(label: "RuYD", width: 36, value: { Double($0.steals) }),
                    StatColumn(label: "RuTD", width: 32, value: { Double($0.blocks) }),
                    StatColumn(label: "REC", width: 28, value: { Double($0.turnovers) }),
                    StatColumn(label: "ReYD", width: 36, value: { Double($0.fgm) }),
                    StatColumn(label: "ReTD", width: 32, value: { Double($0.fga) })
            ]
        case "NBA":
            return [
                StatColumn(label: "MIN", width: 32, value: { Double($0.minutes) ?? 0 }, display: { $0.minutes }),
                StatColumn(label: "PTS", value: { Double($0.points) }),
                StatColumn(label: "REB", value: { Double($0.rebounds) }),
                StatColumn(label: "AST", value: { Double($0.assists) }),
                StatColumn(label: "STL", width: 28, value: { Double($0.steals) }),
                StatColumn(label: "BLK", width: 28, value: { Double($0.blocks) })
            ]
        case "MLB":
            // parseMLBGameLog — pitchers: minutes=IP, points=K, rebounds=ER,
            // assists=decision (1 W / -1 L), steals=H, blocks=BB. Batters:
            // minutes=AB, points=H, rebounds=HR, assists=RBI, steals=R,
            // blocks=BB, turnovers=SO, fgm=SB.
            if isMLBPitcher {
                return [
                    StatColumn(label: "IP", width: 32, value: { Double($0.minutes) ?? 0 }, display: { $0.minutes }),
                    StatColumn(label: "H", width: 26, value: { Double($0.steals) }),
                    StatColumn(label: "ER", width: 26, value: { Double($0.rebounds) }),
                    StatColumn(label: "BB", width: 26, value: { Double($0.blocks) }),
                    StatColumn(label: "K", width: 26, value: { Double($0.points) }),
                    StatColumn(label: "DEC", width: 30, value: { $0.assists == 1 ? 1 : 0 },
                               display: { $0.assists == 1 ? "W" : $0.assists == -1 ? "L" : "-" })
                ]
            }
            return [
                StatColumn(label: "AB", width: 26, value: { Double($0.minutes) ?? 0 }, display: { $0.minutes }),
                StatColumn(label: "H", width: 24, value: { Double($0.points) }),
                StatColumn(label: "HR", width: 26, value: { Double($0.rebounds) }),
                StatColumn(label: "RBI", width: 28, value: { Double($0.assists) }),
                StatColumn(label: "R", width: 24, value: { Double($0.steals) }),
                StatColumn(label: "BB", width: 26, value: { Double($0.blocks) }),
                StatColumn(label: "SB", width: 26, value: { Double($0.fgm) })
            ]
        case "NHL":
            // parseNHLGameLog — goalies: points=SV, rebounds=GA, assists=W,
            // steals=SO; skaters: points=G, rebounds=A, assists=SOG,
            // blocks=PP pts.
            if isGoalie {
                return [
                    StatColumn(label: "SV", width: 32, value: { Double($0.points) }),
                    StatColumn(label: "GA", width: 28, value: { Double($0.rebounds) }),
                    StatColumn(label: "W", width: 26, value: { Double($0.assists) },
                               display: { $0.assists == 1 ? "W" : "-" }),
                    StatColumn(label: "SO", width: 26, value: { Double($0.steals) },
                               display: { $0.steals == 1 ? "SO" : "-" })
                ]
            }
            return [
                StatColumn(label: "G", width: 28, value: { Double($0.points) }),
                StatColumn(label: "A", width: 28, value: { Double($0.rebounds) }),
                StatColumn(label: "PTS", width: 30, value: { Double($0.points + $0.rebounds) }),
                StatColumn(label: "SOG", width: 32, value: { Double($0.assists) }),
                StatColumn(label: "PPP", width: 30, value: { Double($0.blocks) })
            ]
        case "EPL":
            // Soccer: points=G, assists=A, rebounds=SOT, turnovers=SH,
            // blocks=SV, ftm=clean sheet; extras carry TKL/GA/etc.
            if isKeeper {
                return [
                    StatColumn(label: "SV", width: 30, value: { Double($0.blocks) }),
                    StatColumn(label: "GA", width: 28, value: { Double($0.extraStats?["GA"] ?? 0) }),
                    StatColumn(label: "CS", width: 28, value: { Double($0.ftm) },
                               display: { $0.ftm > 0 ? "CS" : "-" }),
                    StatColumn(label: "W", width: 24, value: { Double($0.extraStats?["W"] ?? 0) },
                               display: { $0.extraStats?["W"] == 1 ? "W" : "-" })
                ]
            }
            return [
                StatColumn(label: "G", width: 24, value: { Double($0.points) }),
                StatColumn(label: "A", width: 24, value: { Double($0.assists) }),
                StatColumn(label: "SH", width: 26, value: { Double($0.turnovers) }),
                StatColumn(label: "SOT", width: 30, value: { Double($0.rebounds) }),
                StatColumn(label: "TKL", width: 30, value: { Double($0.extraStats?["TKL"] ?? 0) }),
                StatColumn(label: "CRS", width: 30, value: { Double($0.extraStats?["CRS"] ?? 0) })
            ]
        default:
            return []
        }
    }

    /// The four-ish headline stats the averages card shows.
    private var averageColumns: [StatColumn] {
        let all = logColumns
        let pick: [String]
        switch sport {
        case "NFL", "CFB":
            pick = player.position.uppercased() == "QB"
                ? ["PaYD", "PaTD", "RuYD", "RuTD"]
                : (player.position.uppercased() == "RB" ? ["CAR", "RuYD", "REC", "ReYD"] : ["REC", "ReYD", "ReTD", "RuYD"])
        case "NBA": pick = ["PTS", "REB", "AST"]
        case "MLB": pick = isMLBPitcher ? ["IP", "K", "ER"] : ["H", "HR", "RBI", "R"]
        case "NHL": pick = isGoalie ? ["SV", "GA"] : ["G", "A", "SOG"]
        case "EPL": pick = isKeeper ? ["SV", "GA"] : ["G", "A", "SOT"]
        default: pick = []
        }
        let wholeNumbers: Set<String> = ["PaYD", "RuYD", "ReYD"]
        return pick.compactMap { label in
            guard var col = all.first(where: { $0.label == label }) else { return nil }
            col.decimals = !wholeNumbers.contains(label)
            return col
        }
    }

    // MARK: - Scoring & Stat Lines

    /// Best Ball fantasy points for a game. Football recomputes with the
    /// app's scoring model (the provider's stored value is DK-scored with
    /// yardage bonuses); other sports use the provider's value.
    /// The league's own scored points for this player in the current week
    /// (from the persisted/live weekly rows), plus lost fumbles. ESPN's
    /// game-log feed carries no fumble data, so the card showed 18.9 where
    /// the roster (box-score parser, -2 per lost fumble) showed 16.9 — for
    /// the current week's game the card defers to the league's number.
    private var leagueWeekPoints: (week: Int, points: Double, fumbles: Int)? {
        guard let rows = viewModel?.weeklyScores else { return nil }
        let mine = rows.filter { $0.playerPoints[player.playerID] != nil }
        guard let latest = mine.max(by: { $0.week < $1.week }),
              let pts = latest.playerPoints[player.playerID] else { return nil }
        let fum = Int(latest.playerStats[player.playerID]?["FUM"] ?? 0)
        return (latest.week, pts, fum)
    }

    /// Games this player has in the league's current week, across loaded logs.
    private var leagueWeekGameCount: Int {
        logsBySeason.values.joined().filter { isInLeagueWeek($0) }.count
    }

    private func isInLeagueWeek(_ g: DFSPlayerGameLog) -> Bool {
        guard let lw = leagueWeekPoints else { return false }
        let (start, end) = BestBallSeasonHelper.weekDateRange(sport: sport, week: lw.week)
        let endPlusDay = Calendar.current.date(byAdding: .day, value: 1, to: end) ?? end
        return g.sortDate >= start && g.sortDate <= endPlusDay
    }

    private func fantasyPoints(_ g: DFSPlayerGameLog) -> Double {
        // The league's number is a WEEK total. It can stand in for a game only
        // when that game is the player's only one that week (football); NHL/NBA
        // play several, and every game in the week was showing the week total
        // (Pettersson: 37.1 on both 9/29 and 10/1).
        if let lw = leagueWeekPoints, isInLeagueWeek(g), leagueWeekGameCount == 1 { return lw.points }
        switch sport {
        case "NFL", "CFB":
            // Football field mapping in DFSPlayerGameLog:
            // points=passYds rebounds=passTD assists=INT steals=rushYds
            // blocks=rushTD turnovers=REC fgm=recYds fga=recTD threePM=fumL
            return BestBallScoringEngine.nflFantasyPoints(
                passYds: g.points, passTD: g.rebounds, interceptions: g.assists,
                rushYds: g.steals, rushTD: g.blocks,
                recYds: g.fgm, receptions: g.turnovers, recTD: g.fga,
                fumblesLost: g.threePM
            )
        default:
            return g.fantasyPoints
        }
    }

    private func seasonLabel(_ season: Int) -> String {
        // NBA/NHL seasons span two calendar years; label as "2025-26".
        if sport == "NBA" || sport == "NHL" {
            return "\(season - 1)-\(String(season).suffix(2))"
        }
        // EPL also spans two years but is keyed by its August start year.
        if sport == "EPL" {
            return "\(season)-\(String(season + 1).suffix(2))"
        }
        return "\(season)"
    }
}
