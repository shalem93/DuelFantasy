import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct BestBallPlayoffTests {
    func fixture(teams: Int = 12, sport: String = "NBA", mode: BestBallScoringMode = .normal) -> (BestBallLeague, [BestBallMember], [BestBallWeeklyScore]) {
        let members = (1...teams).map { BestBallMember(id: "m\($0)", leagueID: "test", userID: nil, slotIndex: $0-1, displayName: "Team \($0)", isBot: true) }
        let duration = teams >= 14 ? 3 : 2
        var league = BestBallLeague(id: "test", title: "Playoffs", sport: sport, season: "2026", status: "active",
            draftStartTime: nil, draftOrder: members.map(\.id), currentPickNumber: 1, pickTimerSeconds: 30,
            rosterSize: 12, scoringSlots: 8, currentWeek: 1, totalWeeks: 2+duration, createdAt: .now,
            schedule: BestBallScheduleGenerator.generateSchedule(memberIDs: members.map(\.id), totalWeeks: 2+duration),
            weekStructure: "mon_sun", isPrivate: false, createdBy: nil, maxMembers: teams, inviteCode: nil,
            pitcherSlots: 2, batterSlots: 6, scoringMode: mode)
        league.playoffVersion = 1
        let scores = (1...2).flatMap { week in members.map { score($0.id, week, Double(1000-$0.slotIndex), final: true) } }
        return (league,members,scores)
    }
    func score(_ member: String, _ week: Int, _ points: Double, final: Bool = true) -> BestBallWeeklyScore {
        .init(id: "\(member)-\(week)", leagueID: "test", memberID: member, week: week, totalPoints: points,
              scoringPlayerIDs: [], playerPoints: [:], playerStats: [:], opponentMemberID: nil, matchupResult: "tie", isFinal: final)
    }

    @Test(arguments: [4,6,8,10,12,14,16]) func leagueSizesAndExactFinalWeeks(teams: Int) {
        let (league,members,regular) = fixture(teams: teams)
        let bracket = BestBallPlayoffs.snapshot(league: league, members: members, scores: regular)
        #expect(bracket.format.qualifiers == (teams >= 14 ? 6 : teams <= 6 ? 2 : 4))
        #expect(bracket.regularEndWeek == 2)
        #expect(bracket.rounds.allSatisfy { $0.firstWeek > 2 && $0.lastWeek <= league.totalWeeks })
        let all = regular + (3...league.totalWeeks).flatMap { week in members.map { score($0.id, week, 100) } }
        let finished = BestBallPlayoffs.snapshot(league: league, members: members, scores: all)
        #expect(Array(finished.finalOrder?.prefix(3) ?? []) == ["m1","m2","m3"])
        #expect(finished.finalOrder?.count == teams)
    }

    @Test(arguments: ["NFL","CFB","NBA","NCAAB","NHL","MLB","EPL"]) func sameRulesInEverySport(sport: String) {
        let (league,members,scores) = fixture(sport: sport)
        let bracket = BestBallPlayoffs.snapshot(league: league, members: members, scores: scores)
        #expect(bracket.isSeeded)
        #expect(bracket.regularSeasonWinnerID == "m1")
        #expect(bracket.rounds.count == 4)
    }

    @Test func missingOrLiveRegularScoresCannotSeed() {
        let (league,members,scores) = fixture()
        #expect(!BestBallPlayoffs.snapshot(league: league, members: members, scores: Array(scores.dropLast())).isSeeded)
        let live = scores.map { score($0.memberID, $0.week, $0.totalPoints, final: false) }
        #expect(!BestBallPlayoffs.snapshot(league: league, members: members, scores: live).isSeeded)
    }

    @Test func sixQualifiersHaveByesAndUpsetsRespectSeedTiebreaksInBothFinals() {
        let (league,members,regular) = fixture(teams: 14)
        var scores = regular
        let first = BestBallPlayoffs.snapshot(league: league, members: members, scores: scores)
        #expect(first.rounds.filter { $0.firstWeek == 3 }.flatMap { [$0.member1ID,$0.member2ID].compactMap { $0 } } == ["m4","m5","m3","m6"])
        scores += members.map { score($0.id, 3, ["m5","m6"].contains($0.id) ? 200 : 100) }
        scores += members.map { score($0.id, 4, ["m5","m2"].contains($0.id) ? 200 : 100) }
        scores += members.map { score($0.id, 5, 100) }
        let end = BestBallPlayoffs.snapshot(league: league, members: members, scores: scores)
        #expect(Array(end.finalOrder?.prefix(4) ?? []) == ["m2","m5","m1","m6"])
        #expect(end.regularSeasonWinnerID == "m1")
    }

    @Test(arguments: [4,6]) func twoQualifiersUseTwoWeekTotalsAndSeparateBronze(teams: Int) {
        let (league,members,regular) = fixture(teams: teams)
        var scores = regular + members.map { score($0.id, 3, ["m1","m3"].contains($0.id) ? 100 : 0) }
        #expect(BestBallPlayoffs.snapshot(league: league, members: members, scores: scores).finalOrder == nil)
        scores += members.map { score($0.id, 4, ["m2","m4"].contains($0.id) ? 101 : 0) }
        let end = BestBallPlayoffs.snapshot(league: league, members: members, scores: scores)
        #expect(Array(end.finalOrder?.prefix(3) ?? []) == ["m2","m1","m4"])
    }

    @Test func liveSemifinalDoesNotPopulateFinalistsOrAllowEliminatedTeamsToReenter() {
        let (league,members,regular) = fixture()
        let scores = regular + members.map { score($0.id, 3, $0.id == "m12" ? 99999 : 100, final: false) }
        let bracket = BestBallPlayoffs.snapshot(league: league, members: members, scores: scores)
        #expect(bracket.rounds.first { $0.id == "final" }?.member1ID == nil)
        #expect(bracket.seeds.first == "m1")
        #expect(bracket.regularStandings.first?.memberID == "m1")
    }

    @Test func dingersRegularSeasonUsesHomeRunsAndStillHasPlayoffs() {
        let (league,members,scores) = fixture(mode: .dingersOnly)
        let bracket = BestBallPlayoffs.snapshot(league: league, members: members, scores: scores)
        #expect(bracket.isSeeded)
        #expect(bracket.rounds.first?.member1ID == "m1")
        #expect(bracket.rounds.first?.member2ID == "m4")
    }

    @Test func midSeasonIgnoresWeeksBeforeItsStartAndStoredSeedsStayFrozen() {
        var (league,members,scores) = fixture()
        league.scoringStartWeek = 2
        scores.removeAll { $0.week == 1 }
        let saved = BestBallPlayoffRecord(leagueID: league.id, seeds: members.map(\.id), regularSeasonWinnerID: "m1",
            finalOrder: nil, memberCount: members.count, regularEndWeek: 2, playoffWeeks: 2, completedAt: nil)
        scores[0] = score("m1", 2, 0)
        let bracket = BestBallPlayoffs.snapshot(league: league, members: members, scores: scores, saved: saved)
        #expect(bracket.isSeeded)
        #expect(bracket.seeds.first == "m1")
        #expect(bracket.regularStandings.first?.memberID == "m1")
    }

    @Test func regularSeasonWinsBeatRawPointsAndPersistedRoundWinnersStayLocked() {
        let (league,members,regular) = fixture()
        let scores = regular.map { row in
            BestBallWeeklyScore(id: row.id, leagueID: row.leagueID, memberID: row.memberID, week: row.week,
                totalPoints: row.totalPoints, scoringPlayerIDs: [], playerPoints: [:], playerStats: [:],
                opponentMemberID: nil, matchupResult: row.memberID == "m2" ? "win" : "loss", isFinal: true)
        }
        let bracket = BestBallPlayoffs.snapshot(league: league, members: members, scores: scores)
        #expect(bracket.regularSeasonWinnerID == "m2")
        var saved = BestBallPlayoffRecord(leagueID: league.id, seeds: members.map(\.id), regularSeasonWinnerID: "m1",
            finalOrder: nil, memberCount: members.count, regularEndWeek: 2, playoffWeeks: 2, completedAt: nil)
        saved.roundWinners = ["semi-1":"m4"]
        let changed = regular + members.map { score($0.id, 3, $0.id == "m1" ? 500 : 100) }
        let locked = BestBallPlayoffs.snapshot(league: league, members: members, scores: changed, saved: saved)
        #expect(locked.rounds.first { $0.id == "semi-1" }?.winnerID == "m4")
        #expect(locked.rounds.first { $0.id == "final" }?.member1ID == "m4")
    }

    @Test func rrSharesAreExactAndNeverExceedPool() {
        let example = BestBallPrizePlan(fee: 250, teams: 12)
        #expect(example.regularSeason == 750)
        #expect(example.playoffPrizes == [1125,675,450])
        #expect(BestBallPrizePlan(fee: 10, teams: 6).playoffPrizes == [23,13,9])
        for fee in [0,10,20,50,100,250] {
            for teams in 4...20 {
                let plan = BestBallPrizePlan(fee: fee, teams: teams)
                #expect(plan.regularSeason + plan.playoffPrizes.reduce(0,+) == plan.pool)
            }
        }
    }

    @Test func viewModelReplacesRegularScheduleDuringPlayoffs() {
        let (league,members,scores) = fixture(teams: 14)
        let vm = BestBallViewModel(); vm.currentLeague = league; vm.currentMembers = members; vm.weeklyScores = scores
        #expect(vm.matchupsForWeek(3, league: league).count == 2)
        #expect(vm.matchupForMember("m1", week: 3) == nil)
        #expect(vm.matchupForMember("m12", week: 3) == nil)
        #expect(vm.matchupForMember("m4", week: 3)?.member2ID == "m5")
    }
    @Test func regularSeasonRecordAndPointsAwardsCanHaveDifferentOrMatchingWinners() {
        var (league, members, scores) = fixture()
        // Frozen seeds represent record order; the second seed scored more points.
        let saved = BestBallPlayoffRecord(leagueID: league.id, seeds: members.map(\.id), regularSeasonWinnerID: "m1",
            finalOrder: nil, memberCount: members.count, regularEndWeek: 2, playoffWeeks: 2, completedAt: nil,
            regularPointsWinnerID: "m2", regularAwardVersion: 2)
        scores.append(score("m12", 3, 100000, final: false))
        let bracket = BestBallPlayoffs.snapshot(league: league, members: members, scores: scores, saved: saved)
        #expect(bracket.regularSeasonWinnerID == "m1" && bracket.regularPointsWinnerID == "m2")
        #expect(bracket.regularAwardVersion == 2)
        #expect(BestBallPlayoffs.snapshot(league: league, members: members, scores: scores).regularPointsWinnerID == "m1")
        let plan = BestBallPrizePlan(fee: 10, teams: 12)
        #expect(plan.regularSeasonWinner == 15 && plan.regularSeasonPoints == 15)
        for pool in 0...1000 {
            let rounded = BestBallPrizePlan(fee: 1, teams: pool)
            #expect(rounded.regularSeasonWinner + rounded.regularSeasonPoints == pool / 4)
            #expect(abs(rounded.regularSeasonWinner - rounded.regularSeasonPoints) <= 1)
            #expect(rounded.regularSeasonWinner + rounded.regularSeasonPoints + rounded.playoffPrizes.reduce(0,+) == pool)
        }
        league.status = "completed"
        let legacy = BestBallPlayoffRecord(leagueID: league.id, seeds: members.map(\.id), regularSeasonWinnerID: "m1",
            finalOrder: members.map(\.id), memberCount: members.count, regularEndWeek: 2, playoffWeeks: 2, completedAt: .now)
        #expect(BestBallPlayoffs.snapshot(league: league, members: members, scores: scores, saved: legacy).regularAwardVersion == 1)
        let oldPlan = BestBallPrizePlan(fee: 10, teams: 12, regularAwardVersion: 1)
        #expect(oldPlan.regularSeasonWinner == 30 && oldPlan.regularSeasonPoints == 0)
    }

}
