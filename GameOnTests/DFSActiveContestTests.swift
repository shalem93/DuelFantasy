import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct DFSActiveContestTests {
    @Test func payoutLineUsesActualFieldSizeAndRRTable() throws {
        let scores = (1...2000).map(Double.init)
        let placed = try #require(DFSContestPayoutPosition(score: 1700, fieldScores: scores, entryCount: 2000))
        #expect(placed.cutoffRank == 423)
        #expect(placed.cutoffScore == 1578)
        #expect(placed.rank == 301)
        #expect(placed.margin == 122)
        #expect(placed.rrDelta == 20)
        #expect(placed.isPlacing)
        let outside = try #require(DFSContestPayoutPosition(score: 1000, fieldScores: scores, entryCount: 2000))
        #expect(outside.rank == 1001 && outside.margin == -578)
        #expect(!outside.isPlacing && outside.rrDelta == -10)
    }
    @Test func headToHeadAndWinnerTakeAllUseFirstPlaceLine() throws {
        for size in [2, 3, 5] {
            let scores = (1...size).map(Double.init)
            let result = try #require(DFSContestPayoutPosition(score: 1, fieldScores: scores, entryCount: size))
            #expect(result.cutoffRank == 1 && result.cutoffScore == Double(size))
            #expect(!result.isPlacing)
        }
    }
    @Test func tiesCrossingCutoffUsePooledRRInsteadOfClaimingFullPayout() throws {
        let position = try #require(DFSContestPayoutPosition(score: 10, fieldScores: [20, 15, 10, 10, 10, 10, 10, 5, 4, 3], entryCount: 10))
        #expect(position.rank == 3 && position.tieCount == 5)
        #expect(position.isTiedAtLine)
        #expect(position.rrDelta == -6 && !position.isPlacing)
        let tiedH2H = try #require(DFSContestPayoutPosition(score: 10, fieldScores: [10, 10], entryCount: 2))
        #expect(tiedH2H.rrDelta == 0 && !tiedH2H.isPlacing)
    }
    @Test func unavailableOrMixedScoringDoesNotInventAPayout() {
        #expect(DFSContestPayoutPosition(score: 0, fieldScores: [0, 0], entryCount: 2) == nil)
        #expect(DFSContestPayoutPosition(score: 10, fieldScores: [10, 5], entryCount: 2000) == nil)
        #expect(DFSContestPayoutPosition(score: 11, fieldScores: [10, 5], entryCount: 2) == nil)
        #expect(DFSContestPayoutPosition(score: 10, fieldScores: [10, .nan], entryCount: 2) == nil)
    }
    @Test func negativeScoresProduceFiniteTrackPositions() throws {
        let result = try #require(DFSContestPayoutPosition(score: -4, fieldScores: [-4, -10], entryCount: 2))
        #expect(result.isPlacing)
        #expect(result.lowerBound == -10 && result.upperBound == 0)
        #expect(result.scoreFraction == 0.6 && result.cutoffFraction == 0.6)
    }

    private func setup() -> (DFSViewModel, DFSTournament, DFSEntryRecord, DFSEntryRecord) {
        let vm = DFSViewModel(sport: "NBA")
        let tournament = DFSTournament(id: "nba-20261027-sg-game-2", title: "POR @ LAL", league: "NBA", entryCount: 2,
            lineupSize: 1, salaryCap: 50000, isSingleGame: true, tournamentType: .singleGame, gameID: "game")
        func entry(_ id: String, player: String, number: Int) -> DFSEntryRecord {
            .init(id: id, tournamentID: tournament.id, userID: "me", lineupPlayerIDs: [player], submittedAt: nil,
                  lineupTotalPoints: nil, displayName: nil, lineupPlayerSalaries: nil, lineupPlayerNames: ["Saved Player"], lineupNumber: number)
        }
        let first = entry(UUID().uuidString, player: "nba-1", number: 1)
        let second = entry(UUID().uuidString, player: "nba-2", number: 2)
        vm.tournaments = [tournament]; vm.activeTournamentID = tournament.id
        vm.userEntryRecords[tournament.id] = [first, second]
        vm.fieldEntries = [first, second].map {
            .init(id: UUID(uuidString: $0.id)!, name: "You", playerIDs: $0.lineupPlayerIDs, isCurrentUser: true, isRealUser: true, realUserID: "me")
        }
        vm.leaderboardEntries = [
            .init(id: UUID(uuidString: second.id)!, name: "You", rank: 1, points: 30, isCurrentUser: true),
            .init(id: UUID(uuidString: first.id)!, name: "You", rank: 2, points: 15, isCurrentUser: true)]
        vm.livePlayerPointsSlatePrefix = "nba-20261027"
        vm.livePlayerPoints = ["nba-1": 10, "nba-2": 20]
        return (vm, tournament, first, second)
    }
    @Test func multipleLineupsResolveTheirOwnScoreAndApplyMVPExactlyOnce() {
        let (vm, tournament, _, _) = setup()
        let first = vm.activeContestSnapshot(tournament: tournament, lineupNumber: 1)
        let second = vm.activeContestSnapshot(tournament: tournament, lineupNumber: 2)
        #expect(first.score == 15 && first.players.first?.points == 15 && first.rank == 2)
        #expect(second.score == 30 && second.players.first?.points == 30 && second.rank == 1)
        #expect(first.payout?.isPlacing == false && second.payout?.isPlacing == true)
    }
    @Test func stalePlayerPointsFromAnotherDayAreNeverShown() {
        let (vm, tournament, first, _) = setup()
        vm.livePlayerPointsSlatePrefix = "nba-20261026"
        let snapshot = vm.activeContestSnapshot(tournament: tournament, lineupNumber: 1)
        #expect(snapshot.score == 15) // This contest's own leaderboard snapshot.
        #expect(snapshot.players.first?.points == nil)
        vm.activeTournamentID = "nba-20261028-main-2000"
        let unloaded = vm.activeContestSnapshot(tournament: tournament, lineupNumber: 1, savedEntry: first)
        #expect(unloaded.score == nil && unloaded.payout == nil)
        #expect(unloaded.players.first?.name == "Saved Player")
    }
    @Test func aFullButUnscoredBotFieldDoesNotClaimFirstPlacePayouts() {
        let (vm, _, entry, _) = setup()
        let t = DFSTournament(id: entry.tournamentID, title: "Loading field", league: "NBA", entryCount: 100,
            lineupSize: 1, salaryCap: 50000, isSingleGame: true, tournamentType: .singleGame)
        vm.tournaments = [t]
        vm.fieldEntries = [.init(id: UUID(uuidString: entry.id)!, name: "You", playerIDs: entry.lineupPlayerIDs, isCurrentUser: true)]
        vm.leaderboardEntries = [.init(id: UUID(uuidString: entry.id)!, name: "You", rank: 1, points: 15, isCurrentUser: true)]
        for _ in 0..<99 {
            let id = UUID()
            vm.fieldEntries.append(.init(id: id, name: "Bot", playerIDs: ["nba-2"], isCurrentUser: false))
            vm.leaderboardEntries.append(.init(id: id, name: "Bot", rank: 2, points: 0, isCurrentUser: false))
        }
        let snapshot = vm.activeContestSnapshot(tournament: t, lineupNumber: 1)
        #expect(snapshot.score == 15 && snapshot.payout == nil)
    }

    @Test func myContestsCanRenderASavedEntryBeforeTheLobbyCacheLoads() {
        let (vm, tournament, first, _) = setup()
        vm.userEntryRecords = [:]
        let snapshot = vm.activeContestSnapshot(tournament: tournament, lineupNumber: 1, savedEntry: first)
        #expect(snapshot.players.count == 1 && snapshot.score == 15)
        #expect(snapshot.payout?.rank == 2)
    }
    @Test func rawPlayerUpdatesDoNotEraseTheLastCompletePayoutComparison() {
        let (vm, tournament, _, _) = setup()
        vm.livePlayerPoints["nba-1"] = 12
        let snapshot = vm.activeContestSnapshot(tournament: tournament, lineupNumber: 1)
        #expect(snapshot.score == 18)
        #expect(snapshot.payout?.score == 15)
        #expect(snapshot.payout?.cutoffScore == 30)
    }

    @Test func graphRetainsLastPositionDuringRefreshButNeverAcrossEntries() throws {
        let position = try #require(DFSContestPayoutPosition(score: 10, fieldScores: [10, 5], entryCount: 2))
        var cache = DFSContestPayoutCache()
        cache.update(identity: "me:today:entry1", position: position)
        cache.update(identity: "me:today:entry1", position: nil)
        #expect(cache.value(for: "me:today:entry1") == position)
        for other in ["me:today:entry2", "me:tomorrow:entry1", "friend:today:entry1"] {
            #expect(cache.value(for: other) == nil)
        }
        cache.update(identity: "me:tomorrow:entry1", position: nil)
        #expect(cache.value(for: "me:today:entry1") == nil)
    }

    @Test func slateLabelsNeverIncludeOptionalDescription() {
        let (vm, single, _, _) = setup()
        #expect(vm.activeContestSnapshot(tournament: single, lineupNumber: 1).format == "H2H · Single game")
        for type in [DFSTournamentType.main, .evening] {
            let tournament = DFSTournament(id: "nba-20261027-main-2000", title: "Main", league: "NBA", entryCount: 2000,
                lineupSize: 8, salaryCap: 50000, tournamentType: type)
            #expect(vm.activeContestSnapshot(tournament: tournament, lineupNumber: 1).format == "2K · Main slate")
        }
    }

}
