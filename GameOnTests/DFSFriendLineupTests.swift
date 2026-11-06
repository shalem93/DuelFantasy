import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct DFSFriendLineupTests {
    private let tid = "nba-20261027-sg-game-2000"
    private let start = ISO8601DateFormatter().date(from: "2026-10-27T23:00:00Z")!
    private func entry(user: String = "friend", tournament: String? = nil, number: Int = 1, ids: [String] = ["nba-1", "nba-2"]) -> DFSEntryRecord {
        .init(id: UUID().uuidString, tournamentID: tournament ?? tid, userID: user, lineupPlayerIDs: ids,
            submittedAt: nil, lineupTotalPoints: nil, displayName: "TK", lineupPlayerSalaries: nil,
            lineupPlayerNames: ["Saved First", "Saved Second"], lineupNumber: number)
    }
    private func setup(single: Bool = true) -> DFSViewModel {
        let vm = DFSViewModel(sport: "NBA")
        vm.tournaments = [.init(id: tid, title: "POR @ LAL", league: "NBA", entryCount: 2000, lineupSize: 2,
            salaryCap: 50000, isSingleGame: single, tournamentType: single ? .singleGame : .main, gameID: single ? "game" : nil)]
        vm.players = [
            .init(id: "nba-1", name: "First Player", team: "LAL", position: "PG", salary: 9000, projectedPoints: 30, gameID: "game"),
            .init(id: "nba-2", name: "Second Player", team: "POR", position: "C", salary: 6000, projectedPoints: 20, gameID: single ? "game" : "later")]
        vm.slateGames = [.init(id: "game", awayTeam: "POR", homeTeam: "LAL", startTime: start),
                         .init(id: "later", awayTeam: "CHA", homeTeam: "NY", startTime: start.addingTimeInterval(7200))]
        vm.livePlayerPointsSlatePrefix = "nba-20261027"
        vm.livePlayerPoints = ["nba-1": 20, "nba-2": 10]
        return vm
    }
    @Test func openingUpcomingLineupDoesNotRevealAnyPicks() {
        let vm = setup()
        #expect(vm.friendLineupSlots(entry(), now: start.addingTimeInterval(-60)).allSatisfy { $0.player == nil })
    }
    @Test func startedLineupHasFacesNamesAndScoresWithOneMVPMultiplier() throws {
        let vm = setup()
        vm.activeTournamentID = "a-different-contest"
        let slots = vm.friendLineupSlots(entry(), now: start.addingTimeInterval(60))
        let first = try #require(slots.first?.player)
        #expect(first.name == "First Player" && first.id == "nba-1" && first.points == 30 && first.isMVP)
        #expect(slots.last?.player?.points == 10 && slots.last?.player?.isMVP == false)
        #expect(vm.activeTournamentID == "a-different-contest")
        #expect(vm.selectedPlayers.isEmpty)
    }
    @Test func mainSlateRevealsOnlyPlayersWhoseGamesStarted() {
        let vm = setup(single: false)
        let slots = vm.friendLineupSlots(entry(), now: start.addingTimeInterval(60))
        #expect(slots.first?.player?.points == 20)
        #expect(slots.last?.player == nil)
    }
    @Test func staleGamesAndScoresCannotLeakIntoAnotherSlate() {
        let vm = setup()
        vm.slateGames = [.init(id: "game", awayTeam: "POR", homeTeam: "LAL", startTime: start.addingTimeInterval(-86400), state: "post")]
        #expect(vm.friendLineupSlots(entry(), now: start).allSatisfy { $0.player == nil })
        vm.slateGames = [.init(id: "game", awayTeam: "POR", homeTeam: "LAL", startTime: start, state: "in")]
        vm.livePlayerPointsSlatePrefix = "nba-20261026"
        #expect(vm.friendLineupSlots(entry(), now: start).allSatisfy { $0.player != nil && $0.player?.points == nil })
    }
    @Test func missingTournamentOrUnknownGameKeepsPicksHidden() {
        let vm = setup(single: false)
        #expect(vm.friendLineupSlots(entry(ids: ["unknown"]), now: start).first?.player == nil)
        vm.tournaments = []
        #expect(vm.friendLineupSlots(entry(), now: start).allSatisfy { $0.player == nil })
    }
    private func stats(game: String = "game") -> DFSPlayerLiveStats {
        .init(name: "First Player", points: 13, rebounds: 3, assists: 6, steals: 2, blocks: 1,
              turnovers: 3, minutes: "20", fgm: 5, fga: 10, threePM: 2, threePA: 4, ftm: 1, fta: 2,
              fantasyPoints: 20, gameStatus: "Q3 2:26", gameFinal: false, gameID: game, team: "LAL")
    }
    @Test func detailedRowsUseFriendsFrozenPricesAndExactGameWithOneCaptainMultiplier() throws {
        let vm = setup()
        vm.singleGamePlayers["game"] = vm.players
        vm.livePlayerStats["nba-1"] = stats()
        vm.liveGameInfo["game"] = .init(id: "game", awayTeam: "POR", homeTeam: "LAL", awayScore: 79,
                                       homeScore: 83, clock: "2:26", period: 3, state: "in")
        vm.tournamentPlayerSalaries[tid] = ["nba-1": 12000, "nba-2": 7000]
        let friendEntry = DFSEntryRecord(id: "friend-entry", tournamentID: tid, userID: "friend",
            lineupPlayerIDs: ["nba-1", "nba-2"], submittedAt: nil, lineupTotalPoints: nil, displayName: "TK",
            lineupPlayerSalaries: ["nba-1": 10000, "nba-2": 6000], lineupPlayerNames: nil, lineupNumber: 2)
        let slots = vm.friendLineupSlots(friendEntry, now: start.addingTimeInterval(60))
        let first = try #require(slots.first?.player)
        #expect(first.salary == 15000 && first.points == 30)
        #expect(slots.last?.player?.salary == 6000 && slots.last?.player?.points == 10)
        #expect(first.game?.statusAndScore == "Q3 2:26 83-79")
        #expect(first.game?.matchup == "LAL vs POR")
        #expect(first.statChips(sport: "NBA", page: 0).map(\.value) == ["13", "3", "6", "2", "1"])
        #expect(first.statChips(sport: "NBA", page: 1).map(\.value) == ["2", "3", "-", "-"])
        let summary = DFSFriendLineupSummary(slots: slots)
        #expect(summary.salary == 21000 && summary.points == 40)
        #expect(vm.selectedPlayers.isEmpty && vm.activeTournamentID == nil)
    }
    @Test func partialLineupCannotDiscloseHiddenStatsPricesOrTotals() {
        let vm = setup(single: false)
        vm.livePlayerStats = ["nba-1": stats(), "nba-2": stats(game: "later")]
        vm.tournamentPlayerSalaries[tid] = ["nba-1": 9000, "nba-2": 6000]
        let upcoming = vm.friendLineupSlots(entry(), now: start.addingTimeInterval(-60))
        #expect(upcoming.allSatisfy { $0.player == nil })
        let partial = vm.friendLineupSlots(entry(), now: start.addingTimeInterval(60))
        #expect(partial.first?.player?.stats != nil && partial.last?.player == nil)
        let summary = DFSFriendLineupSummary(slots: partial)
        #expect(summary.salary == nil && summary.points == nil)
    }
    @Test func otherSlateOrEventStatsCannotAppearInDetailedRows() throws {
        let vm = setup()
        vm.livePlayerStats["nba-1"] = stats()
        vm.livePlayerPointsSlatePrefix = "nba-20261026"
        let oldSlate = try #require(vm.friendLineupSlots(entry(), now: start).first?.player)
        #expect(oldSlate.stats == nil && oldSlate.points == nil)
        #expect(oldSlate.statChips(sport: "NBA", page: 0).isEmpty)
        vm.livePlayerPointsSlatePrefix = "nba-20261027"
        vm.livePlayerStats["nba-1"] = stats(game: "another-game")
        let otherEvent = try #require(vm.friendLineupSlots(entry(), now: start).first?.player)
        #expect(otherEvent.stats == nil && otherEvent.points == nil)
    }
    @Test func missingShowdownPricesNeverBorrowClassicSalaries() throws {
        let vm = setup()
        let first = try #require(vm.friendLineupSlots(entry(), now: start).first?.player)
        #expect(first.salary == nil)
        #expect(DFSFriendLineupSummary(slots: vm.friendLineupSlots(entry(), now: start)).salary == nil)
        vm.tournamentPlayerSalaries[tid] = ["nba-1": 8000, "nba-2": 4000]
        let frozen = vm.friendLineupSlots(entry(), now: start)
        #expect(frozen.first?.player?.salary == 12000 && frozen.last?.player?.salary == 4000)
    }
    @Test func ownershipUsesOnlyMatchingCompleteFieldAndMergesAliasIDs() throws {
        let vm = setup()
        vm.players.append(.init(id: "nba-3", name: "Third Player", team: "POR", position: "C",
                               salary: 5000, projectedPoints: 10, gameID: "game"))
        vm.players.append(.init(id: "nba-dk-first-player", name: "First Player", team: "LAL", position: "PG",
                               salary: 9000, projectedPoints: 30, gameID: "game"))
        vm.activeTournamentID = tid
        vm.fieldEntries = (0..<2000).map { index in
            .init(id: UUID(), name: "Entry", playerIDs: [index < 500 ? "nba-1" : index < 1000 ? "nba-dk-first-player" : "nba-3", "nba-2"], isCurrentUser: false)
        }
        let slots = vm.friendLineupSlots(entry(), now: start)
        #expect(slots.first?.player?.ownership?.total == 50 && slots.last?.player?.ownership?.total == 100)
        #expect(slots.first?.player?.ownership?.mvp == 50 && slots.last?.player?.ownership?.mvp == 0)
        vm.fieldEntries = Array(vm.fieldEntries.prefix(1))
        #expect(vm.friendLineupSlots(entry(), now: start).allSatisfy { $0.player?.ownership == nil })
        vm.activeTournamentID = "another-contest"
        #expect(vm.friendLineupSlots(entry(), now: start).allSatisfy { $0.player?.ownership == nil })
    }
    @Test func ownershipCanReadFriendsCachedContestWithoutSwitchingViewersSelection() {
        let vm = setup()
        vm.activeTournamentID = tid
        vm.fieldEntries = (0..<2000).map { _ in
            .init(id: UUID(), name: "Entry", playerIDs: ["nba-1", "nba-2"], isCurrentUser: false)
        }
        vm.leaderboardEntries = vm.fieldEntries.enumerated().map {
            .init(id: $0.element.id, name: "Entry", rank: $0.offset + 1, points: 30, isCurrentUser: false)
        }
        let otherID = tid + "-i2"
        vm.tournaments.append(.init(id: otherID, title: "Other instance", league: "NBA", entryCount: 2000,
            lineupSize: 2, salaryCap: 50000, isSingleGame: true, tournamentType: .singleGame, gameID: "game"))
        vm.selectTournament(otherID)
        let slots = vm.friendLineupSlots(entry(), now: start)
        #expect(slots.first?.player?.ownership?.total == 100 && slots.last?.player?.ownership?.total == 100)
        #expect(slots.first?.player?.ownership?.mvp == 100 && slots.last?.player?.ownership?.mvp == 0)
        #expect(vm.activeTournamentID == otherID && vm.selectedPlayers.isEmpty)
    }
    @Test func singleGameUsesItsOwnEventWhenPlayersPoolHasMovedToAnotherGame() throws {
        let vm = setup()
        vm.players[0] = .init(id: "nba-1", name: "First Player", team: "LAL", position: "PG",
                             salary: 9000, projectedPoints: 30, gameID: "tomorrows-game")
        vm.livePlayerStats["nba-1"] = stats()
        vm.liveGameInfo["game"] = .init(id: "game", awayTeam: "POR", homeTeam: "LAL", awayScore: 79,
                                       homeScore: 83, clock: "2:26", period: 3, state: "in")
        let first = try #require(vm.friendLineupSlots(entry(), now: start).first?.player)
        #expect(first.game?.matchup == "LAL vs POR" && first.stats?.gameID == "game")
    }
    @Test func targetedReadIncludesAllFriendEntriesButNoOtherPeopleOrContests() async throws {
        let second = entry(number: 2)
        let first = entry()
        var requested: [String] = []
        let store = DFSContestFriendsStore(client: .init(
            friendships: { _, _ in [] },
            invites: { _, _, _ in [.init(id: "invite", tournamentID: tid, inviterID: "me", inviteeID: "friend", status: "accepted", createdAt: nil)] },
            participants: { _, _, _ in [.init(tournamentID: tid, userID: "friend", lineupNumber: 1), .init(tournamentID: tid, userID: "friend", lineupNumber: 2)] },
            profiles: { _, _ in [] },
            lineups: { ids, user, _ in
                requested = ids
                #expect(user == "friend")
                return [second, entry(user: "outsider"), entry(tournament: tid + "-i2"), first, entry(ids: [])]
            }))
        try await store.load(tournamentIDs: [tid, tid + "-i2"], userID: "me", accessToken: "fixture")
        let result = try await store.lineups(in: [tid, tid + "-i2"], friendID: "friend", accessToken: "fixture")
        #expect(result.map(\.id) == [first.id, second.id])
        #expect(requested == [tid])
        let unknown = try await store.lineups(in: [tid], friendID: "unknown", accessToken: "fixture")
        #expect(unknown.isEmpty)
    }
    @Test func accountChangeDiscardsAnInflightFriendRead() async throws {
        var store: DFSContestFriendsStore!
        store = DFSContestFriendsStore(client: .init(
            friendships: { _, _ in [] },
            invites: { _, _, _ in [.init(id: "invite", tournamentID: tid, inviterID: "me", inviteeID: "friend", status: "accepted", createdAt: nil)] },
            participants: { _, _, _ in [.init(tournamentID: tid, userID: "friend", lineupNumber: 1)] }, profiles: { _, _ in [] },
            lineups: { _, _, _ in store.reset(); return [entry()] }))
        try await store.load(tournamentIDs: [tid], userID: "me", accessToken: "fixture")
        do {
            _ = try await store.lineups(in: [tid], friendID: "friend", accessToken: "fixture")
            Issue.record("Stale friend lineup read should be cancelled")
        } catch is CancellationError { } catch { Issue.record("Unexpected error: \(error)") }
    }
}
