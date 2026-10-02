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
            VStack(spacing: 0) {
                header

                Picker("Season", selection: $selectedSeason) {
                    ForEach(seasons, id: \.self) { season in
                        Text(seasonLabel(season)).tag(season)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                if isLoading {
                    Spacer()
                    ProgressView("Loading game log...")
                    Spacer()
                } else {
                    let logs = logsBySeason[selectedSeason] ?? []
                    if logs.isEmpty {
                        Spacer()
                        VStack(spacing: 8) {
                            Image(systemName: "calendar.badge.clock")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text("No games in \(seasonLabel(selectedSeason))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    } else {
                        totalsBar(logs)
                        gameList(logs)
                    }
                }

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
                }
            }
            .navigationTitle(player.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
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

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                let bye = viewModel?.byeLabel(forTeam: player.team)
                Text("\(player.position) • \(player.team)\(bye.map { " • Bye \($0)" } ?? "")")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    // MARK: - Totals

    private func totalsBar(_ logs: [DFSPlayerGameLog]) -> some View {
        let total = logs.reduce(0.0) { $0 + fantasyPoints($1) }
        let avg = logs.isEmpty ? 0 : total / Double(logs.count)
        return HStack {
            statPill(value: "\(logs.count)", label: "Games")
            statPill(value: String(format: "%.1f", total), label: "Total Pts")
            statPill(value: String(format: "%.1f", avg), label: "Avg Pts")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func statPill(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(brandPurple)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color(.systemGray6))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Game List

    private func gameList(_ logs: [DFSPlayerGameLog]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                HStack {
                    Text("DATE")
                        .frame(width: 44, alignment: .leading)
                    Text("OPP")
                        .frame(width: 56, alignment: .leading)
                    Text("STATS")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("PTS")
                        .frame(width: 48, alignment: .trailing)
                }
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)

                Divider()

                ForEach(logs) { game in
                    HStack {
                        Text(game.date)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .leading)
                        Text(game.opponent)
                            .font(.caption)
                            .frame(width: 56, alignment: .leading)
                            .lineLimit(1)
                        Text(statLine(game))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .lineLimit(2)
                        Text(String(format: "%.1f", fantasyPoints(game)))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .frame(width: 48, alignment: .trailing)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)

                    Divider().padding(.leading, 16)
                }
            }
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

    private func statLine(_ g: DFSPlayerGameLog) -> String {
        switch sport {
        case "NFL", "CFB":
            var parts: [String] = []
            if let lw = leagueWeekPoints, isInLeagueWeek(g), lw.fumbles > 0 {
                parts.append("\(lw.fumbles) FumL")
            }
            if g.points != 0 || g.rebounds != 0 || g.assists != 0 {
                var s = "\(g.points) PaYd"
                if g.rebounds > 0 { s += ", \(g.rebounds) PaTD" }
                if g.assists > 0 { s += ", \(g.assists) INT" }
                parts.append(s)
            }
            if g.steals != 0 || g.blocks != 0 {
                var s = "\(g.steals) RuYd"
                if g.blocks > 0 { s += ", \(g.blocks) RuTD" }
                parts.append(s)
            }
            if g.turnovers != 0 || g.fgm != 0 || g.fga != 0 {
                var s = "\(g.turnovers) Rec, \(g.fgm) ReYd"
                if g.fga > 0 { s += ", \(g.fga) ReTD" }
                parts.append(s)
            }
            if g.threePM > 0 { parts.append("\(g.threePM) FumL") }
            return parts.isEmpty ? "Did not record a stat" : parts.joined(separator: " · ")
        case "NBA":
            return "\(g.points) PTS · \(g.rebounds) REB · \(g.assists) AST"
        case "EPL":
            // Soccer field mapping in DFSPlayerGameLog: points=goals,
            // rebounds=SOT, assists=assists, blocks=saves,
            // turnovers=totalShots, fgm=YC, fga=RC, ftm=cleanSheet;
            // everything else lives in extraStats (TKL/INT/CRS/SA/PAS/FD/FC).
            var parts: [String] = []
            if g.points > 0 { parts.append("\(g.points) G") }
            if g.assists > 0 { parts.append("\(g.assists) A") }
            if g.rebounds > 0 { parts.append("\(g.rebounds) SOT") }
            if g.turnovers > 0 { parts.append("\(g.turnovers) SH") }
            if g.blocks > 0 { parts.append("\(g.blocks) SV") }
            let extras = g.extraStats ?? [:]
            let isKeeper = player.position == "GK" || g.blocks > 0
            // Goalkeepers: goals against right after saves, so the line reads
            // like a keeper's box score ("4 SV · 1 GA · CS · W"). The win
            // bonus only pays keepers on DK, so only their rows show W.
            if isKeeper {
                parts.append("\(extras["GA"] ?? 0) GA")
            }
            for key in ["TKL", "INT", "CRS", "SA", "PAS", "FD", "FC"] {
                if let v = extras[key], v > 0 { parts.append("\(v) \(key)") }
            }
            // Clean sheet only pays GK (+5) and DEF (+3) — don't decorate
            // mids/forwards with a stat that isn't part of their score.
            if g.ftm > 0, isKeeper || player.position == "DEF" { parts.append("CS") }
            if isKeeper, extras["W"] == 1 { parts.append("W") }
            if g.fgm > 0 { parts.append("\(g.fgm) YC") }
            if g.fga > 0 { parts.append("\(g.fga) RC") }
            return parts.isEmpty ? "No stats" : parts.joined(separator: " · ")
        case "MLB":
            // Field mapping from parseMLBGameLog. Pitchers: minutes=IP,
            // points=K, rebounds=ER, assists=decision (1 W / -1 L),
            // steals=H, blocks=BB. Batters: minutes=AB, points=H,
            // rebounds=HR, assists=RBI, steals=R, blocks=BB, turnovers=SO,
            // fgm=SB, fga=2B, threePM=3B.
            let isPitcher = ["SP", "RP", "P"].contains(player.position.uppercased())
            if isPitcher {
                var parts = ["\(g.minutes) IP", "\(g.points) K", "\(g.rebounds) ER", "\(g.steals) H", "\(g.blocks) BB"]
                if g.assists == 1 { parts.append("W") } else if g.assists == -1 { parts.append("L") }
                return parts.joined(separator: " · ")
            }
            var parts = ["\(g.points)-\(g.minutes)"]
            if g.rebounds > 0 { parts.append("\(g.rebounds) HR") }
            if g.fga > 0 { parts.append("\(g.fga) 2B") }
            if g.threePM > 0 { parts.append("\(g.threePM) 3B") }
            if g.assists > 0 { parts.append("\(g.assists) RBI") }
            if g.steals > 0 { parts.append("\(g.steals) R") }
            if g.blocks > 0 { parts.append("\(g.blocks) BB") }
            if g.fgm > 0 { parts.append("\(g.fgm) SB") }
            if g.turnovers > 0 { parts.append("\(g.turnovers) K") }
            return parts.joined(separator: " · ")
        case "NHL":
            // parseNHLGameLog: goalies points=SV (est.), rebounds=GA,
            // assists=W, steals=SO; skaters points=G, rebounds=A,
            // assists=SOG, blocks=PP pts, turnovers=SH pts.
            if player.position.uppercased() == "G" {
                var parts = ["\(g.points) SV", "\(g.rebounds) GA"]
                if g.assists == 1 { parts.append("W") }
                if g.steals == 1 { parts.append("SO") }
                return parts.joined(separator: " · ")
            }
            var parts = ["\(g.points) G", "\(g.rebounds) A", "\(g.assists) SOG"]
            if g.blocks > 0 { parts.append("\(g.blocks) PPP") }
            return parts.joined(separator: " · ")
        default:
            return ""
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
