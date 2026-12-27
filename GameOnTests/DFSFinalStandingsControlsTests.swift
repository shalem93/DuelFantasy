import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct DFSFinalStandingsControlsTests {
    private let nfl = "nfl-20261226-2000"
    private func record(_ tid: String, owner: String? = "me", label: String = "Team",
                        players: [String], scores: [Double], salaries: [Int]? = nil) -> DFSTournamentResultRecord {
        .init(id: UUID().uuidString, tournamentID: tid, userID: owner, entryName: label,
              lineupPlayerIDs: players, lineupPlayerNames: players.map { "Player " + $0 },
              totalPoints: scores.reduce(0, +), playerPoints: Dictionary(uniqueKeysWithValues: zip(players, scores)),
              playerSalaries: salaries.map { Dictionary(uniqueKeysWithValues: zip(players, $0)) },
              rank: 1, rrDelta: 0, isCurrentUser: false, isBot: owner == nil)
    }

    private func stats(_ name: String, _ points: Double, game: String) -> DFSPlayerLiveStats {
        .init(name: name, points: 0, rebounds: 0, assists: 0, steals: 0, blocks: 0, turnovers: 0,
              minutes: "", fgm: 0, fga: 0, threePM: 0, threePA: 0, ftm: 0, fta: 0,
              fantasyPoints: points, gameStatus: "Final", gameFinal: true, gameID: game)
    }

    @Test func finalUsesLockedPricesFullBoardAndTheCorrectGameWindow() async throws {
        let ids = ["passer", "back", "runner", "wide", "receiver", "endzone", "tight", "flex", "defense"]
        let pool = ids + ["star", "other", "unpriced"]
        let roles = ["QB", "RB", "RB", "WR", "WR", "WR", "TE", "WR", "DST", "WR", "WR", "WR"]
        let positions = Dictionary(uniqueKeysWithValues: zip(pool, roles))
        var prices = Dictionary(uniqueKeysWithValues: ids.map { ($0, 5000) })
        prices["star"] = 10000
        prices["other"] = 1000
        let board = DFSFinalLineupBoard(tournamentID: nfl, metadata: .init(id: nfl, title: "Final", league: "NFL",
            lockTime: .distantPast, playerSalaries: prices, playerPositions: positions, windowGameIDs: ["early"]))
        let lineup = record(nfl, players: ids, scores: [28, 17, 14, 12, 13, 15, 9, 1, -2],
                            salaries: Array(repeating: 9000, count: 9))
        let other = record("nfl-20261227-2000", players: ["other"], scores: [150])
        let input = try #require(board.input(records: [other, lineup], stats: [
            "star": stats("Undrafted Star", 31, game: "early"),
            "other": stats("Other Game", 100, game: "late"),
            "unpriced": stats("Missing Price", 99, game: "early")
        ]))
        let solved = await DFSOptimalLineup.solve(input)
        let best = try #require(solved)
        #expect(best.points == 137)
        #expect(best.salary == 50000)
        #expect(Set(best.picks.map(\.id)) == Set(ids).subtracting(["flex"]).union(["star"]))
        #expect(best.picks.last?.id == "defense")
        #expect(input.candidates.count == 10)
    }

    @Test func archivedShowdownNormalizesSavedMVPAndRespectsTheOriginalCap() async throws {
        let tid = "nba-20261225-sg-123-2000"
        let ids = ["first", "second", "third", "fourth", "fifth", "sixth"]
        let entry = record(tid, players: ids, scores: [30, 45, 10, 10, 10, 10],
                           salaries: [12000, 10000, 7000, 7000, 7000, 7000])
        let snapshot = DFSFinalLineupBoard(tournamentID: tid, metadata: nil)
        let input = try #require(snapshot.input(records: [entry], stats: [:]))
        let solved = await DFSOptimalLineup.solve(input)
        let best = try #require(solved)
        #expect(best.picks.first?.id == "first")
        #expect(best.points == 115)
        #expect(best.salary == 50000)
        #expect(best.picks.first?.salary == 12000)
        #expect(best.picks.first?.points == 30)
    }

    @Test func archivedClassicIgnoresOpenShowdownAndRejectsIncompletePositionData() async throws {
        let tid = "nba-20261225-2000"
        let ids = ["one", "two", "three", "four", "five", "six", "seven", "eight"]
        let entry = record(tid, players: ids, scores: Array(repeating: 20, count: 8),
                           salaries: Array(repeating: 6000, count: 8))
        let vm = DFSViewModel(sport: "NBA")
        vm.tournaments = [.init(id: "nba-20261226-sg-99-2000", title: "Live", league: "NBA",
            entryCount: 2000, lineupSize: 6, salaryCap: 50000, isSingleGame: true)]
        vm.activeTournamentID = vm.tournaments[0].id
        vm.livePlayerPoints = ["one": 1234]
        vm.pastTournamentPlayerStats = ["one": stats("Wrong day", 999, game: "later")]
        vm.pastTournamentResultRecords = [entry]
        vm.pastTournamentBoard = .init(tournamentID: tid, metadata: nil)
        let incomplete = try #require(vm.finalOptimalLineupInput(for: tid))
        #expect(incomplete.candidates.isEmpty)
        vm.pastTournamentBoard = .init(tournamentID: tid, metadata: .init(id: tid, title: "Final", league: "NBA",
            lockTime: .distantPast, playerPositions: Dictionary(uniqueKeysWithValues:
                zip(ids, ["PG/SG", "SG", "SF", "PF", "C", "PG", "SF/PF", "C"]))))
        #expect(vm.finalOptimalLineupInput(for: nfl) == nil)
        let input = try #require(vm.finalOptimalLineupInput(for: tid))
        let solved = await DFSOptimalLineup.solve(input)
        let best = try #require(solved)
        #expect(best.points == 160)
        #expect(best.picks.map(\.slot) == NBARosterSlots.classic)
        #expect(best.picks.allSatisfy { NBARosterSlots.fits($0.player.position, slot: $0.slot) })
        #expect(vm.activeTournamentID == "nba-20261226-sg-99-2000")
    }

    @Test func friendsFilterKeepsAllOwnLineupsAndActualRanksBeyondPageOne() {
        var records: [UUID: DFSTournamentResultRecord] = [:]
        let field: [DFSLeaderboardEntry] = (1...65).map { i in
            let mine = i == 10 || i == 40
            let owner: String? = mine ? "me" : (i == 39 || i == 60 ? "FRIEND" : nil)
            let r = record(i == 60 ? "other" : nfl, owner: owner, label: "Same name", players: ["one"], scores: [1])
            let id = UUID(uuidString: r.id)!
            records[id] = r
            return DFSLeaderboardEntry(id: id, name: r.entryName, rank: i == 40 ? 39 : i, points: 1, isCurrentUser: mine)
        }
        let result = DFSHistoryFriends.leaderboard(field, tournamentID: nfl, recordsByID: records,
            accepted: ["friend"], friends: [], submissions: [])
        #expect(result.map(\.rank) == [10, 39, 39])
        #expect(result.map(\.id) == [field[9].id, field[38].id, field[39].id])
    }

    @Test func legacyChallengeNeedsBothNameAndSubmittedLineup() {
        let friend = DFSContestFriend(id: "pal", name: "Pal", avatarURL: nil, entries: 1)
        let submission = DFSEntryRecord(id: "submitted", tournamentID: nfl, userID: friend.id,
            lineupPlayerIDs: ["target"], submittedAt: nil, lineupTotalPoints: 20, displayName: friend.name,
            lineupPlayerSalaries: nil, lineupPlayerNames: nil, lineupNumber: 1)
        let records = ["different","target"].map {
            record(nfl, owner: nil, label: "Pal", players: [$0], scores: [20])
        }
        let field = records.map { DFSLeaderboardEntry(id: UUID(uuidString: $0.id)!, name: $0.entryName,
            rank: 28, points: 20, isCurrentUser: false) }
        let filtered = DFSHistoryFriends.leaderboard(field, tournamentID: nfl,
            recordsByID: Dictionary(uniqueKeysWithValues: zip(field.map(\.id), records)), accepted: [],
            friends: [friend], submissions: [submission])
        #expect(filtered.map(\.id) == [field[1].id])
    }

    @Test func legacyStandingsCanFilterByExactSubmissionID() {
        let id = UUID()
        let submission = DFSEntryRecord(id: id.uuidString, tournamentID: nfl, userID: "pal",
            lineupPlayerIDs: ["one"], submittedAt: nil, lineupTotalPoints: 33, displayName: "Pal",
            lineupPlayerSalaries: nil, lineupPlayerNames: nil, lineupNumber: 1)
        let entry = DFSLeaderboardEntry(id: id, name: "Pal", rank: 97, points: 33, isCurrentUser: false)
        let match = DFSHistoryFriends.leaderboard([entry], tournamentID: nfl, recordsByID: [:],
            accepted: ["PAL"], friends: [], submissions: [submission])
        #expect(match.map(\.rank) == [97])
        let other = DFSHistoryFriends.leaderboard([entry], tournamentID: "other", recordsByID: [:],
            accepted: ["PAL"], friends: [], submissions: [submission])
        #expect(other.isEmpty)
    }
}
