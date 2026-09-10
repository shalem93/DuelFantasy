import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized)
@MainActor
struct BestBallMatchupTests {
    static func league() -> BestBallLeague {
        BestBallLeague(
            id: "matchup-test", title: "Sunday Best Ball", sport: "NFL", season: "2026",
            status: "active", draftStartTime: nil, draftOrder: ["a", "b", "c", "d", "e", "f"],
            currentPickNumber: 1, pickTimerSeconds: 30, rosterSize: 15, scoringSlots: 8,
            currentWeek: 1, totalWeeks: 3, createdAt: .distantPast,
            schedule: [
                [["b", "a"], ["c", "d"], ["e", "f"]],
                [["b", "c"], ["d", "a"], ["f", "e"]],
                [["b", "d"], ["e", "f"]]
            ],
            weekStructure: "thu_mon", isPrivate: true, createdBy: "user", maxMembers: 6,
            inviteCode: nil, pitcherSlots: 0, batterSlots: 0, scoringMode: .normal
        )
    }

    static func viewModel() -> BestBallViewModel {
        let vm = BestBallViewModel()
        vm.userID = "user"
        vm.currentLeague = league()
        vm.currentMembers = ["a", "b", "c", "d", "e", "f"].enumerated().map { index, id in
            BestBallMember(id: id, leagueID: "matchup-test", userID: id == "a" ? "user" : nil,
                           slotIndex: index, displayName: "Team \(id)", isBot: id != "a")
        }
        vm.selectedWeek = 1
        vm.loadMatchupsForWeek(week: 1, league: league())
        return vm
    }

    static func score(_ member: String, week: Int, points: Double, leagueID: String = "matchup-test") -> BestBallWeeklyScore {
        BestBallWeeklyScore(id: "\(leagueID)-\(member)-\(week)", leagueID: leagueID, memberID: member,
                            week: week, totalPoints: points, scoringPlayerIDs: [], playerPoints: [:],
                            playerStats: [:], opponentMemberID: nil, matchupResult: nil)
    }

    @Test func scheduleIncludesEveryPairBeforeScoresExist() {
        let vm = Self.viewModel()
        let matchups = vm.matchupsForWeek(1, league: Self.league())
        #expect(matchups.count == 3)
        #expect(Set(matchups.flatMap { [$0.member1ID, $0.member2ID] }) == Set(vm.currentMembers.map(\.id)))
        #expect(matchups.allSatisfy { $0.member1Score == 0 && $0.member2Score == 0 && $0.winnerID == nil })
        #expect(vm.myMatchup?.member2ID == vm.myMemberID)
    }

    @Test func browsingOtherWeeksDoesNotChangeTheOpenMatchup() {
        let vm = Self.viewModel()
        let original = vm.currentWeekMatchups
        let mine = vm.myMatchup
        let nextWeek = vm.matchupsForWeek(2, league: Self.league())
        #expect(nextWeek.allSatisfy { $0.week == 2 })
        #expect(vm.selectedWeek == 1)
        #expect(vm.currentWeekMatchups == original)
        #expect(vm.myMatchup == mine)
    }

    @Test func followsTheSelectedTeamInsteadOfItsPreviousOpponent() {
        let vm = Self.viewModel()
        // Both week-two pairings contain a member of my week-one pairing.
        // The old first-match fallback incorrectly chose b-c when following a.
        let mine = vm.matchupForMember("a", week: 2)
        #expect(mine?.member1ID == "d")
        #expect(mine?.member2ID == "a")
        let other = vm.matchupForMember("b", week: 2)
        #expect(other?.member1ID == "b")
        #expect(other?.member2ID == "c")
        #expect(vm.matchupForMember("a", week: 3) == nil) // bye; never reuse week one
    }

    @Test func scoresStayInTheirLeagueAndWeekAndReflectFreshRows() {
        let vm = Self.viewModel()
        vm.weeklyScores = [
            Self.score("a", week: 1, points: 999, leagueID: "other-league"),
            Self.score("a", week: 1, points: 25), Self.score("b", week: 1, points: 12),
            Self.score("d", week: 2, points: -2), Self.score("a", week: 2, points: 0)
        ]
        #expect(vm.matchupForMember("a", week: 1)?.member2Score == 25)
        #expect(vm.matchupForMember("a", week: 2)?.member1Score == -2)
        #expect(vm.matchupForMember("a", week: 2)?.member2Score == 0)
        #expect(vm.matchupForMember("e", week: 3)?.member1Score == 0)
        vm.weeklyScores = [Self.score("a", week: 1, points: 31.5)]
        #expect(vm.matchupForMember("a", week: 1)?.member2Score == 31.5)
    }

    @Test func missingWeeksAndSeasonTotalLeaguesHaveNoMatchups() {
        let vm = Self.viewModel()
        #expect(vm.matchupsForWeek(0, league: Self.league()).isEmpty)
        #expect(vm.matchupsForWeek(4, league: Self.league()).isEmpty)
        var league = Self.league()
        league.schedule = []
        #expect(vm.matchupsForWeek(1, league: league).isEmpty)
        league = Self.league()
        league.scoringMode = .dingersOnly
        #expect(vm.matchupsForWeek(1, league: league).isEmpty)
        vm.loadMatchupsForWeek(week: 4, league: Self.league())
        #expect(vm.currentWeekMatchups.isEmpty)
        #expect(vm.myMatchup == nil)
    }
}
