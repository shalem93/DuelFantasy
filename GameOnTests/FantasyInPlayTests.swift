import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct FantasyInPlayTests {
    @Test func topEntryScoreMatchesRankAndWaitsForTheField() {
        let vm = BestBallTournamentViewModel()
        vm.tournament = .init(id: "test", title: "Test", season: 2026, status: "live", lockTime: .distantPast)
        func entry(_ index: Int, mine: Bool) -> BBTEntry {
            .init(id: "\(index)", userID: mine ? "user" : nil, entryName: "Team \(index)", entryNumber: index,
                  picks: [], isBot: !mine, isCurrentUser: mine)
        }
        let first = entry(1, mine: true), second = entry(2, mine: true), bot = entry(3, mine: false)
        vm.userEntries = [first, second]
        vm.standings = [.init(entry: first, totalPoints: 102, weeklyPoints: [:], rank: 3),
                        .init(entry: second, totalPoints: 182, weeklyPoints: [:], rank: 2),
                        .init(entry: bot, totalPoints: 205, weeklyPoints: [:], rank: 1)]
        #expect(FantasyTournamentSummary(tournament: vm).rank == nil)
        vm.bots = [bot]
        let summary = FantasyTournamentSummary(tournament: vm)
        #expect(summary.rank == 2)
        #expect(summary.field == 3)
        #expect(summary.score == FantasyTournamentSummary(rank: 2, field: 3, points: 182).score)
    }

    @Test func partialBoardsNeverShowAnImpossibleDenominator() {
        #expect(FantasyTournamentSummary(rank: nil, field: 10, points: nil).field == nil)
        #expect(FantasyTournamentSummary(rank: 0, field: 10, points: nil).rank == nil)
        #expect(FantasyTournamentSummary(rank: 662, field: 10, points: 0).field == nil)
        #expect(FantasyTournamentSummary(rank: 662, field: 1000, points: 0).field == 1000)
    }

    @Test(arguments: [4, 6, 8, 12, 14, 16])
    func playoffLineOnlyInCompleteRankOrder(teamCount: Int) {
        var league = BestBallMatchupTests.league()
        league.playoffVersion = 1
        let rows = (1...teamCount).map {
            BestBallStanding(id: "\($0)", leagueID: league.id, memberID: "m\($0)",
                             totalPoints: $0 == 1 ? 92 : 101, weeksScored: 1, rank: $0, wins: 0, losses: 0)
        }
        func cutoff(_ final: Bool = false, points: Bool = false, count: Int? = nil) -> Int? {
            BestBallStandingsDisplay.cutoff(league: league, members: count ?? teamCount, rows: rows,
                                           isFinal: final, byPoints: points)
        }
        #expect(cutoff() == BestBallPlayoffFormat(teams: teamCount).qualifiers)
        #expect(cutoff(true) == nil)
        #expect(cutoff(points: true) == nil)
        #expect(cutoff(count: teamCount + 1) == nil)
        #expect(BestBallStandingsDisplay.byPoints(rows).map(\.rank) == Array(2...teamCount) + [1])
        league.playoffVersion = 0
        #expect(cutoff() == nil)
    }

    @Test func weekMenuUsesTheSameBoundsAsTheArrows() {
        var league = BestBallMatchupTests.league()
        #expect(BestBallStandingsDisplay.lastBrowsableWeek(league, current: 1) == 2)
        #expect(BestBallStandingsDisplay.lastBrowsableWeek(league, current: 90) == league.totalWeeks)
        league.currentWeek = league.totalWeeks
        #expect(BestBallStandingsDisplay.lastBrowsableWeek(league, current: 1) == league.totalWeeks)
    }
}
