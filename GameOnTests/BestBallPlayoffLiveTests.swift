import Foundation
import Testing
@testable import DuelFantasy

@MainActor struct BestBallPlayoffLiveTests {
    private func setup(teams: Int = 12) -> (BestBallViewModel, PlayoffScorerStub, Date) {
        var (league, members, scores) = BestBallPlayoffTests().fixture(teams: teams, sport: "CFB")
        league.startsOn = BestBallSeasonHelper.dayKey(BestBallSeasonHelper.weekDateRange(sport: "CFB", week: 1).start)
        league.nflQbStarters = 1; league.nflRbStarters = 0; league.nflWrStarters = 0
        league.nflTeStarters = 0; league.nflFlexStarters = 0; league.nflSflexStarters = 0
        let scorer = PlayoffScorerStub()
        let vm = BestBallViewModel(scoringProvider: scorer)
        vm.currentLeague = league; vm.currentMembers = members; vm.weeklyScores = scores
        let picks = members.map { BestBallPick(id: "p-\($0.id)", leagueID: league.id, memberID: $0.id,
            pickNumber: $0.slotIndex + 1, round: 1, playerID: "cfb-\($0.id)", playerName: "QB \($0.id)",
            playerTeam: "A", playerPosition: "QB", pickedAt: .distantPast) }
        vm.draftState = BestBallDraftState(league: league, members: members, picks: picks, availablePlayers: [])
        vm.selectedWeek = 1 // Previously browsing an old week must not suppress live playoffs.
        let now = BestBallSeasonHelper.weekDateRange(sport: "CFB", week: 3).start.addingTimeInterval(12 * 3600)
        return (vm, scorer, now)
    }

    @Test func bracketLoadsLiveTotalsWithoutMovingTheSelectedWeekOrAdvancingTheRound() async throws {
        let (vm, scorer, now) = setup()
        scorer.set(["cfb-m1": 18.5, "cfb-m4": 22.2])
        let regular = vm.weeklyScores
        await vm.refreshPlayoffPresentation(now: now)
        let semi = try #require(vm.playoffSnapshot?.rounds.first { $0.id == "semi-1" })
        #expect(semi.member1Score == 18.5 && semi.member2Score == 22.2)
        #expect(semi.winnerID == nil && vm.playoffSnapshot?.finalOrder == nil)
        #expect(vm.selectedWeek == 1 && vm.currentLeague?.status == "active")
        #expect(vm.weeklyScores.filter { $0.week <= 2 } == regular)
        #expect(vm.weeklyScores.filter { $0.week == 3 }.allSatisfy { !$0.isFinal && $0.matchupResult == "pending" })
        #expect(vm.fantasyLedgerDelta == 0 && scorer.calls == 1)
        await vm.refreshPlayoffPresentation(now: now)
        #expect(scorer.calls == 1)
        scorer.set(["cfb-m1": 24.5, "cfb-m4": 22.2])
        await vm.refreshPlayoffPresentation(now: now, force: true)
        #expect(vm.playoffSnapshot?.rounds.first?.member1Score == 24.5 && scorer.calls == 2)
    }

    @Test func missingAthletesPartialFeedsAndFailedRequestsPreserveKnownTotals() async throws {
        let (vm, scorer, now) = setup()
        scorer.set(["cfb-m1": 20, "cfb-m4": 30])
        await vm.refreshPlayoffPresentation(now: now)
        let original = vm.weeklyScores
        scorer.set(["cfb-m1": 1], complete: false)
        await vm.refreshPlayoffPresentation(now: now, force: true)
        #expect(vm.weeklyScores == original)
        scorer.set([:]); await vm.refreshPlayoffPresentation(now: now, force: true)
        #expect(vm.weeklyScores == original)
        scorer.set([:], fails: true); await vm.refreshPlayoffPresentation(now: now, force: true)
        #expect(vm.weeklyScores == original)
        scorer.set(["cfb-m1": 21])
        await vm.refreshPlayoffPresentation(now: now, force: true)
        #expect(vm.playoffSnapshot?.rounds.first?.member1Score == 21)
        #expect(vm.playoffSnapshot?.rounds.first?.member2Score == 30)
    }

    @Test func completedWeeksLeaguesAndOtherLeagueResponsesAreNeverRewritten() async {
        let (vm, scorer, now) = setup()
        scorer.set(["cfb-m1": 500])
        vm.weeklyScores += vm.currentMembers.map { BestBallPlayoffTests().score($0.id, 3, 100, final: true) }
        let original = vm.weeklyScores
        await vm.refreshPlayoffPresentation(now: now)
        #expect(vm.weeklyScores == original && scorer.calls == 0)
        vm.weeklyScores.removeAll { $0.week == 3 }
        vm.currentLeague?.status = "completed"
        await vm.refreshPlayoffPresentation(now: now)
        #expect(scorer.calls == 0)
        vm.currentLeague?.status = "active"
        vm.draftState = nil
        await vm.refreshPlayoffPresentation(now: now)
        #expect(scorer.calls == 0)
    }

    @Test func twoWeekSeriesRetainsThePriorWeeksFinalScore() async throws {
        let (vm, scorer, _) = setup(teams: 4)
        vm.weeklyScores += vm.currentMembers.map { BestBallPlayoffTests().score($0.id, 3, $0.id == "m1" ? 100 : 80, final: true) }
        let now = BestBallSeasonHelper.weekDateRange(sport: "CFB", week: 4).start.addingTimeInterval(12 * 3600)
        scorer.set(["cfb-m1": 21, "cfb-m2": 50])
        await vm.refreshPlayoffPresentation(now: now)
        let final = try #require(vm.playoffSnapshot?.rounds.first { $0.id == "final" })
        #expect(final.member1Score == 121 && final.member2Score == 130)
        #expect(final.winnerID == nil)
        #expect(vm.weeklyScores.first { $0.memberID == "m1" && $0.week == 3 }?.isFinal == true)
    }
}

nonisolated private final class PlayoffScorerStub: BestBallWeeklyScoringProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var result = BestBallWeeklyStatsResult(playerPoints: [:], playerStats: [:], dailyBreakdown: [:], dailyStats: [:])
    private var count = 0
    private var fails = false
    var calls: Int { lock.withLock { count } }
    func set(_ points: [String: Double], complete: Bool = true, fails: Bool = false) {
        lock.withLock { self.fails = fails; result = .init(playerPoints: points, playerStats: points.mapValues { ["_V": 2, "_CFB_FINAL": 0, "FPTS": $0] }, dailyBreakdown: [:], dailyStats: [:], isComplete: complete) }
    }
    func scoring(dk: Bool) -> BestBallWeeklyScoringProvider { self }
    @concurrent func fetchWeeklyPoints(sport: String, playerIDs: [String], weekStartDate: Date, weekEndDate: Date) async throws -> [String: Double] { lock.withLock { result.playerPoints } }
    @concurrent func fetchWeeklyPointsWithStats(sport: String, playerIDs: [String], weekStartDate: Date, weekEndDate: Date) async throws -> BestBallWeeklyStatsResult { lock.withLock { result } }
    @concurrent func fetchWeeklyAllPlayerStats(sport: String, weekStartDate: Date, weekEndDate: Date, restrictToPlayerIDs: Set<String>?) async throws -> BestBallWeeklyStatsResult {
        let (value, failed) = lock.withLock { count += 1; return (result, fails) }
        if failed { throw URLError(.networkConnectionLost) }
        return value
    }
    @concurrent func fetchSeasonHRCounts(playerIDs: [String]) async -> [String: Int] { [:] }
}
