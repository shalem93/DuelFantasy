import Foundation
import Testing
@testable import DuelFantasy

@MainActor struct DFSSlateRolloverTests {
    private let mainID = "nba-20261111-2000"
    private let showdownID = "nba-20261111-sg-401909967-2000"
    private let oldID = "nba-20261110-sg-401909965-2000"

    private var pricedPlayer: DFSPlayer {
        .init(id: "nba-tatum", name: "Jayson Tatum", team: "BOS", position: "SF",
              salary: 10300, projectedPoints: 47, gameID: "401909968")
    }

    private func tournament(_ id: String, singleGame: Bool = false) -> DFSTournament {
        .init(id: id, title: singleGame ? "Showdown" : "NBA Grand Tournament",
              league: "NBA", entryCount: 2000, lineupSize: singleGame ? 6 : 8,
              salaryCap: 50000, isSingleGame: singleGame,
              tournamentType: singleGame ? .singleGame : .main)
    }

    private func model() -> DFSViewModel {
        // A preloaded priced board isolates the selection transition from
        // external salary and injury calls.
        let sameSlate = DFSSlateGame(id: "401909968", awayTeam: "BOS", homeTeam: "ATL",
            startTime: DFSSlateDateScope.parseInstant("2026-11-12T00:30:00Z")!, state: "pre")
        let nextSlate = DFSSlateGame(id: "next-day", awayTeam: "LAL", homeTeam: "PHX",
            startTime: DFSSlateDateScope.parseInstant("2026-11-13T00:30:00Z")!, state: "pre")
        let nextPlayer = DFSPlayer(id: "next-day-player", name: "Next Day", team: "LAL", position: "SG",
            salary: 5000, projectedPoints: 30, gameID: nextSlate.id)
        let slate = DFSSlate(tournaments: [tournament(mainID), tournament(showdownID, singleGame: true)],
                             includedGames: [sameSlate, nextSlate], players: [pricedPlayer, nextPlayer])
        return DFSViewModel(sport: "NBA", slateProvider: PreloadedDFSSlateProvider(slate: slate))
    }

    @Test func retryShowsTheNewBoardWhenThePreviousDaySelectionDisappears() async {
        let vm = model()
        vm.tournaments = [tournament(oldID, singleGame: true)]
        vm.activeTournamentID = oldID
        vm.activeLineupNumber = 2
        vm.selectedPlayerIDs = ["old-player"]
        vm.mvpPlayerID = "old-player"
        vm.selectedPositionFilter = "C"
        vm.selectedGameFilter = "401909965"

        await vm.loadSlate(force: true)

        #expect(vm.hasAttemptedLoad && vm.error == nil)
        #expect(vm.activeTournamentID == mainID && vm.tournament?.id == mainID)
        #expect(vm.activeLineupNumber == 1)
        #expect(vm.selectedPlayerIDs.isEmpty && vm.mvpPlayerID == nil)
        #expect(vm.selectedPositionFilter == nil && vm.selectedGameFilter == nil)
        #expect(vm.filteredPlayers.map(\.id) == [pricedPlayer.id])
        #expect(vm.filteredPlayers.first?.salary == 10300)
    }

    @Test func refreshKeepsASelectionThatStillExistsOnTheNewBoard() async {
        let vm = model()
        vm.tournaments = [tournament(showdownID, singleGame: true)]
        vm.activeTournamentID = showdownID
        vm.activeLineupNumber = 2
        vm.selectedPlayerIDs = [pricedPlayer.id]
        vm.mvpPlayerID = pricedPlayer.id

        await vm.loadSlate(force: true)

        #expect(vm.activeTournamentID == showdownID && vm.tournament?.id == showdownID)
        #expect(vm.activeLineupNumber == 2)
        #expect(vm.selectedPlayerIDs == [pricedPlayer.id] && vm.mvpPlayerID == pricedPlayer.id)
    }
}
