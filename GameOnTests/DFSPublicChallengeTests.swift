import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct DFSPublicChallengeTests {
    private func slate() -> DFSViewModel {
        let vm = DFSViewModel(sport: "NBA")
        vm.slateGames = [.init(id: "match", awayTeam: "WSH", homeTeam: "CHA", startTime: Date().addingTimeInterval(86400))]
        return vm
    }

    private func tournament(_ id: String, size: Int = 2000, singleGame: Bool = true) -> DFSTournament {
        .init(id: id, title: singleGame ? "WSH @ CHA" : "Main Slate", league: "NBA", entryCount: size,
              lineupSize: singleGame ? 6 : 8, salaryCap: 50000, isSingleGame: singleGame,
              tournamentType: singleGame ? .singleGame : .main, gameID: singleGame ? "match" : nil)
    }

    private func enter(_ tournament: DFSTournament, in vm: DFSViewModel, count: Int = 1) {
        vm.enteredTournamentIDs.insert(tournament.id)
        vm.userEntryRecords[tournament.id] = (1...count).map { number in
            .init(id: "\(tournament.id)-entry-\(number)", tournamentID: tournament.id, userID: "me",
                  lineupPlayerIDs: ["nba-player"], submittedAt: Date(), lineupTotalPoints: nil,
                  displayName: "Me", lineupPlayerSalaries: nil, lineupPlayerNames: nil, lineupNumber: number)
        }
    }

    @Test func challengeIsAvailableAtLineupLimitsForClassicAndSingleGame() {
        let vm = slate()
        let single = tournament("nba-future-sg-match-2000")
        let main = tournament("nba-future-main-2000", singleGame: false)
        vm.tournaments = [single, main]
        enter(single, in: vm, count: 5)
        enter(main, in: vm, count: 5)
        #expect(!vm.canAddLineup(to: single.id))
        #expect(!vm.canAddLineup(to: main.id))
        #expect(vm.challengeablePublicTournaments(matching: single.id).map(\.id) == [single.id])
        #expect(vm.challengeablePublicTournaments(matching: main.id).map(\.id) == [main.id])
        #expect(vm.inviteTitle(forTournamentID: single.id) == "NBA WSH @ CHA · 2K")
        #expect(vm.inviteTitle(forTournamentID: main.id) == "NBA Main Slate · 2K")
    }

    @Test func fiveEntryLimitIsIndependentForEachSlateAndFieldSize() {
        let vm = slate()
        let fullIDs = ["nba-future-main-2000", "nba-future-main-3", "nba-future-sg-match-2000",
                       "nba-future-evening-2000", "nba-future-sg-other-2000"]
        for id in fullIDs { enter(tournament(id), in: vm, count: 5) }
        // Even with 25 entries, another size, game, window or day is enterable.
        for id in ["nba-future-main-5", "nba-future-sg-match-3", "nba-future-sg-third-2000",
                   "nba-future-night-2000", "nba-next-main-2000"] {
            #expect(vm.canAddLineup(to: id))
        }
        for id in fullIDs { #expect(!vm.canAddLineup(to: id)) }
    }

    @Test func smallFieldInstancesShareFiveEntryLimitAndWithdrawalFreesSlot() {
        let vm = slate()
        let base = "nba-future-sg-match-h2h"
        let ids = [base, base + "-i2", base + "-i3", base + "-i10", base + "-i12"]
        for id in ids { enter(tournament(id, size: 2), in: vm) }
        #expect(vm.lineupsInTournament(base) == 5)
        #expect(!vm.canAddLineup(to: base + "-i15"))
        vm.userEntryRecords[base + "-i3"] = []
        #expect(vm.lineupsInTournament(base) == 4)
        #expect(vm.canAddLineup(to: base + "-i15"))
    }

    @Test func targetsTheEnteredInstanceAndFieldSizeWithoutDuplicates() {
        let vm = slate()
        let base = tournament("nba-future-sg-match-2", size: 2)
        let second = tournament(base.id + "-i2", size: 2)
        let tenth = tournament(base.id + "-i10", size: 2)
        let otherSize = tournament("nba-future-sg-match-3", size: 3)
        vm.tournaments = [base, tenth, second, second, otherSize]
        for t in [second, tenth, otherSize] { enter(t, in: vm) }
        #expect(vm.challengeablePublicTournaments(matching: base.id).map(\.id) == [second.id, tenth.id])
        #expect(vm.challengeablePublicTournaments(matching: tenth.id, includeInstances: false).map(\.id) == [tenth.id])
        #expect(vm.challengeablePublicTournaments(matching: base.id, includeInstances: false).isEmpty)
        #expect(vm.inviteTitle(forTournamentID: tenth.id) == "NBA WSH @ CHA · H2H")
    }

    @Test func privateParentAndWithdrawnEntryDoNotOfferPublicInvites() {
        let vm = slate()
        let t = tournament("nba-future-sg-match-2000")
        vm.tournaments = [t]
        vm.enteredTournamentIDs = [t.id] // Private-only parent stub, no public entry.
        #expect(vm.challengeablePublicTournaments(matching: t.id).isEmpty)
        enter(t, in: vm)
        #expect(vm.challengeablePublicTournaments(matching: t.id).count == 1)
        vm.userEntryRecords[t.id] = []
        #expect(vm.challengeablePublicTournaments(matching: t.id).isEmpty)
    }

    @Test func lockedSettledAndUnloadedSlatesCannotBeChallenged() throws {
        let vm = slate()
        let t = tournament("nba-future-sg-match-2000")
        vm.tournaments = [t]
        enter(t, in: vm)
        let upcoming = vm.slateGames
        vm.slateGames = [.init(id: "match", awayTeam: "WSH", homeTeam: "CHA", startTime: Date().addingTimeInterval(-60), state: "in")]
        #expect(vm.challengeablePublicTournaments(matching: t.id).isEmpty)
        vm.slateGames = upcoming
        vm.settledTournamentData = try JSONEncoder().encode(Set([t.id]))
        #expect(vm.challengeablePublicTournaments(matching: t.id).isEmpty)
        vm.settledTournamentData = Data()
        vm.slateGames = []
        #expect(vm.challengeablePublicTournaments(matching: t.id).isEmpty)
    }
}
