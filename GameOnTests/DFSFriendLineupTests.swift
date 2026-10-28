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
