import Foundation
import Testing
@testable import DuelFantasy

@MainActor struct DFSLineupDraftTests {
    private let tid = "nhl-20991118-2000"
    private let otherID = "nhl-20991118-3"
    private let game = DFSSlateGame(id: "game", awayTeam: "NJ", homeTeam: "BOS",
        startTime: Date().addingTimeInterval(86400), state: "pre")
    private var picks: [DFSPlayer] {
        [("Jack Hughes", "C", 8200), ("Nico Hischier", "C", 5200), ("David Pastrnak", "W", 7700)]
            .enumerated().map { index, row in
                DFSPlayer(id: "nhl-p\(index)", name: row.0, team: "NJ", position: row.1,
                    salary: row.2, projectedPoints: 15, gameID: "game")
            }
    }
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("draft-test-\(UUID())", isDirectory: true)
    }
    private func model(_ directory: URL, owner: String = "me", single: Bool = false, locked: Bool = false) -> DFSViewModel {
        let vm = DFSViewModel(sport: "NHL")
        vm.userID = owner
        vm.lineupDraftStore = DFSLineupDraftStore(directory: directory)
        vm.tournaments = [tid, otherID].map {
            .init(id: $0, title: "NHL", league: "NHL", entryCount: 2000,
                lineupSize: single ? 6 : 9, salaryCap: 50000,
                rosterSlots: single ? ["MVP", "FLEX", "FLEX", "FLEX", "FLEX", "FLEX"] : nil, isSingleGame: single,
                tournamentType: single ? .singleGame : .main, gameID: single ? "game" : nil)
        }
        vm.slateGames = [locked ? .init(id: game.id, awayTeam: "NJ", homeTeam: "BOS", startTime: .distantPast, state: "in") : game]
        vm.players = picks
        if single { vm.singleGamePlayers[game.id] = picks }
        return vm
    }
    private func openNew(_ vm: DFSViewModel, id: String? = nil) -> DFSLineupDraftContext? {
        // Exactly the lobby Join path, followed by the shared builder's onAppear.
        vm.selectTournament(id ?? tid)
        vm.editingLineupNumber = nil
        vm.clearLineupForNewEntry()
        return vm.beginLineupEditing()
    }
    private func savedEntry(_ vm: DFSViewModel, number: Int = 1) -> DFSEntryRecord {
        .init(id: "entry-\(number)", tournamentID: tid, userID: vm.userID!, lineupPlayerIDs: [picks[0].id],
            submittedAt: Date(), lineupTotalPoints: nil, displayName: nil,
            lineupPlayerSalaries: [picks[0].id: picks[0].salary], lineupPlayerNames: [picks[0].name], lineupNumber: number)
    }

    @Test func swipeBackAndJoinTheSameTournamentRestoresThePartialLineup() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let vm = model(dir)
        let context = try #require(openNew(vm))
        let rr = vm.rrScore
        vm.togglePlayer(picks[0]); vm.togglePlayer(picks[1])
        vm.selectedPositionFilter = "W"
        vm.selectedGameFilter = game.id
        vm.endLineupEditing(context)
        #expect(!vm.isEditingLineup)
        _ = openNew(vm)
        #expect(vm.selectedPlayerIDs == Set(picks.prefix(2).map(\.id)))
        #expect(vm.selectedPlayers.count == 2 && vm.selectedSalary == 13400)
        #expect(vm.selectedPositionFilter == "W" && vm.selectedGameFilter == game.id)
        #expect(vm.userEntryRecords.isEmpty && vm.enteredTournamentIDs.isEmpty && vm.rrScore == rr)
    }

    @Test func pickAutosaveSurvivesNewModelAndRestoresMVPWithoutDismissal() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let vm = model(dir, single: true)
        let context = try #require(openNew(vm))
        vm.togglePlayer(picks[0]); vm.togglePlayer(picks[1]); vm.setMVP(picks[1])
        vm.saveLineupDraft(context) // pick/MVP onChange and app background hook
        let restarted = model(dir, owner: "ME", single: true)
        _ = openNew(restarted)
        #expect(restarted.selectedPlayerIDs == Set(picks.prefix(2).map(\.id)))
        #expect(restarted.mvpPlayerID == picks[1].id && restarted.selectedSalary == 16000)
    }

    @Test func draftScopesSeparateAccountsAndPublicContestSizes() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let vm = model(dir)
        let first = try #require(openNew(vm))
        vm.togglePlayer(picks[0]); vm.endLineupEditing(first)
        let second = try #require(openNew(vm, id: otherID))
        #expect(vm.selectedPlayerIDs.isEmpty)
        vm.togglePlayer(picks[1]); vm.endLineupEditing(second)
        _ = openNew(vm)
        #expect(vm.selectedPlayerIDs == [picks[0].id])
        let other = model(dir, owner: "someone-else")
        _ = openNew(other)
        #expect(other.selectedPlayerIDs.isEmpty)
        vm.userID = "someone-else"
        vm.endLineupEditing(first)
        #expect(vm.selectedPlayerIDs.isEmpty && !vm.isEditingLineup)
        _ = openNew(vm)
        #expect(vm.selectedPlayerIDs.isEmpty)
    }

    @Test func cancelledEditResumesWithoutChangingTheSubmittedEntryOrNextNewEntry() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let vm = model(dir)
        let entry = savedEntry(vm)
        #expect(vm.prepareUpcomingLineupEdit(entry))
        let context = try #require(vm.beginLineupEditing())
        vm.togglePlayer(picks[1]); vm.endLineupEditing(context)
        #expect(vm.userEntryRecords[tid]?.first?.lineupPlayerIDs == entry.lineupPlayerIDs)
        let new = try #require(openNew(vm))
        #expect(vm.selectedPlayerIDs.isEmpty && vm.editingLineupNumber == nil)
        vm.endLineupEditing(new)
        #expect(vm.prepareUpcomingLineupEdit(entry))
        _ = vm.beginLineupEditing()
        #expect(vm.selectedPlayerIDs == Set(picks.prefix(2).map(\.id)))
        #expect(vm.editingLineupNumber == 1)
        let second = savedEntry(vm, number: 2)
        #expect(vm.prepareUpcomingLineupEdit(second))
        _ = vm.beginLineupEditing()
        #expect(vm.selectedPlayerIDs == Set(second.lineupPlayerIDs))
        #expect(vm.editingLineupNumber == 2)
    }

    @Test func successfulSubmissionConsumesOnlyThatDraftAndCannotBeRecreatedOnDismiss() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let vm = model(dir)
        let context = try #require(openNew(vm))
        vm.togglePlayer(picks[0]); vm.saveLineupDraft(context)
        #expect(vm.lineupDraftStore.load(context) != nil)
        vm.discardLineupDraft(context) // invoked only after the entry save succeeds
        vm.saveLineupDraft(context); vm.endLineupEditing(context)
        #expect(!vm.isEditingLineup && vm.lineupDraftStore.load(context) == nil)
        _ = openNew(vm)
        #expect(vm.selectedPlayerIDs.isEmpty)
    }

    @Test func refreshedPoolKeepsDraftNamesWhileUsingCurrentPrices() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let vm = model(dir)
        let context = try #require(openNew(vm))
        vm.togglePlayer(picks[0]); vm.togglePlayer(picks[1]); vm.endLineupEditing(context)
        let reopened = model(dir)
        reopened.players = [.init(id: picks[0].id, name: picks[0].name, team: "NJ", position: "C",
            salary: 8500, projectedPoints: 16, gameID: game.id)]
        _ = openNew(reopened)
        #expect(reopened.selectedPlayerIDs == Set(picks.prefix(2).map(\.id)))
        #expect(Set(reopened.selectedPlayers.map(\.name)) == Set(picks.prefix(2).map(\.name)))
        #expect(reopened.selectedSalary == 13700)
        #expect(reopened.players.count == 1) // restored identities don't become new draft options
    }

    @Test func lockedTournamentNeverResumesAnUnsubmittedDraft() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let vm = model(dir, single: true)
        let context = try #require(openNew(vm))
        vm.togglePlayer(picks[0]); vm.endLineupEditing(context)
        let locked = model(dir, single: true, locked: true)
        #expect(openNew(locked) == nil)
        #expect(locked.selectedPlayerIDs.isEmpty)
    }

    @Test func privateDraftNeverLeaksIntoPublicOrAnotherPrivateLineup() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let vm = model(dir, owner: UUID().uuidString)
        let privateContest = DFSPrivateContest(id: UUID(), parentTournamentID: tid, name: "Friends",
            createdBy: UUID(), inviteCode: "DRAFT", maxMembers: 10, createdAt: Date())
        vm.startPrivateContestLineup(privateContest)
        let first = try #require(vm.beginLineupEditing())
        vm.togglePlayer(picks[0]); vm.endLineupEditing(first)
        let publicDraft = try #require(openNew(vm))
        #expect(vm.selectedPlayerIDs.isEmpty && vm.activePrivateContest == nil)
        vm.endLineupEditing(publicDraft)
        vm.startPrivateContestLineup(privateContest, lineupNumber: 2)
        let second = try #require(vm.beginLineupEditing())
        #expect(vm.selectedPlayerIDs.isEmpty)
        vm.togglePlayer(picks[1]); vm.endLineupEditing(second)
        vm.startPrivateContestLineup(privateContest, lineupNumber: 1)
        _ = vm.beginLineupEditing()
        #expect(vm.selectedPlayerIDs == [picks[0].id])
        #expect(vm.activePrivateContestLineupNumber == 1 && vm.userEntryRecords.isEmpty)
        vm.discardLineupDraft(first)
        #expect(vm.lineupDraftStore.load(first) == nil)
        #expect(vm.lineupDraftStore.load(second)?.playerIDs == [picks[1].id])
    }

    @Test func removingEveryPickInAnEditIsPreservedWhenReopened() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let vm = model(dir)
        let entry = savedEntry(vm)
        #expect(vm.prepareUpcomingLineupEdit(entry))
        let context = try #require(vm.beginLineupEditing())
        vm.removePlayer(picks[0]); vm.endLineupEditing(context)
        #expect(vm.prepareUpcomingLineupEdit(entry))
        _ = vm.beginLineupEditing()
        #expect(vm.selectedPlayerIDs.isEmpty && vm.editingLineupNumber == 1)
        #expect(vm.userEntryRecords[tid]?.first?.lineupPlayerIDs == entry.lineupPlayerIDs)
    }

    @Test func futureDateEditorSharesTheDraftStore() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let vm = model(dir)
        let context = try #require(openNew(vm))
        vm.togglePlayer(picks[2]); vm.endLineupEditing(context)
        let future = vm.modelForSlateDate(game.startTime)
        future.tournaments = vm.tournaments; future.slateGames = vm.slateGames; future.players = vm.players
        _ = openNew(future)
        #expect(future.selectedPlayerIDs == [picks[2].id])
    }
}
