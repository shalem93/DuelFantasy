import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized) struct DFSSubmittedPlayerTests {
    private let game = "401700123"
    private let tid = "ucl-20990105-sg-401700123-2000"
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "DFSSubmittedPlayerTests-" + UUID().uuidString)! }
    private var originals: [DFSPlayer] {
        let names = ["Bryan Mbeumo", "Bruno Fernandes", "Donyell Malen", "Diogo Dalot", "Mile Svilar", "Gianluca Mancini"]
        let salaries = [9400, 10800, 10700, 5200, 4500, 4400]
        let positions = ["MID", "MID", "FWD", "DEF", "GK", "DEF"]
        return names.indices.map { i in
            DFSPlayer(id: "ucl-4528\(i)", name: names[i], team: [0, 1, 3].contains(i) ? "MAN" : "ROMA",
                position: positions[i], salary: salaries[i], projectedPoints: 10, gameID: game, isConfirmedActive: true)
        }
    }
    private func entry(names: Bool = true) -> DFSEntryRecord {
        .init(id: "my-entry", tournamentID: tid, userID: "me", lineupPlayerIDs: originals.map(\.id),
            submittedAt: Date(), lineupTotalPoints: nil, displayName: nil,
            lineupPlayerSalaries: Dictionary(uniqueKeysWithValues: originals.map { ($0.id, $0.salary) }),
            lineupPlayerNames: names ? originals.map(\.name) : nil, lineupNumber: 1)
    }
    private func model(store: DFSSubmittedPlayerStore, pool: [DFSPlayer]? = nil) -> DFSViewModel {
        let vm = DFSViewModel(sport: "UCL"); vm.userID = "me"; vm.submittedPlayerStore = store
        vm.tournaments = [.init(id: tid, title: "ROMA @ MAN", league: "UCL", entryCount: 2000,
            lineupSize: 6, salaryCap: 50000, rosterSlots: ["MVP", "FLEX", "FLEX", "FLEX", "FLEX", "FLEX"],
            isSingleGame: true, tournamentType: .singleGame, gameID: game)]
        vm.slateGames = [.init(id: game, awayTeam: "ROMA", homeTeam: "MAN", startTime: DFSSlateDateScope.parseInstant("2099-01-05T20:00:00Z")!)]
        vm.players = pool ?? originals; vm.singleGamePlayers[game] = pool ?? originals
        return vm
    }

    @Test func fourMissingPlayersSurviveColdLaunchWithNamesPositionsGamesAndFrozenBudget() async throws {
        let storage = defaults()
        let old = model(store: .init(defaults: storage))
        old.rememberSubmittedPlayers(originals, tournamentID: tid)
        let current = model(store: .init(defaults: storage), pool: Array(originals.suffix(2)))
        let saved = entry()
        await current.restoreSubmittedPlayers(saved)
        #expect(current.prepareUpcomingLineupEdit(saved))
        #expect(current.selectedPlayerIDs == Set(saved.lineupPlayerIDs))
        #expect(current.mvpPlayerID == saved.lineupPlayerIDs[0])
        #expect(current.selectedPlayers.first?.id == saved.lineupPlayerIDs[0])
        #expect(current.selectedSalary == 49700)
        #expect(current.canSubmitLineup)
        #expect(current.selectedPlayersNeedingReview.count == 4)
        let byID = Dictionary(uniqueKeysWithValues: current.selectedPlayers.map { ($0.id, $0) })
        for original in originals {
            let restored = try #require(byID[original.id])
            #expect(restored.name == original.name && restored.position == original.position && restored.gameID == game)
            #expect(restored.salary == original.salary && restored.team == original.team)
        }
        #expect(!byID[originals[0].id]!.isConfirmedActive)
        #expect(current.activePlayers.count == 2) // no phantom new draft options
        let missing = try #require(byID[originals[1].id])
        current.removePlayer(missing)
        #expect(!current.selectedPlayerIDs.contains(missing.id))
        #expect(current.selectedPlayers.count == 5)
    }

    @Test func anotherDeviceRecoversExactIdentitiesFromTheFrozenBoardEvenWithoutSavedNames() async {
        let vm = model(store: .init(defaults: defaults()), pool: [])
        vm.accessToken = "test-token"
        let board = originals.map { DFSSubmittedPlayer($0) }
        await vm.restoreSubmittedPlayers(entry(names: false), loadBoard: { _, _ in board })
        #expect(vm.prepareUpcomingLineupEdit(entry(names: false)))
        #expect(vm.selectedPlayers.map(\.name).sorted() == originals.map(\.name).sorted())
        #expect(vm.selectedSalary == 49700)
        #expect(vm.players.isEmpty && vm.singleGamePlayers[game]?.isEmpty == true)
        #expect(vm.selectedPlayers.allSatisfy { !$0.isConfirmedActive })
    }

    @Test func wrongGameAndSameNameDifferentIDCannotReplaceTheSavedAthlete() async {
        let vm = model(store: .init(defaults: defaults()), pool: [])
        vm.accessToken = "test-token"
        let original = originals[0]
        let wrongGame = DFSSubmittedPlayer(id: original.id, name: original.name, team: "MAN", position: "MID", salary: 9400, gameID: "other-game")
        let otherID = DFSSubmittedPlayer(id: "ucl-another-athlete", name: original.name, team: "MAN", position: "MID", salary: 9400, gameID: game)
        await vm.restoreSubmittedPlayers(entry(names: false), loadBoard: { _, _ in [wrongGame, otherID] }, legacyLookup: { id, _, _ in
            DFSPlayer(id: id, name: id, team: "—", position: "UTIL", salary: 0, projectedPoints: 0)
        })
        #expect(vm.prepareUpcomingLineupEdit(entry(names: false)))
        #expect(vm.selectedPlayerIDs == Set(originals.map(\.id)))
        #expect(vm.mvpPlayerID == original.id)
        #expect(vm.selectedPlayers.allSatisfy { $0.name == "Player unavailable" })
        #expect(!vm.canSubmitLineup)
        vm.removePlayer(vm.selectedPlayers[0])
        #expect(vm.selectedPlayerIDs.count == 5)
    }

    @Test func aFeedPlaceholderCannotOverwriteAcceptedDetailsOrBeDrafted() {
        let store = DFSSubmittedPlayerStore(defaults: defaults())
        let vm = model(store: store)
        vm.rememberSubmittedPlayers(originals, tournamentID: tid)
        let placeholders = originals.map { DFSPlayer(id: $0.id, name: $0.id, team: "—", position: "UTIL", salary: 3500, projectedPoints: 0) }
        vm.players = placeholders; vm.singleGamePlayers[game] = placeholders
        #expect(vm.prepareUpcomingLineupEdit(entry()))
        #expect(vm.activePlayers.isEmpty)
        #expect(vm.selectedPlayers.allSatisfy { DFSSubmittedPlayer.hasName($0.name) && $0.gameID == game })
        #expect(vm.selectedSalary == 49700)
        vm.removePlayer(vm.selectedPlayers[0])
        vm.togglePlayer(placeholders[0])
        #expect(vm.selectedPlayerIDs.count == 5)
    }

    @Test func accountAndContestScopesSurviveRestartWithoutLeakingOrChangingAnOlderGame() {
        let storage = defaults(), first = DFSSubmittedPlayerStore(defaults: defaults())
        first.save(originals.map { DFSSubmittedPlayer($0) }, userID: "other", tournamentID: tid)
        let store = DFSSubmittedPlayerStore(defaults: storage)
        store.save(originals.map { DFSSubmittedPlayer($0) }, userID: "ME", tournamentID: tid)
        let tomorrow = DFSSubmittedPlayer(id: originals[0].id, name: originals[0].name, team: "MAN", position: "MID", salary: 12000, gameID: "tomorrow")
        store.save([tomorrow], userID: "me", tournamentID: "ucl-tomorrow")
        let reopened = DFSSubmittedPlayerStore(defaults: storage)
        #expect(reopened.players(userID: "me", tournamentID: tid)[originals[0].id]?.salary == 9400)
        #expect(reopened.players(userID: "me", tournamentID: tid)[originals[0].id]?.gameID == game)
        #expect(reopened.players(userID: "other", tournamentID: tid).isEmpty)
        #expect(reopened.players(userID: "me", tournamentID: "ucl-tomorrow")[originals[0].id]?.salary == 12000)
    }

    @Test func delayedIdentityReadCannotCrossAnAccountChangeEvenBackToTheSameAccount() async {
        let store = DFSSubmittedPlayerStore(defaults: defaults()), vm = model(store: .init(defaults: defaults()), pool: [])
        vm.submittedPlayerStore = store; vm.accessToken = "test-token"
        let board = originals.map { DFSSubmittedPlayer($0) }
        await vm.restoreSubmittedPlayers(entry(names: false), loadBoard: { _, _ in
            await MainActor.run { vm.userID = "other"; vm.userID = "me" }
            return board
        })
        #expect(store.players(userID: "me", tournamentID: tid).isEmpty)
        #expect(vm.selectedSubmittedPlayers.isEmpty)
    }

    @Test func removedGolfSlugKeepsItsOriginalPriceAndCannotBePickedAgainUnderARealID() throws {
        let store = DFSSubmittedPlayerStore(defaults: defaults())
        let vm = DFSViewModel(sport: "PGA"); vm.userID = "me"; vm.submittedPlayerStore = store
        let tid = "pga-401999999-2000"
        let old = DFSPlayer(id: "pga-dk-wyndham-clark", name: "Wyndham Clark", team: "USA", position: "G", salary: 7800, projectedPoints: 20, gameID: "401999999")
        let current = DFSPlayer(id: "pga-5467", name: "Wyndham Clark", team: "USA", position: "G", salary: 8500, projectedPoints: 20, gameID: "401999999")
        vm.tournaments = [.init(id: tid, title: "Golf", league: "PGA", entryCount: 2000, lineupSize: 6, salaryCap: 50000)]
        vm.slateGames = [.init(id: "401999999", awayTeam: "", homeTeam: "", startTime: .distantFuture)]
        vm.players = [current]; vm.rememberSubmittedPlayers([old], tournamentID: tid)
        let saved = DFSEntryRecord(id: "golf-entry", tournamentID: tid, userID: "me", lineupPlayerIDs: [old.id], submittedAt: nil, lineupTotalPoints: nil, displayName: nil,
            lineupPlayerSalaries: [old.id: 7800], lineupPlayerNames: [old.name], lineupNumber: 1)
        #expect(vm.prepareUpcomingLineupEdit(saved))
        let restored = try #require(vm.selectedPlayers.first)
        #expect(restored.name == old.name && restored.salary == 7800 && restored.position == "G")
        #expect(restored.gameID == old.gameID && vm.selectedSalary == 7800)
        #expect(!vm.canFillSlot(current))
        vm.togglePlayer(current)
        #expect(vm.selectedPlayerIDs == [old.id])
        vm.removePlayer(restored); vm.togglePlayer(current)
        #expect(vm.selectedPlayerIDs == [current.id])
    }
    @Test func savedGameMetadataKeepsStartedPlayersLockedDuringLateSwap() throws {
        let store = DFSSubmittedPlayerStore(defaults: defaults())
        let vm = DFSViewModel(sport: "UCL"); vm.userID = "me"; vm.submittedPlayerStore = store
        let tid = "ucl-20990105-2000"
        let early = DFSPlayer(id: "ucl-early", name: "Early Keeper", team: "A", position: "GK", salary: 4000, projectedPoints: 5, gameID: "early")
        let late = DFSPlayer(id: "ucl-late", name: "Late Forward", team: "B", position: "FWD", salary: 6000, projectedPoints: 10, gameID: "late")
        vm.tournaments = [.init(id: tid, title: "Main", league: "UCL", entryCount: 2000, lineupSize: 2, salaryCap: 50000,
            rosterSlots: ["GK", "FWD"])]
        vm.slateGames = [.init(id: "early", awayTeam: "A", homeTeam: "C", startTime: .distantPast),
            .init(id: "late", awayTeam: "B", homeTeam: "D", startTime: .distantFuture)]
        vm.players = [late]; vm.rememberSubmittedPlayers([early, late], tournamentID: tid)
        let saved = DFSEntryRecord(id: "late-swap", tournamentID: tid, userID: "me", lineupPlayerIDs: [early.id, late.id], submittedAt: nil, lineupTotalPoints: nil, displayName: nil,
            lineupPlayerSalaries: [early.id: 4000, late.id: 6000], lineupPlayerNames: [early.name, late.name], lineupNumber: 1)
        vm.userEntryRecords[tid] = [saved]
        vm.selectTournament(tid)
        let keeper = try #require(vm.selectedPlayers.first { $0.id == early.id })
        #expect(keeper.gameID == "early" && vm.isPlayerLocked(keeper))
        vm.removePlayer(keeper)
        #expect(vm.selectedPlayerIDs.contains(keeper.id))
        vm.removePlayer(late)
        #expect(vm.selectedPlayerIDs == [early.id])
        #expect(vm.selectedSalary == 4000)
    }

    @Test func currentConfirmedBenchStatusDoesNotDissolveAnAcceptedPick() {
        var pool = originals
        pool[0].isConfirmedActive = false
        let vm = model(store: .init(defaults: defaults()), pool: pool)
        #expect(vm.prepareUpcomingLineupEdit(entry()))
        #expect(vm.selectedPlayersNeedingReview.map(\.id) == [pool[0].id])
        #expect(vm.selectedPlayers.first?.name == pool[0].name)
        #expect(vm.selectedSalary == 49700 && vm.selectedPlayerIDs.count == 6)
    }

    @Test func metadataRefreshKeepsAnInProgressReplacementAndRejectsGenericGolfNames() {
        let replacement = DFSPlayer(id: "ucl-replacement", name: "Replacement Forward", team: "ROMA", position: "FWD", salary: 1000, projectedPoints: 5, gameID: game)
        let vm = model(store: .init(defaults: defaults()), pool: originals + [replacement])
        #expect(vm.prepareUpcomingLineupEdit(entry()))
        vm.removePlayer(vm.selectedPlayers.first { $0.id == originals[1].id }!)
        vm.togglePlayer(replacement)
        vm.seedSubmittedPlayers(entry())
        vm.players = []; vm.singleGamePlayers[game] = []
        #expect(vm.selectedPlayerIDs.contains(replacement.id))
        #expect(!vm.selectedPlayerIDs.contains(originals[1].id))
        #expect(vm.selectedPlayers.first { $0.id == replacement.id }?.name == replacement.name)
        #expect(vm.selectedSalary == 39900)
        #expect(!DFSSubmittedPlayer.hasName("Golfer 5467"))
        #expect(!DFSSubmittedPlayer.hasName("Golfer #5467"))
    }

}
