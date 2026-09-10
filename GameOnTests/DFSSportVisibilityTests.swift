import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized)
@MainActor
struct DFSSportVisibilityTests {
    private func slate(sport: String = "UCL", start: Date = Date().addingTimeInterval(-3 * 3600), state: String = "post") -> DFSViewModel {
        let vm = DFSViewModel(sport: sport)
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "America/New_York")!
        formatter.dateFormat = "yyyyMMdd"
        let day = formatter.string(from: start.addingTimeInterval(-4 * 3600))
        vm.slateGames = [DFSSlateGame(id: "match", awayTeam: "ARS", homeTeam: "NAP", startTime: start, state: state)]
        vm.tournaments = [2, 3, 5, 10, 2000].map { size in
            DFSTournament(id: "\(sport.lowercased())-\(day)-sg-match-\(size)", title: "ARS @ NAP", league: sport,
                          entryCount: size, lineupSize: 6, salaryCap: 50000, isSingleGame: true,
                          tournamentType: .singleGame, gameID: "match")
        }
        vm.hasAttemptedLoad = true
        return vm
    }

    private func privateContest(_ parent: String) -> DFSPrivateContest {
        DFSPrivateContest(id: UUID(), parentTournamentID: parent, name: "Friends", createdBy: UUID(),
                          inviteCode: "TEST", maxMembers: 10, createdAt: Date())
    }

    @Test func finishedUnenteredUCLSlateCollapses() {
        let vm = slate()
        #expect(!vm.tournaments.isEmpty)
        #expect(vm.availableTournaments.isEmpty)
        #expect(!vm.shouldShowSportPill(wasVisible: true))
    }

    @Test func settlingEnteredSizeDoesNotLeaveOtherSizesVisible() throws {
        let vm = slate()
        let entered = vm.tournaments.last!.id
        vm.enteredTournamentIDs = [entered]
        #expect(vm.shouldShowSportPill(wasVisible: true)) // Remain reachable while grading.
        vm.settledTournamentData = try JSONEncoder().encode(Set([entered]))
        #expect(!vm.shouldShowSportPill(wasVisible: true))
        #expect(vm.tournaments.count == 5)
        #expect(vm.enteredTournamentIDs.contains(entered)) // Visibility doesn't delete entries.
    }

    @Test func savedResultHidesStaleEnteredID() throws {
        let vm = slate()
        let entered = vm.tournaments.last!.id
        vm.enteredTournamentIDs = [entered]
        vm.dfsHistoryData = try JSONEncoder().encode([
            DFSResult(id: UUID(), tournamentTitle: "UCL", rank: 1, totalEntries: 2000,
                      lineupPoints: 80, rrDelta: 1000, loggedAt: Date(), tournamentId: entered)
        ])
        #expect(vm.settledTournaments.isEmpty)
        #expect(!vm.shouldShowSportPill(wasVisible: true))
        #expect(vm.dfsHistory.count == 1)
    }

    @Test func upcomingEPLAndLaterShowdownRemainVisible() {
        let vm = slate(sport: "EPL", start: Date().addingTimeInterval(2 * 24 * 3600), state: "pre")
        #expect(vm.shouldShowSportPill(wasVisible: false))
        let later = DFSSlateGame(id: "later", awayTeam: "FUL", homeTeam: "LIV", startTime: Date().addingTimeInterval(3600))
        let ucl = slate()
        ucl.slateGames.append(later)
        ucl.tournaments.append(DFSTournament(id: "ucl-upcoming-sg-later-2000", title: "Later", league: "UCL",
                                            entryCount: 2000, lineupSize: 6, salaryCap: 50000,
                                            isSingleGame: true, tournamentType: .singleGame, gameID: later.id))
        #expect(ucl.shouldShowSportPill(wasVisible: false))
    }

    @Test func liveEntryStaysVisibleAcrossSlateRollover() {
        let vm = slate(start: Date().addingTimeInterval(-3600), state: "in")
        vm.enteredTournamentIDs = [vm.tournaments.last!.id]
        #expect(vm.shouldShowSportPill(wasVisible: true))
        vm.tournaments = []
        vm.slateGames = []
        #expect(vm.shouldShowSportPill(wasVisible: true))
    }

    @Test func eachSportUpdatesAfterItsOwnLoadAndRefreshDoesNotResurrectEmptyPills() {
        let ucl = slate()
        let nba = DFSViewModel(sport: "NBA")
        nba.isLoading = true
        #expect(!ucl.shouldShowSportPill(wasVisible: true))
        #expect(!nba.shouldShowSportPill(wasVisible: false))
        ucl.isLoading = true
        #expect(!ucl.shouldShowSportPill(wasVisible: false))
        #expect(ucl.shouldShowSportPill(wasVisible: true)) // Hold a visible sport during its own refresh.
        ucl.isLoading = false
        #expect(!ucl.shouldShowSportPill(wasVisible: true))
    }

    @Test func privateOnlyContestKeepsPillUntilFinished() throws {
        let vm = slate(start: Date().addingTimeInterval(-3600), state: "in")
        let parent = vm.tournaments.first!.id
        vm.myPrivateContests = [privateContest(parent)]
        vm.enteredTournamentIDs = [parent] // Private parent stub, no public entry.
        #expect(vm.activePrivateContests.count == 1)
        #expect(vm.shouldShowSportPill(wasVisible: true))
        vm.settledTournamentData = try JSONEncoder().encode(Set([parent]))
        #expect(vm.activePrivateContests.isEmpty)
        #expect(!vm.shouldShowSportPill(wasVisible: true))
    }

    @Test func stalePrivateParentCannotKeepEmptySlateVisible() {
        let vm = slate(start: Date().addingTimeInterval(-24 * 3600))
        let parent = vm.tournaments.first!.id
        vm.myPrivateContests = [privateContest(parent)]
        vm.enteredTournamentIDs = [parent]
        #expect(vm.activePrivateContests.isEmpty)
        #expect(!vm.shouldShowSportPill(wasVisible: true))
    }

    @Test func selectionFollowsVisiblePillsUnlessAllSportsExpanded() {
        #expect(DFSSport.pillSelection(.ucl, visible: [.mlb, .epl], expanded: false) == .mlb)
        #expect(DFSSport.pillSelection(.epl, visible: [.mlb, .epl], expanded: false) == .epl)
        #expect(DFSSport.pillSelection(.ucl, visible: [.mlb, .epl], expanded: true) == .ucl)
        #expect(DFSSport.pillSelection(.ucl, visible: [], expanded: false) == .ucl)
    }
}
