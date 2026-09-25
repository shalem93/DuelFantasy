import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized)
@MainActor
struct SurvivorLockTests {
    private let poolID = SurvivorSeason.poolID(fee: 10)
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    private var thursday: Date { date("2026-09-11T00:20:00Z") }
    private var sunday: Date { date("2026-09-13T17:00:00Z") }
    private var monday: Date { date("2026-09-15T00:15:00Z") }

    private func game(_ id: String, week: Int = 1, at time: Date, away: String, home: String,
                      state: String = "pre", winner: String? = nil) -> SurvivorGame {
        SurvivorGame(id: id, week: week, date: time, awayAbbr: away, awayName: away,
                     homeAbbr: home, homeName: home, state: state, awayScore: 0, homeScore: 0, winnerAbbr: winner)
    }
    private func entry(_ user: String = "me") -> SurvivorEntryRecord {
        SurvivorEntryRecord(id: user, poolID: poolID, userID: user, entryName: user,
                            status: "alive", eliminatedWeek: nil, createdAt: nil)
    }
    private func pick(_ team: String, week: Int = 1, user: String = "me") -> SurvivorPickRecord {
        SurvivorPickRecord(id: "\(user)-\(week)", poolID: poolID, userID: user, week: week,
                           teamAbbr: team, teamName: team, result: "pending")
    }
    private func model(at time: Date) -> SurvivorViewModel {
        let vm = SurvivorViewModel(now: { time }, concludedAfterWeek: nil)
        vm.userID = "me"
        vm.entriesByPool[poolID] = [entry()]
        vm.picksByPool[poolID] = []
        vm.gamesByWeek[1] = [
            game("thu", at: thursday, away: "NE", home: "SEA"),
            game("sun", at: sunday, away: "BUF", home: "NYJ"),
            game("mon", at: monday, away: "DAL", home: "PHI")
        ]
        return vm
    }

    @Test func registrationStaysOpenAfterFirstKickoffUntilFinalKickoff() {
        let friday = model(at: thursday.addingTimeInterval(3600))
        #expect(friday.seasonStarted)
        #expect(friday.registrationOpen)
        #expect(!friday.registrationClosed)
        #expect(friday.weekLockDate(1) == monday)
        #expect(!friday.isWeekLocked(1))
        #expect(model(at: monday.addingTimeInterval(-1)).registrationOpen)
        let kickoff = model(at: monday)
        #expect(!kickoff.registrationOpen)
        #expect(kickoff.registrationClosed)
        #expect(kickoff.isWeekLocked(1))
    }

    @Test func startedGamesLockEvenIfTheProviderStillSaysPregame() {
        let vm = model(at: sunday)
        #expect(!vm.canPickTeam(poolID: poolID, week: 1, teamAbbr: "NE"))
        #expect(!vm.canPickTeam(poolID: poolID, week: 1, teamAbbr: "BUF"))
        #expect(vm.canPickTeam(poolID: poolID, week: 1, teamAbbr: "DAL"))
        #expect(vm.canPickTeam(poolID: poolID, week: 1, teamAbbr: "PHI"))
    }

    @Test func unstartedPickCanSwitchButLockedPickCannotEscapeToALaterGame() {
        let friday = model(at: thursday.addingTimeInterval(3600))
        friday.picksByPool[poolID] = [pick("BUF")]
        #expect(!friday.isPickLocked(pick("BUF")))
        #expect(friday.canPickTeam(poolID: poolID, week: 1, teamAbbr: "DAL"))
        friday.picksByPool[poolID] = [pick("NE")]
        #expect(friday.isPickLocked(pick("NE")))
        #expect(!friday.canPickTeam(poolID: poolID, week: 1, teamAbbr: "DAL"))
        // A completed losing pick stays frozen as well.
        friday.gamesByWeek[1]?[0].state = "post"
        friday.gamesByWeek[1]?[0].winnerAbbr = "SEA"
        #expect(!friday.canPickTeam(poolID: poolID, week: 1, teamAbbr: "PHI"))
    }

    @Test func liveOrFinalStateLocksRegardlessOfFutureScheduledTime() {
        let vm = model(at: thursday.addingTimeInterval(-3600))
        vm.gamesByWeek[1]?[0].state = "in"
        #expect(!vm.canPickTeam(poolID: poolID, week: 1, teamAbbr: "NE"))
        #expect(vm.canPickTeam(poolID: poolID, week: 1, teamAbbr: "BUF"))
        vm.gamesByWeek[1]?[0].state = "post"
        #expect(!vm.canPickTeam(poolID: poolID, week: 1, teamAbbr: "SEA"))
    }

    @Test func missingScheduleCannotOpenEntriesOrIssueARefund() {
        let vm = model(at: thursday)
        vm.gamesByWeek = [:]
        #expect(!vm.registrationOpen)
        #expect(!vm.registrationClosed)
        #expect(!vm.singleEntryRefundDue(poolID: poolID))
        #expect(!vm.canPickTeam(poolID: poolID, week: 1, teamAbbr: "NE"))
        vm.picksByPool[poolID] = [pick("missing")]
        #expect(vm.isPickLocked(pick("missing")))
    }

    @Test func singleEntrantRefundWaitsUntilNewEntryDeadline() {
        #expect(!model(at: thursday).singleEntryRefundDue(poolID: poolID))
        #expect(!model(at: monday.addingTimeInterval(-1)).singleEntryRefundDue(poolID: poolID))
        let closed = model(at: monday)
        #expect(closed.singleEntryRefundDue(poolID: poolID))
        closed.entriesByPool[poolID] = [entry(), entry("another")]
        #expect(!closed.singleEntryRefundDue(poolID: poolID))
    }

    @Test func laterWeeksAlsoLockPerGameAndCannotReuseEarlierTeams() {
        let vm = model(at: monday.addingTimeInterval(7 * 86400 - 3600))
        vm.currentWeek = 2
        vm.picksByPool[poolID] = [pick("NE"), pick("BUF", week: 2)]
        vm.gamesByWeek[1] = [game("week1", at: thursday, away: "NE", home: "SEA", state: "post", winner: "NE")]
        vm.gamesByWeek[2] = [
            game("week2-early", week: 2, at: sunday.addingTimeInterval(7 * 86400), away: "SEA", home: "NYJ"),
            game("week2-late", week: 2, at: monday.addingTimeInterval(7 * 86400), away: "NE", home: "BUF")
        ]
        #expect(!vm.registrationOpen)
        #expect(!vm.canPickTeam(poolID: poolID, week: 2, teamAbbr: "SEA"))
        #expect(!vm.canPickTeam(poolID: poolID, week: 2, teamAbbr: "NE"))
        #expect(vm.canPickTeam(poolID: poolID, week: 2, teamAbbr: "BUF"))
        #expect(!vm.canPickTeam(poolID: poolID, week: 1, teamAbbr: "BUF"))
        #expect(!vm.canPickTeam(poolID: poolID, week: 3, teamAbbr: "BUF"))
    }

    @Test func nonMembersAndEliminatedEntrantsCannotPick() {
        let vm = model(at: thursday.addingTimeInterval(-1))
        vm.entriesByPool[poolID] = []
        #expect(!vm.canPickTeam(poolID: poolID, week: 1, teamAbbr: "BUF"))
        var out = entry()
        out.status = "eliminated"
        out.eliminatedWeek = 1
        vm.entriesByPool[poolID] = [out]
        #expect(!vm.canPickTeam(poolID: poolID, week: 1, teamAbbr: "BUF"))
    }

    @Test func missedPickOnlyEliminatesAfterTheEntireWeekFinishes() {
        let vm = model(at: monday.addingTimeInterval(3600))
        #expect(vm.computedEliminationWeek(poolID: poolID, userID: "me") == nil)
        for i in 0..<3 { vm.gamesByWeek[1]?[i].state = "post" }
        #expect(vm.computedEliminationWeek(poolID: poolID, userID: "me") == 1)
    }

    /// Week 1 final: NE, BUF, DAL won. Week 2 scheduled (unplayed).
    private func decidedModel(concludedAfterWeek: Int? = nil) -> SurvivorViewModel {
        let vm = SurvivorViewModel(now: { self.monday.addingTimeInterval(3600) }, concludedAfterWeek: concludedAfterWeek)
        vm.userID = "me"
        vm.gamesByWeek[1] = [
            game("thu", at: thursday, away: "NE", home: "SEA", state: "post", winner: "NE"),
            game("sun", at: sunday, away: "BUF", home: "NYJ", state: "post", winner: "BUF"),
            game("mon", at: monday, away: "DAL", home: "PHI", state: "post", winner: "DAL")
        ]
        vm.gamesByWeek[2] = [
            game("w2", week: 2, at: monday.addingTimeInterval(6 * 86400), away: "PHI", home: "NYJ")
        ]
        vm.currentWeek = 2
        return vm
    }

    @Test func loneSurvivorWinsImmediatelyAndStopsPicking() {
        let vm = decidedModel()
        vm.entriesByPool[poolID] = [entry("me"), entry("a"), entry("b")]
        vm.picksByPool[poolID] = [pick("NE"), pick("SEA", user: "a"), pick("NYJ", user: "b")]
        #expect(vm.poolWinners(poolID: poolID)?.map(\.entry.userID) == ["me"])
        #expect(vm.isPoolFinal(poolID: poolID))
        #expect(!vm.canPickTeam(poolID: poolID, week: 2, teamAbbr: "PHI"))
        let result = vm.myFinalResults().first { $0.poolID == poolID }
        #expect(result?.rank == 1)
        #expect(result?.totalEntries == 3)
        #expect(result?.rrDelta == 30 - 10)
    }

    @Test func lastTwoBustingTheSameWeekSplitThePot() {
        let vm = decidedModel()
        vm.entriesByPool[poolID] = [entry("me"), entry("a"), entry("b")]
        // "b" misses week 1; "me" and "a" survive it, then both lose week 2.
        vm.gamesByWeek[2] = [
            game("w2", week: 2, at: monday.addingTimeInterval(6 * 86400), away: "PHI", home: "NYJ",
                 state: "post", winner: "NYJ")
        ]
        vm.picksByPool[poolID] = [pick("NE"), pick("BUF", user: "a"),
                                  pick("PHI", week: 2), pick("PHI", week: 2, user: "a")]
        let winners = Set(vm.poolWinners(poolID: poolID)?.map(\.entry.userID) ?? [])
        #expect(winners == ["me", "a"])
        let result = vm.myFinalResults().first { $0.poolID == poolID }
        #expect(result?.rank == 1)
        #expect(result?.rrDelta == 15 - 10)
    }

    @Test func concludedSeasonClosesPicksAndIgnoresLaterWeeks() {
        let vm = decidedModel(concludedAfterWeek: 1)
        vm.entriesByPool[poolID] = [entry("me"), entry("a")]
        vm.picksByPool[poolID] = [pick("NE"), pick("BUF", user: "a")]
        #expect(vm.registrationClosed)
        #expect(!vm.canPickTeam(poolID: poolID, week: 2, teamAbbr: "PHI"))
        // Both alive after the final counted week → split.
        #expect(Set(vm.poolWinners(poolID: poolID)?.map(\.entry.userID) ?? []) == ["me", "a"])
        #expect(vm.computedEliminationWeek(poolID: poolID, userID: "me") == nil)
    }
}
