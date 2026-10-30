import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct BestBallSeasonTimingTests {
    private let sports = ["NFL", "CFB", "EPL", "MLB", "NBA", "NCAAB", "NHL"]

    private func league(sport: String = "NBA", teams: Int = 12, status: String = "active", totalWeeks: Int? = nil) -> BestBallLeague {
        var league = BestBallLeague(id: "timing", title: "Timing", sport: sport, season: "2026-27", status: status,
            draftStartTime: nil, draftOrder: [], currentPickNumber: 1, pickTimerSeconds: 30,
            rosterSize: 12, scoringSlots: 8, currentWeek: 2,
            totalWeeks: totalWeeks ?? BestBallSeasonHelper.totalWeeks(for: sport), createdAt: .now,
            schedule: [], weekStructure: "mon_sun", isPrivate: false, createdBy: nil,
            maxMembers: teams, inviteCode: nil, pitcherSlots: 2, batterSlots: 6, scoringMode: .normal)
        league.playoffVersion = 1
        return league
    }

    @Test(arguments: [4, 6, 8, 10, 12, 14, 16])
    func previewOpensExactlyTwoCalendarWeeksBeforeEachBracket(teams: Int) {
        for sport in sports {
            let league = league(sport: sport, teams: teams)
            let timing = BestBallPlayoffTiming(sport: sport, teams: teams, totalWeeks: league.totalWeeks)
            #expect(timing.firstWeek == league.totalWeeks - (teams >= 14 ? 3 : 2) + 1)
            #expect(Calendar.current.dateComponents([.day], from: timing.previewOpensOn, to: timing.startsOn).day == 14)
            let before = BestBallLeagueDetailView.LeagueTab.tabs(for: league, now: timing.previewOpensOn.addingTimeInterval(-1))
            #expect(!before.contains(.playoffs))
            #expect(before == [.standings, .myTeam, .myMatchup, .leaders])
            #expect(BestBallLeagueDetailView.LeagueTab.tabs(for: league, now: timing.previewOpensOn).contains(.playoffs))
            #expect(BestBallLeagueDetailView.LeagueTab.tabs(for: league, now: timing.startsOn).contains(.playoffs))
        }
    }

    @Test(arguments: [4, 6, 8, 10, 12, 14, 16])
    func signupsCloseExactlyFourWeeksBeforePlayoffs(teams: Int) {
        for sport in sports {
            let timing = BestBallPlayoffTiming(sport: sport, teams: teams, totalWeeks: BestBallSeasonHelper.totalWeeks(for: sport))
            #expect(Calendar.current.dateComponents([.day], from: timing.signupClosesOn, to: timing.startsOn).day == 28)
            #expect(!BestBallViewModel.isSportJoinable(sport, teams: teams, now: timing.signupClosesOn))
            #expect(!BestBallViewModel.isSportOpenForNewLeagues(sport, teams: teams, now: timing.signupClosesOn))
            #expect(!BestBallViewModel.isLeagueOpenForJoining(league(sport: sport, teams: teams, status: "open"), now: timing.signupClosesOn))
            #expect(!BestBallSeasonHelper.midSeasonEntryOpen(for: sport, teams: teams, now: timing.signupClosesOn))
            if BestBallSeasonHelper.allowsMidSeasonLeagues(sport) {
                let before = timing.signupClosesOn.addingTimeInterval(-1)
                #expect(BestBallViewModel.isSportOpenForNewLeagues(sport, teams: teams, now: before))
                #expect(BestBallViewModel.isLeagueOpenForJoining(league(sport: sport, teams: teams, status: "open"), now: before))
                #expect(BestBallSeasonHelper.midSeasonEntryOpen(for: sport, teams: teams, now: before))
            }
        }
    }

    @Test func largerBracketsCloseEarlierWithoutClosingSmallerLeagues() {
        for sport in ["NBA", "NFL"] {
            let large = BestBallPlayoffTiming(sport: sport, teams: 14, totalWeeks: BestBallSeasonHelper.totalWeeks(for: sport))
            let small = BestBallPlayoffTiming(sport: sport, teams: 12, totalWeeks: BestBallSeasonHelper.totalWeeks(for: sport))
            #expect(Calendar.current.dateComponents([.day], from: large.signupClosesOn, to: small.signupClosesOn).day == 7)
            #expect(!BestBallViewModel.isSportOpenForNewLeagues(sport, teams: 14, now: large.signupClosesOn))
            #expect(BestBallViewModel.isSportOpenForNewLeagues(sport, teams: 12, now: large.signupClosesOn))
        }
    }

    @Test func completedAndAlreadyStartedBracketsRemainAccessibleAcrossSeasonRollover() {
        var league = league(status: "completed")
        let preseason = BestBallSeasonHelper.seasonStartDate(for: "NBA").addingTimeInterval(-86400)
        #expect(BestBallLeagueDetailView.LeagueTab.tabs(for: league, now: preseason).contains(.playoffs))
        league.status = "active"
        league.currentWeek = 24
        #expect(BestBallLeagueDetailView.LeagueTab.tabs(for: league, now: preseason).contains(.playoffs))
        league.playoffVersion = 0
        #expect(!BestBallLeagueDetailView.LeagueTab.tabs(for: league, now: .distantFuture).contains(.playoffs))
        league.scoringMode = .dingersOnly
        #expect(BestBallLeagueDetailView.LeagueTab.tabs(for: league, now: .distantFuture) == [.standings, .myTeam, .leaders])
    }

    @Test func actualLeagueDurationAndDraftedMemberCountDetermineTheWindow() {
        let league = league(teams: 14, totalWeeks: 18)
        let timing = BestBallPlayoffTiming(sport: "NBA", teams: 14, totalWeeks: 18)
        #expect(timing.firstWeek == 16)
        #expect(BestBallLeagueDetailView.LeagueTab.tabs(for: league, now: timing.previewOpensOn).contains(.playoffs))
        // A room drafted with twelve members uses the four-team bracket.
        #expect(!BestBallLeagueDetailView.LeagueTab.tabs(for: league, teams: 12, now: timing.previewOpensOn).contains(.playoffs))
        let open = self.league(teams: 14, status: "open", totalWeeks: 18)
        #expect(!BestBallViewModel.isLeagueOpenForJoining(open, now: timing.signupClosesOn))
    }

    @Test func preseasonWindowsAndEarlySportClosuresArePreserved() {
        for sport in sports {
            let preseason = BestBallSeasonHelper.seasonStartDate(for: sport).addingTimeInterval(-86400)
            #expect(BestBallViewModel.isSportJoinable(sport, now: preseason))
            #expect(!BestBallLeagueDetailView.LeagueTab.tabs(for: league(sport: sport), now: preseason).contains(.playoffs))
            if !BestBallSeasonHelper.allowsMidSeasonLeagues(sport) {
                #expect(!BestBallViewModel.isSportJoinable(sport, now: BestBallSeasonHelper.joinDeadline(for: sport)))
            }
        }
        let anchor = BestBallSeasonHelper.seasonStartDate(for: "NBA")
        let year = Calendar.current.component(.year, from: anchor)
        let opening = Calendar.current.date(from: DateComponents(year: year, month: 9, day: 15))!
        #expect(!BestBallViewModel.isSportOpenForNewLeagues("NBA", now: opening.addingTimeInterval(-1)))
        #expect(BestBallViewModel.isSportOpenForNewLeagues("NBA", now: opening))
    }
}
