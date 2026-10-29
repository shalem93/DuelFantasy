import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct DFSArchivedStandingsTests {
    private let tid = "nba-20261027-sg-401-2000"
    private func record(_ id: String, user: String? = "friend", name: String = "TK #2", points: Double = 60,
                        rr: Int = -10, current: Bool = true, tournament: String? = nil,
                        ids: [String] = ["nba-1", "nba-2"]) -> DFSTournamentResultRecord {
        .init(id: id, tournamentID: tournament ?? tid, userID: user, entryName: name,
            lineupPlayerIDs: ids, lineupPlayerNames: ["First Player", "Second Player"], totalPoints: points,
            playerPoints: ["nba-1": 40, "nba-2": 20], playerSalaries: ["nba-1": 9000],
            rank: 999, rrDelta: rr, isCurrentUser: current, isBot: user == nil)
    }
    private var metadata: DFSTournamentRecord {
        .init(id: tid, title: "POR @ LAL", league: "NBA", lockTime: Date(timeIntervalSince1970: 1793142000),
              isSettled: true, totalEntries: 2000, playerSalaries: ["nba-2": 8000],
              isSingleGame: true, playerPositions: ["nba-2": "PG"])
    }
    private func store(_ selected: DFSTournamentResultRecord, records: [DFSTournamentResultRecord],
                       metadata: DFSTournamentRecord? = nil) -> DFSArchivedStandingsStore {
        .init(tournamentID: tid, entryID: selected.id, initialRecord: selected,
              client: .init(tournament: { _, _ in metadata }, results: { _, _ in records }))
    }

    @Test func tappedFriendAndLineupStayFocusedWhenViewerAlsoEntered() async throws {
        let friend = record("friend-two")
        let viewer = record("mine", user: "me", name: "Sam #1", points: 80, rr: 20, current: false)
        let s = store(friend, records: [viewer, record("friend-one", name: "TK #1", points: 90), friend], metadata: metadata)
        await s.load(viewerID: "me", accessToken: "fixture")
        let result = try #require(s.result)
        #expect(result.rank == friend.rank)
        #expect(result.lineupPoints == 60)
        #expect(result.lineupNumber == 2)
        #expect(result.rrDelta == -10)
        #expect(result.totalEntries == 2000)
        #expect(result.tournamentTitle == "POR @ LAL")
        #expect(s.focusedRecord?.id == friend.id)
        #expect(s.viewModel.userID == "me")
        #expect(s.viewModel.pastTournamentLeaderboard.filter(\.isCurrentUser).map(\.name) == ["Sam #1"])
        #expect(s.viewModel.pastTournamentPlayerPositions["nba-2"] == "PG")
        #expect(s.viewModel.dfsHistory.isEmpty)
        #expect(s.viewModel.rrScore == rrBaselineScore)
    }

    @Test func fullTwoThousandEntryFieldIncludesSelectedEntryAndCompetitionTies() async throws {
        let selected = record("selected", points: 5, rr: -10)
        var field = (0..<1998).map { record("bot-\($0)", user: nil, name: "Bot #\($0)", points: 100) }
        field += [selected, record("tied", user: "other", name: "Another", points: 5)]
        let s = store(selected, records: field)
        await s.load(viewerID: "me", accessToken: "fixture")
        #expect(s.viewModel.pastTournamentLeaderboard.count == 2000)
        #expect(s.result?.rank == 1999)
        #expect(s.viewModel.pastTournamentLeaderboard.suffix(2).map(\.rank) == [1999, 1999])
        #expect(s.result?.rrDelta == -10)
        #expect(s.viewModel.pastTournamentLeaderboard.contains { $0.id == s.result?.id })
    }

    @Test func replacedArchiveIDStillMatchesTheSameOwnerAndSubmittedLineup() async {
        let selected = record("old")
        let replacement = record("new", points: 65)
        let impostor = record("wrong-owner", user: "other", name: "TK #2", points: 100)
        let sibling = record("sibling", name: "TK #1", points: 90)
        let s = store(selected, records: [impostor, sibling, replacement])
        await s.load(viewerID: "me", accessToken: "fixture")
        #expect(s.focusedRecord?.id == "new")
        #expect(s.result?.lineupPoints == 65)
    }

    @Test func missingEntryNeverFallsBackToTheViewerOrAnEntryFromAnotherContest() async {
        let selected = record("missing")
        let s = store(selected, records: [record("viewer", user: "me"), record("missing", tournament: "nba-another-2000")])
        await s.load(viewerID: "me", accessToken: "fixture")
        #expect(s.result == nil)
        #expect(s.error != nil)
        #expect(!s.isLoading)
    }

    @Test func metadataFailureUsesProfileMetadataWithoutLosingTheFullField() async {
        let selected = record("selected")
        let s = DFSArchivedStandingsStore(tournamentID: tid, entryID: selected.id, initialRecord: selected,
            initialTournament: metadata, client: .init(tournament: { _, _ in throw URLError(.timedOut) },
                                                      results: { _, _ in [selected] }))
        await s.load(viewerID: "me", accessToken: "fixture")
        #expect(s.result?.tournamentTitle == "POR @ LAL")
        #expect(s.result?.totalEntries == 2000)
        #expect(s.result?.rank == selected.rank) // A partial archive isn't first place.
        #expect(s.error == nil)
    }

    @Test func partialArchiveFriendsKeepTheirSavedPlacement() {
        let saved = record("friend-result")
        let friend = DFSContestFriend(id: "friend", name: "TK", avatarURL: nil, entries: 1)
        let rows = DFSHistoryFriends.rows(tournamentID: tid, friends: [friend], records: [saved],
                                         entries: [], preferStoredRanks: true)
        #expect(rows.first?.rank == saved.rank)
    }

    @Test func failedRefreshRetainsLoadedStandingsAndCanRetry() async {
        let selected = record("selected")
        var shouldFail = false
        let s = DFSArchivedStandingsStore(tournamentID: tid, entryID: selected.id,
            client: .init(tournament: { _, _ in nil }, results: { _, _ in
                if shouldFail { throw URLError(.notConnectedToInternet) }
                return [selected]
            }))
        await s.load(viewerID: "me", accessToken: "fixture")
        let firstID = s.result?.id
        shouldFail = true
        await s.load(viewerID: "me", accessToken: "fixture")
        #expect(s.error != nil)
        #expect(s.result?.id == firstID)
        #expect(s.viewModel.pastTournamentLeaderboard.count == 1)
        shouldFail = false
        await s.load(viewerID: "me", accessToken: "fixture")
        #expect(s.error == nil)
        #expect(s.result?.id == firstID)
    }
}
