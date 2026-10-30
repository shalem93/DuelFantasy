import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct DFSActiveContestTests {
    @Test func currentPlacementShowsPositiveAndNegativeRRTiersWithoutFullFieldScores() {
        #expect(DFSContestRankPosition(rank: 85, entryCount: 2000).rrDelta(comparison: nil) == 35)
        #expect(DFSContestRankPosition(rank: 1800, entryCount: 2000).rrDelta(comparison: nil) == -10)
        #expect(DFSContestRankPosition(rank: 423, entryCount: 2000).rrDelta(comparison: nil) == 20)
        #expect(DFSContestRankPosition(rank: 424, entryCount: 2000).rrDelta(comparison: nil) == -10)
    }

    @Test func currentRRFollowsEachContestFieldSize() {
        for size in [2, 3, 5, 10, 100, 500, 1000, 2000] {
            #expect(DFSContestRankPosition(rank: 1, entryCount: size).rrDelta(comparison: nil) == DFSEngine.rrDelta(forRank: 1, entryCount: size))
            #expect(DFSContestRankPosition(rank: size, entryCount: size).rrDelta(comparison: nil) == -10)
        }
    }

    @Test func currentRRUsesPooledTiesIncludingZero() throws {
        let tied = try #require(DFSContestPayoutPosition(score: 10, fieldScores: [20, 15, 10, 10, 10, 10, 10, 5, 4, 3], entryCount: 10))
        #expect(DFSContestRankPosition(rank: 3, entryCount: 10).rrDelta(comparison: tied) == -6)
        let headToHead = try #require(DFSContestPayoutPosition(score: 10, fieldScores: [10, 10], entryCount: 2))
        #expect(DFSContestRankPosition(rank: 1, entryCount: 2).rrDelta(comparison: headToHead) == 0)
    }

    @Test func currentRRDoesNotBorrowAStaleRankOrDifferentFieldComparison() throws {
        let old = try #require(DFSContestPayoutPosition(score: 20, fieldScores: [20, 10], entryCount: 2))
        #expect(DFSContestRankPosition(rank: 1800, entryCount: 2000).rrDelta(comparison: old) == -10)
        #expect(DFSContestRankPosition(rank: 1, entryCount: 2000).rrDelta(comparison: old) == 1000)
    }

    @Test func currentRRWaitsForAValidRank() {
        for rank in [nil, 0, -1, 2001] {
            #expect(DFSContestRankPosition(rank: rank, entryCount: 2000).rrDelta(comparison: nil) == nil)
        }
        #expect(DFSContestRankPosition(rank: 1, entryCount: 1).rrDelta(comparison: nil) == nil)
    }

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
    @Test func trackSpacingUsesRankEvenWithTightlyClusteredScores() throws {
        let scores = (1...2000).map { 150 + Double($0) / 100 }
        let result = try #require(DFSContestPayoutPosition(score: scores[60], fieldScores: scores, entryCount: 2000))
        let position = DFSContestRankPosition(rank: result.rank, entryCount: result.entryCount)
        #expect(result.rank == 1940)
        #expect(abs(try #require(position.rankFraction) - 60.0 / 1999) < 0.000_001)
        #expect(abs(try #require(position.cutoffFraction) - 1577.0 / 1999) < 0.000_001)
        #expect(try #require(position.rankFraction) < 0.04) // Near last place, not two thirds along.
        let rank1600 = DFSContestRankPosition(rank: 1600, entryCount: 2000)
        #expect(abs(try #require(rank1600.rankFraction) - 400.0 / 1999) < 0.000_001)
    }

    @Test func rankAxisHasExactEndpointsAndWorksWithoutScoreData() {
        for count in [2, 3, 5, 10, 100, 500, 2000] {
            #expect(DFSContestRankPosition(rank: 1, entryCount: count).rankFraction == 1)
            #expect(DFSContestRankPosition(rank: count, entryCount: count).rankFraction == 0)
        }
        let main = DFSContestRankPosition(rank: 1261, entryCount: 2000)
        #expect(main.rankFraction != nil && main.cutoffRank == 423)
        for invalid in [nil, 0, 2001] {
            #expect(DFSContestRankPosition(rank: invalid, entryCount: 2000).rankFraction == nil)
        }
        #expect(DFSContestRankPosition(rank: 1, entryCount: 1).rankFraction == nil)
        #expect(DFSContestRankPosition(rank: nil, entryCount: 0).cutoffFraction == nil)
    }

    @Test func negativeScoresAndTiesKeepRankBasedPositions() throws {
        let result = try #require(DFSContestPayoutPosition(score: -4, fieldScores: [-4, -10], entryCount: 2))
        #expect(result.isPlacing)
        #expect(DFSContestRankPosition(rank: result.rank, entryCount: result.entryCount).rankFraction == 1)
        let tied = try #require(DFSContestPayoutPosition(score: 10, fieldScores: [20, 10, 10, 5, 4], entryCount: 5))
        #expect(tied.rank == 2)
        #expect(DFSContestRankPosition(rank: tied.rank, entryCount: tied.entryCount).rankFraction == 0.75)
    }

    private func setup() -> (DFSViewModel, DFSTournament, DFSEntryRecord, DFSEntryRecord) {
        let vm = DFSViewModel(sport: "NBA")
        vm.userID = "me"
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

    @Test func switchingToSingleGamePreservesMainSlateGraphsForEveryLineup() throws {
        let (vm, single, first, second) = setup()
        let main = DFSTournament(id: "nba-20261027-main-2000", title: "NBA Grand Tournament", league: "NBA",
            entryCount: 2000, lineupSize: 1, salaryCap: 50000, tournamentType: .main)
        vm.tournaments.append(main)
        vm.activeTournamentID = main.id
        func mainEntry(_ entry: DFSEntryRecord) -> DFSEntryRecord {
            .init(id: entry.id, tournamentID: main.id, userID: entry.userID, lineupPlayerIDs: entry.lineupPlayerIDs,
                submittedAt: nil, lineupTotalPoints: nil, displayName: nil, lineupPlayerSalaries: nil,
                lineupPlayerNames: entry.lineupPlayerNames, lineupNumber: entry.lineupNumber)
        }
        let entries = [first, second].map(mainEntry)
        vm.userEntryRecords[main.id] = entries
        vm.fieldEntries = DFSViewModel.preCachedFieldEntries(entries, userID: "ME", profileNames: ["me": "You"])
        #expect(vm.fieldEntries.count == 2 && vm.fieldEntries.allSatisfy(\.isCurrentUser))
        vm.leaderboardEntries = [
            .init(id: UUID(uuidString: first.id)!, name: "You", rank: 1999, points: 10, isCurrentUser: true),
            .init(id: UUID(uuidString: second.id)!, name: "You", rank: 1998, points: 20, isCurrentUser: true)]
        for index in 0..<1998 {
            let id = UUID()
            vm.fieldEntries.append(.init(id: id, name: "Bot", playerIDs: ["nba-2"], isCurrentUser: false))
            vm.leaderboardEntries.append(.init(id: id, name: "Bot", rank: index + 1, points: Double(index + 30), isCurrentUser: false))
        }
        vm.selectTournament(single.id)
        #expect(vm.cachedLeaderboard(for: main.id)?.count == 2000)
        for number in [1, 2] {
            let card = vm.activeContestSnapshot(tournament: main, lineupNumber: number)
            let comparison = try #require(card.payout)
            #expect(card.rank == comparison.rank && card.score == Double(number * 10))
            #expect(DFSContestRankPosition(rank: card.rank, entryCount: main.entryCount).rankFraction != nil)
        }
        vm.selectTournament(main.id, lineupNumber: 2)
        #expect(vm.fieldEntries.count == 2000) // Restoring multiple entries cannot grow the field.
        #expect(vm.activeContestSnapshot(tournament: main, lineupNumber: 2).payout != nil)
    }

    @Test func rankOnlyMainSlateGraphDoesNotInventAScoreTarget() {
        let (vm, single, first, _) = setup()
        let main = DFSTournament(id: "nba-20261027-main-2000", title: "NBA Grand Tournament", league: "NBA",
            entryCount: 2000, lineupSize: 8, salaryCap: 50000, tournamentType: .main)
        let entry = DFSEntryRecord(id: first.id, tournamentID: main.id, userID: first.userID,
            lineupPlayerIDs: first.lineupPlayerIDs, submittedAt: nil, lineupTotalPoints: 167.8, displayName: nil,
            lineupPlayerSalaries: nil, lineupPlayerNames: first.lineupPlayerNames, lineupNumber: 1)
        vm.tournaments = [single, main]
        vm.cachedLiveRanks["\(main.id)-1"] = 1261
        let card = vm.activeContestSnapshot(tournament: main, lineupNumber: 1, savedEntry: entry)
        #expect(card.rank == 1261 && card.payout == nil)
        let graph = DFSContestRankPosition(rank: card.rank, entryCount: card.entryCount)
        #expect(graph.rankFraction != nil && graph.cutoffRank == 423)
    }

}
