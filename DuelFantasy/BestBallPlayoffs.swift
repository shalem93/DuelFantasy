import Foundation

struct BestBallPlayoffFormat: Equatable {
    let qualifiers: Int
    let weeks: Int
    init(teams: Int) {
        qualifiers = teams >= 14 ? 6 : teams <= 6 ? 2 : 4
        weeks = qualifiers == 6 ? 3 : 2
    }
    func regularSeasonEnd(totalWeeks: Int) -> Int { totalWeeks - weeks }
}

/// Calendar milestones follow the league's actual bracket, including the
/// earlier quarterfinal week in leagues with 14 or more teams.
struct BestBallPlayoffTiming {
    let firstWeek: Int
    let startsOn: Date
    let previewOpensOn: Date
    let signupClosesOn: Date

    init(sport: String, teams: Int, totalWeeks: Int) {
        firstWeek = BestBallPlayoffFormat(teams: teams).regularSeasonEnd(totalWeeks: totalWeeks) + 1
        startsOn = BestBallSeasonHelper.weekDateRange(sport: sport, week: firstWeek).start
        let calendar = Calendar(identifier: .gregorian)
        previewOpensOn = calendar.date(byAdding: .day, value: -14, to: startsOn)!
        signupClosesOn = calendar.date(byAdding: .day, value: -28, to: startsOn)!
    }

    static func showsPlayoffs(for league: BestBallLeague, teams: Int? = nil, now: Date = Date()) -> Bool {
        guard league.hasPlayoffs else { return false }
        // Keep finished brackets and leagues already playing their playoffs
        // accessible, including after the sport rolls into its next season.
        let timing = Self(sport: league.sport, teams: teams ?? league.maxMembers, totalWeeks: league.totalWeeks)
        return league.status == "completed" || league.currentWeek >= timing.firstWeek || now >= timing.previewOpensOn
    }
}

/// Whole RR amounts, with largest-remainder rounding so every RR is awarded.
struct BestBallPrizePlan: Equatable {
    let pool: Int
    let regularSeason: Int
    let regularSeasonWinner: Int
    let regularSeasonPoints: Int
    let playoffPrizes: [Int]
    init(fee: Int, teams: Int, regularAwardVersion: Int = 2) {
        pool = max(0, fee) * max(0, teams)
        regularSeason = pool / 4
        // The record winner receives the odd RR when the 25% share is odd.
        regularSeasonPoints = regularAwardVersion >= 2 ? regularSeason / 2 : 0
        regularSeasonWinner = regularSeason - regularSeasonPoints
        let remainder = pool - regularSeason
        let shares = [50, 30, 20]
        var prizes = shares.map { remainder * $0 / 100 }
        let order = shares.indices.sorted {
            let a = remainder * shares[$0] % 100, b = remainder * shares[$1] % 100
            return a == b ? $0 < $1 : a > b
        }
        for index in order.prefix(remainder - prizes.reduce(0, +)) { prizes[index] += 1 }
        playoffPrizes = prizes
    }
}

struct BestBallPlayoffRecord: Codable, Equatable {
    let leagueID: String
    let seeds: [String]
    let regularSeasonWinnerID: String?
    let finalOrder: [String]?
    let memberCount: Int
    let regularEndWeek: Int
    let playoffWeeks: Int
    let completedAt: Date?
    var roundWinners: [String: String]? = nil
    var regularPointsWinnerID: String? = nil
    var regularAwardVersion: Int? = nil
    enum CodingKeys: String, CodingKey {
        case seeds
        case regularPointsWinnerID = "regular_points_winner_id"
        case regularAwardVersion = "regular_award_version"
        case roundWinners = "round_winners"
        case leagueID = "league_id", regularSeasonWinnerID = "regular_season_winner_id"
        case finalOrder = "final_order", memberCount = "member_count"
        case regularEndWeek = "regular_end_week", playoffWeeks = "playoff_weeks", completedAt = "completed_at"
    }
}

struct BestBallPlayoffRound: Identifiable, Equatable {
    let id: String
    let title: String
    let firstWeek: Int
    let lastWeek: Int
    let member1ID: String?
    let member2ID: String?
    let member1Score: Double
    let member2Score: Double
    let winnerID: String?
    var loserID: String? {
        guard let winnerID, let member1ID, let member2ID else { return nil }
        return winnerID == member1ID ? member2ID : member1ID
    }
    var weekLabel: String { firstWeek == lastWeek ? "Week \(firstWeek)" : "Weeks \(firstWeek)–\(lastWeek)" }
}

struct BestBallPlayoffSnapshot {
    let format: BestBallPlayoffFormat
    let regularEndWeek: Int
    let regularStandings: [BestBallStanding]
    let seeds: [String]
    let isSeeded: Bool
    let rounds: [BestBallPlayoffRound]
    let finalOrder: [String]?
    let regularPointsWinnerID: String?
    let regularAwardVersion: Int
    var regularSeasonWinnerID: String? { isSeeded ? seeds.first : nil }
    var isComplete: Bool { finalOrder != nil }
}

enum BestBallPlayoffs {
    static func snapshot(league: BestBallLeague, members: [BestBallMember], scores: [BestBallWeeklyScore],
                         saved: BestBallPlayoffRecord? = nil) -> BestBallPlayoffSnapshot {
        let format = BestBallPlayoffFormat(teams: members.count)
        let end = format.regularSeasonEnd(totalWeeks: league.totalWeeks)
        let ownScores = scores.filter { $0.leagueID == league.id && $0.week >= league.scoringStartWeek }
        let regular = BestBallScoringEngine.computeStandings(weeklyScores: ownScores.filter { $0.week <= end },
                                                            members: members, scoringMode: league.scoringMode)
        let memberIDs = Set(members.map(\.id))
        let frozen = saved?.seeds.filter { memberIDs.contains($0) } ?? []
        let ready = members.count >= 4 && end >= league.scoringStartWeek
            && (league.scoringStartWeek...max(league.scoringStartWeek, end)).allSatisfy { week in
                let rows = ownScores.filter { $0.week == week && $0.isFinal }
                return Set(rows.map(\.memberID)) == memberIDs
            }
        let isSeeded = frozen.count == members.count && !frozen.isEmpty || ready
        let seeds = frozen.count == members.count && !frozen.isEmpty ? frozen : regular.map(\.memberID)
        let order = Dictionary(uniqueKeysWithValues: seeds.enumerated().map { ($0.element, $0.offset) })
        func seed(_ number: Int) -> String? { isSeeded && seeds.count >= number ? seeds[number - 1] : nil }
        func round(_ id: String, _ title: String, _ first: Int, _ last: Int, _ a: String?, _ b: String?) -> BestBallPlayoffRound {
            let rows = ownScores.filter { $0.week >= first && $0.week <= last }
            func total(_ member: String?) -> Double { rows.filter { $0.memberID == member }.reduce(0) { $0 + $1.totalPoints } }
            let s1 = total(a), s2 = total(b)
            let final = a != nil && b != nil && (first...last).allSatisfy { week in
                rows.contains { $0.week == week && $0.memberID == a && $0.isFinal }
                    && rows.contains { $0.week == week && $0.memberID == b && $0.isFinal }
            }
            let winner: String?
            if let locked = saved?.roundWinners?[id], locked == a || locked == b { winner = locked }
            else if final {
                if abs(s1 - s2) < 0.000001 { winner = (order[a!] ?? Int.max) < (order[b!] ?? Int.max) ? a : b }
                else { winner = s1 > s2 ? a : b }
            } else { winner = nil }
            return .init(id: id, title: title, firstWeek: first, lastWeek: last,
                         member1ID: a, member2ID: b, member1Score: s1, member2Score: s2, winnerID: winner)
        }
        var rounds: [BestBallPlayoffRound] = []
        let final: BestBallPlayoffRound
        let bronze: BestBallPlayoffRound
        if format.qualifiers == 2 {
            final = round("final", "Championship", end + 1, league.totalWeeks, seed(1), seed(2))
            bronze = round("third", "Third-place game", end + 1, league.totalWeeks, seed(3), seed(4))
        } else {
            let semi1: BestBallPlayoffRound, semi2: BestBallPlayoffRound
            if format.qualifiers == 6 {
                let q1 = round("quarter-1", "Quarterfinal · 4 vs 5", end + 1, end + 1, seed(4), seed(5))
                let q2 = round("quarter-2", "Quarterfinal · 3 vs 6", end + 1, end + 1, seed(3), seed(6))
                rounds += [q1, q2]
                semi1 = round("semi-1", "Semifinal 1", end + 2, end + 2, seed(1), q1.winnerID)
                semi2 = round("semi-2", "Semifinal 2", end + 2, end + 2, seed(2), q2.winnerID)
            } else {
                semi1 = round("semi-1", "Semifinal · 1 vs 4", end + 1, end + 1, seed(1), seed(4))
                semi2 = round("semi-2", "Semifinal · 2 vs 3", end + 1, end + 1, seed(2), seed(3))
            }
            rounds += [semi1, semi2]
            final = round("final", "Championship", league.totalWeeks, league.totalWeeks, semi1.winnerID, semi2.winnerID)
            bronze = round("third", "Third-place game", league.totalWeeks, league.totalWeeks, semi1.loserID, semi2.loserID)
        }
        rounds += [final, bronze]
        let finalOrder: [String]?
        if let savedOrder = saved?.finalOrder, savedOrder.count == members.count { finalOrder = savedOrder }
        else if let first = final.winnerID, let second = final.loserID, let third = bronze.winnerID, let fourth = bronze.loserID {
            let places = [first, second, third, fourth]
            finalOrder = places + seeds.filter { !places.contains($0) }
        } else { finalOrder = nil }
        let displayedRegular: [BestBallStanding]
        if frozen.count == members.count && !frozen.isEmpty {
            displayedRegular = frozen.enumerated().compactMap { index, member in
                guard var standing = regular.first(where: { $0.memberID == member }) else { return nil }
                standing.rank = index + 1
                return standing
            }
        } else { displayedRegular = regular }
        let pointsLeader = displayedRegular.sorted {
            $0.totalPoints == $1.totalPoints ? $0.rank < $1.rank : $0.totalPoints > $1.totalPoints
        }.first?.memberID
        return .init(format: format, regularEndWeek: end, regularStandings: displayedRegular, seeds: seeds,
                     isSeeded: isSeeded, rounds: rounds, finalOrder: finalOrder,
                     regularPointsWinnerID: isSeeded ? (saved?.regularPointsWinnerID ?? pointsLeader) : nil,
                     regularAwardVersion: saved.map { $0.regularAwardVersion ?? 1 } ?? 2)
    }

    static func standings(league: BestBallLeague, members: [BestBallMember], scores: [BestBallWeeklyScore],
                          saved: BestBallPlayoffRecord? = nil) -> [BestBallStanding] {
        guard league.hasPlayoffs else {
            return BestBallScoringEngine.computeStandings(weeklyScores: scores, members: members, scoringMode: league.scoringMode)
        }
        let bracket = snapshot(league: league, members: members, scores: scores, saved: saved)
        guard let order = bracket.finalOrder else { return bracket.regularStandings }
        return order.enumerated().compactMap { index, member in
            guard var standing = bracket.regularStandings.first(where: { $0.memberID == member }) else { return nil }
            standing.rank = index + 1
            let all = scores.filter { $0.leagueID == league.id && $0.memberID == member }
            standing.totalPoints = all.reduce(0) { $0 + $1.totalPoints }; standing.weeksScored = all.count
            return standing
        }
    }
}
