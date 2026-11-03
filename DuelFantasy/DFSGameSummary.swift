import SwiftUI

/// A real game's score and clock, separate from an entry's fantasy points.
struct DFSGameSummary {
    let awayTeam: String
    let homeTeam: String
    let state: String
    let status: String
    let isPostponed: Bool
    let awayScore: Int?
    let homeScore: Int?
    let team: String

    init?(info: DFSGameLiveInfo?, game: DFSSlateGame?, team: String? = nil,
          fallbackStatus: String? = nil, fallbackFinal: Bool = false) {
        // Never combine a clock from one event with another event's matchup.
        let info = game == nil || info?.id == game?.id ? info : nil
        let fallback = fallbackStatus?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard info != nil || game != nil || !fallback.isEmpty else { return nil }
        awayTeam = (info?.awayTeam ?? game?.awayTeam ?? "").uppercased()
        homeTeam = (info?.homeTeam ?? game?.homeTeam ?? "").uppercased()
        self.team = (team ?? "").uppercased()
        isPostponed = info?.isPostponed == true
        state = info?.state ?? (fallbackFinal ? "post" : game?.state ?? "pre")
        if isPostponed { status = "PPD" }
        else if let info, state != "pre" { status = info.displayStatus }
        else if state == "post" || fallbackFinal { status = "Final" }
        else if !fallback.isEmpty { status = fallback }
        else if state == "pre", let game { status = game.startTime.formatted(.dateTime.weekday(.abbreviated).hour().minute()) }
        else { status = state == "post" ? "Final" : state == "in" ? "Live" : "Upcoming" }
        // Restored standings can contain a synthetic Final/0–0 marker. It
        // confirms completion, but it is not an actual game score.
        let placeholder = info?.clock == "Final" && info?.awayScore == 0 && info?.homeScore == 0
        let hasScore = !isPostponed && !placeholder && (state == "in" || state == "post")
        awayScore = hasScore ? info?.awayScore : nil
        homeScore = hasScore ? info?.homeScore : nil
    }

    var hasKnownSide: Bool { !team.isEmpty && (team == awayTeam || team == homeTeam) }
    var isHome: Bool { hasKnownSide && team == homeTeam }
    var opponent: String { isHome ? awayTeam : homeTeam }
    var matchup: String {
        guard !awayTeam.isEmpty, !homeTeam.isEmpty else { return "" }
        return hasKnownSide ? "\(team)\(isHome ? " vs " : " @ ")\(opponent)" : "\(awayTeam) @ \(homeTeam)"
    }
    var score: String? {
        guard let awayScore, let homeScore else { return nil }
        return isHome ? "\(homeScore)-\(awayScore)" : "\(awayScore)-\(homeScore)"
    }
    var result: String? {
        guard state == "post", hasKnownSide, let awayScore, let homeScore else { return nil }
        let own = isHome ? homeScore : awayScore, other = isHome ? awayScore : homeScore
        return own > other ? "W" : own < other ? "L" : "T"
    }
    var statusAndScore: String { [status, result, score].compactMap { $0 }.joined(separator: " ") }
    var scoreboard: String {
        guard let awayScore, let homeScore else { return matchup }
        return "\(awayTeam) \(awayScore) – \(homeTeam) \(homeScore)"
    }
}

extension DFSViewModel {
    var showsTeamGameScores: Bool { !["PGA", "NASCAR", "UFC"].contains(sport) }

    /// Restored cards can retain only the contest ID, without a gameID field.
    func singleGameID(for tournament: DFSTournament) -> String? {
        guard tournament.isSingleGame else { return nil }
        if let gameID = tournament.gameID { return gameID }
        else if let range = tournament.id.range(of: "-sg-") {
            // Restored My Contests cards may only have their persisted ID.
            // Strip the instance and field-size suffix, preserving the event.
            var suffix = String(tournament.id[range.upperBound...])
            if let instance = suffix.range(of: #"-i\d+$"#, options: .regularExpression) { suffix.removeSubrange(instance) }
            guard let lastDash = suffix.lastIndex(of: "-") else { return nil }
            return String(suffix[..<lastDash])
        } else { return nil }
    }

    func gameSummary(for tournament: DFSTournament) -> DFSGameSummary? {
        guard showsTeamGameScores, let id = singleGameID(for: tournament) else { return nil }
        return DFSGameSummary(info: liveGameInfo[id], game: slateGames.first { $0.id == id })
    }

    func gameSummary(for player: DFSPlayer) -> DFSGameSummary? {
        guard showsTeamGameScores else { return nil }
        let candidate = livePlayerStats[player.id]
        let id = player.gameID ?? candidate?.gameID ?? (tournament?.isSingleGame == true ? tournament?.gameID : nil)
        let stats = candidate?.gameID == nil || candidate?.gameID == id ? candidate : nil
        return DFSGameSummary(info: id.flatMap { liveGameInfo[$0] }, game: slateGames.first { $0.id == id },
                              team: player.team, fallbackStatus: stats?.gameStatus, fallbackFinal: stats?.gameFinal == true)
    }
}

struct DFSGameScoreboard: View {
    let summary: DFSGameSummary
    var isHero = false

    private var statusColor: Color {
        if isHero { return .white.opacity(0.85) }
        return summary.isPostponed ? .orange : summary.state == "in" ? .red : summary.state == "post" ? .green : .secondary
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                score
                Spacer(minLength: 4)
                clock
            }
            VStack(alignment: .leading, spacing: 6) { score; clock }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(isHero ? Color.white.opacity(0.1) : Color.chip.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Game: \(summary.scoreboard). \(summary.status)")
        .accessibilityIdentifier("dfs-game-scoreboard")
    }

    private var score: some View {
        Text(summary.scoreboard).font(isHero ? .subheadline.weight(.bold) : .caption.weight(.bold))
            .monospacedDigit().foregroundStyle(isHero ? .white : .primary)
            .fixedSize(horizontal: false, vertical: true)
    }
    private var clock: some View {
        HStack(spacing: 5) {
            if summary.state == "in", !summary.isPostponed {
                Circle().fill(isHero ? DuelStyle.lime : .red).frame(width: 5, height: 5)
            }
            Text(summary.status).font(.caption2.weight(.semibold)).monospacedDigit()
        }
        .foregroundStyle(statusColor).fixedSize()
    }
}
