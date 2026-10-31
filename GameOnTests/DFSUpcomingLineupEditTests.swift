import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct DFSUpcomingLineupEditTests {
    private func setup(sport: String = "CFB", cached: Bool = true, locked: Bool = false, singleGame: Bool = true) -> (DFSViewModel, DFSEntryRecord, DFSEntryRecord) {
        let vm = DFSViewModel(sport: sport)
        vm.userID = "me"
        let prefix = sport.lowercased()
        let id = sport == "NASCAR" ? "nascar-game-2000" : "\(prefix)-20990105\(singleGame ? "-sg-game" : "")-2000"
        vm.tournaments = [.init(id: id, title: "ASU @ BYU", league: sport, entryCount: 2000,
            lineupSize: 2, salaryCap: 50000, isSingleGame: singleGame, tournamentType: singleGame ? .singleGame : .main, gameID: singleGame ? "game" : nil)]
        vm.slateGames = [.init(id: "game", awayTeam: "ASU", homeTeam: "BYU", startTime: Date().addingTimeInterval(locked ? -60 : 86400))]
        let players = (1...4).map { DFSPlayer(id: "\(prefix)-qa-\($0)", name: "Player \($0)", team: "ASU", position: "F",
            salary: 5000, projectedPoints: 10, gameID: "game") }
        vm.players = players
        vm.singleGamePlayers["game"] = players
        func entry(_ number: Int) -> DFSEntryRecord {
            let mine = Array(players[((number-1)*2)..<(number*2)])
            return .init(id: "entry-\(number)", tournamentID: id, userID: "me", lineupPlayerIDs: mine.map(\.id),
                submittedAt: Date(), lineupTotalPoints: nil, displayName: nil,
                lineupPlayerSalaries: Dictionary(uniqueKeysWithValues: mine.map { ($0.id, $0.salary) }),
                lineupPlayerNames: mine.map(\.name), lineupNumber: number)
        }
        let first = entry(1), second = entry(2)
        if cached { vm.userEntryRecords[id] = [first, second] }
        return (vm, first, second)
    }

    @Test func editLoadsThatExactSavedLineupAndKeepsItsUpdateIdentity() {
        for sport in ["CFB", "WNBA", "NBA", "NASCAR"] {
            let (vm, first, second) = setup(sport: sport, singleGame: sport != "NASCAR")
            vm.selectTournament(first.tournamentID, lineupNumber: 1)
            let originalRR = vm.rrScore
            #expect(vm.prepareUpcomingLineupEdit(second))
            #expect(vm.activeTournamentID == second.tournamentID)
            #expect(vm.activeLineupNumber == 2 && vm.editingLineupNumber == 2)
            #expect(vm.selectedPlayerIDs == Set(second.lineupPlayerIDs))
            #expect(vm.mvpPlayerID == (sport == "NASCAR" ? nil : second.lineupPlayerIDs.first))
            #expect(vm.userEntryRecords[second.tournamentID]?.count == 2)
            #expect(vm.rrScore == originalRR)
            #expect(vm.prepareUpcomingLineupEdit(first))
            #expect(vm.editingLineupNumber == 1 && vm.selectedPlayerIDs == Set(first.lineupPlayerIDs))
        }
    }

    @Test func serverRestoredEntryIsCachedBeforeLoadingItsSavedLineup() {
        let (vm, _, entry) = setup(cached: false)
        #expect(vm.prepareUpcomingLineupEdit(entry))
        #expect(vm.entryRecord(for: entry.tournamentID, lineupNumber: 2)?.id == entry.id)
        #expect(vm.selectedPlayerIDs == Set(entry.lineupPlayerIDs))
        #expect(vm.editingLineupNumber == 2)
    }

    @Test func tappingAStaleUpcomingCardCannotOpenALockedLineup() {
        let (vm, _, entry) = setup(locked: true)
        vm.activeTournamentID = "previous-context"
        vm.selectedPlayerIDs = ["unsaved-player"]
        #expect(!vm.prepareUpcomingLineupEdit(entry))
        #expect(vm.error == "This contest has locked.")
        #expect(vm.activeTournamentID == "previous-context")
        #expect(vm.selectedPlayerIDs == ["unsaved-player"] && vm.editingLineupNumber == nil)
    }

    @Test func anotherAccountOrSportCannotEditTheEntry() {
        let (vm, _, entry) = setup()
        vm.userID = "different-account"
        #expect(!vm.prepareUpcomingLineupEdit(entry))
        vm.userID = "me"
        let wrongSport = DFSViewModel(sport: "NBA")
        wrongSport.userID = "me"
        #expect(!wrongSport.prepareUpcomingLineupEdit(entry))
        #expect(wrongSport.editingLineupNumber == nil)
    }
}
