import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct DFSContestLoadTests {
    static func pool(sport: String = "WNBA", game: String = "game") -> [DFSPlayer] {
        let salaries = [11200, 10400, 9600, 9000, 8400, 7800, 7200, 6600, 6000, 5400, 4800, 4200]
        let surnames = ["Adams", "Baker", "Clark", "Davis", "Evans", "Ford", "Green", "Hall", "Irwin", "Jones", "King", "Lane", "Moore", "Nash", "Owens", "Price", "Quinn", "Reed", "Stone", "Turner", "Underwood", "Vance", "White", "Young"]
        return (0..<24).map { index in
            DFSPlayer(id: "\(sport.lowercased())-\(index)", name: "Alex \(surnames[index])", team: index < 12 ? "GS" : "ATL",
                position: ["PG", "SG", "SF", "PF", "C"][index % 5], salary: salaries[index % 12],
                projectedPoints: Double(salaries[index % 12]) / 270, gameID: game)
        }
    }

    @Test func twoThousandEntryShowdownPublishesBeforeCompletingTheField() async {
        let vm = DFSViewModel(sport: "WNBA")
        let players = Self.pool()
        vm.players = players
        let start = ContinuousClock.now
        var firstBatch: Duration?
        var firstBatchCount = 0
        let ids = await vm.generateBotLineupsOffMain(count: 2000, from: players, salaryCap: 50000,
            lineupSize: 6, rosterSlots: ["MVP", "FLEX", "FLEX", "FLEX", "FLEX", "FLEX"], isSingleGame: true) { batch in
            if firstBatch == nil {
                firstBatch = start.duration(to: .now)
                firstBatchCount = batch.count
            }
        }
        print("[ContestLoadBenchmark] WNBA first batch=\(String(describing: firstBatch)), full 2000=\(start.duration(to: .now))")
        #expect(ids.count == 2000)
        #expect(ids.allSatisfy { $0.count == 6 && Set($0).count == 6 })
        #expect(firstBatch != nil)
        #expect(firstBatchCount == 25)
    }

    private func fixture(game: String = "game", scoring: DFSLiveScoringProvider? = nil) -> (DFSViewModel, DFSTournament, [DFSEntryRecord]) {
        let vm = DFSViewModel(sport: "WNBA", scoringProvider: scoring)
        vm.userID = "me"
        vm.profileName = "You"
        let tournament = DFSTournament(id: "wnba-load-sg-\(game)-2000", title: "GS @ ATL", league: "WNBA",
            entryCount: 2000, lineupSize: 6, salaryCap: 50000,
            rosterSlots: ["MVP", "FLEX", "FLEX", "FLEX", "FLEX", "FLEX"], isSingleGame: true,
            tournamentType: .singleGame, gameID: game)
        vm.players = Self.pool(game: game)
        vm.singleGamePlayers = [game: vm.players]
        vm.slateGames = [.init(id: game, awayTeam: "GS", homeTeam: "ATL", startTime: Date().addingTimeInterval(-600), state: "in")]
        vm.tournaments = [tournament]
        vm.activeTournamentID = tournament.id
        let records = (1...2).map { number in
            DFSEntryRecord(id: UUID().uuidString, tournamentID: tournament.id, userID: "me",
                lineupPlayerIDs: Array(vm.players[(number * 6)..<(number * 6 + 6)].map(\.id)),
                submittedAt: nil, lineupTotalPoints: nil, displayName: nil,
                lineupPlayerSalaries: nil, lineupPlayerNames: nil, lineupNumber: number)
        }
        vm.userEntryRecords[tournament.id] = records
        vm.enteredTournamentIDs = [tournament.id]
        return (vm, tournament, records)
    }

    private func field(_ vm: DFSViewModel, _ records: [DFSEntryRecord], count: Int) -> [DFSFieldEntry] {
        DFSViewModel.preCachedFieldEntries(records, userID: "me", profileNames: ["me": "You"]) +
            (0..<(count - records.count)).map { index in
                DFSFieldEntry(id: UUID(), name: "Bot \(index)", playerIDs: Array(vm.players.prefix(6).map(\.id)), isCurrentUser: false)
            }
    }

    private func publish(_ vm: DFSViewModel, _ tournament: DFSTournament, _ records: [DFSEntryRecord],
                         field: [DFSFieldEntry], complete: Bool, viewer: String = "me") {
        let players = Dictionary(uniqueKeysWithValues: vm.players.map { ($0.id, $0) })
        let snapshot = DFSScoreSnapshot(playerFantasyPoints: [:], playerLiveStats: [:], gameLiveInfo: [:], allGamesFinal: false)
        let leaderboard = DFSEngine.computeLeaderboard(fieldEntries: field, playersByID: players,
            scoreSnapshot: snapshot, isSingleGame: tournament.isSingleGame)
        vm.publishPreparedContest(tournamentID: tournament.id, viewerID: viewer,
            field: field, leaderboard: leaderboard, entries: records, profileNames: ["me": "You"], complete: complete)
    }

    @Test func fieldFinishingAfterNavigationUpdatesTheOpenScreenWithoutReentry() {
        let (vm, tournament, records) = fixture()
        vm.activeLineupNumber = 2
        #expect(!vm.isTournamentReady(tournament.id))
        let firstBatch = field(vm, records, count: 25)
        publish(vm, tournament, records, field: firstBatch, complete: false)
        #expect(vm.isTournamentReady(tournament.id))
        #expect(vm.fieldEntries.count == 25 && vm.leaderboardEntries.count == 25)
        #expect(vm.currentUserEntry?.id.lowercased() == records[1].id.lowercased())
        let completeField = field(vm, records, count: 2000)
        publish(vm, tournament, records, field: completeField, complete: true)
        #expect(vm.fieldEntries == completeField)
        #expect(vm.leaderboardEntries.count == 2000)
        #expect(vm.activeLineupNumber == 2)
    }

    @Test func backgroundPreparationDoesNotReplaceAnotherOpenContest() {
        let (vm, tournament, records) = fixture()
        let other = DFSTournament(id: "other", title: "Other", league: "WNBA", entryCount: 2, lineupSize: 6, salaryCap: 50000)
        vm.tournaments.append(other)
        vm.activeTournamentID = other.id
        let current = field(vm, [], count: 2)
        vm.fieldEntries = current
        publish(vm, tournament, records, field: field(vm, records, count: 25), complete: false)
        #expect(vm.fieldEntries == current)
        vm.selectTournament(tournament.id, lineupNumber: 2)
        #expect(vm.isTournamentReady(tournament.id))
        #expect(vm.leaderboardEntries.count == 25)
    }

    @Test func lateResultsFromAnotherAccountAreDiscarded() {
        let (vm, tournament, records) = fixture()
        vm.userID = "another-account"
        publish(vm, tournament, records, field: field(vm, records, count: 25), complete: false)
        #expect(vm.fieldEntries.isEmpty && vm.leaderboardEntries.isEmpty)
        #expect(!vm.isTournamentReady(tournament.id))
    }

    @Test func foreignGameBotsCannotUnlockTheContest() {
        let (vm, tournament, records) = fixture()
        let foreign = (0..<25).map { index in
            DFSFieldEntry(id: UUID(), name: "Foreign \(index)", playerIDs: (0..<6).map { "other-game-\($0)" }, isCurrentUser: false)
        }
        publish(vm, tournament, records, field: foreign, complete: true)
        #expect(vm.fieldEntries.isEmpty && vm.leaderboardEntries.isEmpty)
        #expect(!vm.isTournamentReady(tournament.id))
    }

    @Test func smallFieldsStillWaitForEveryOpponent() async {
        let vm = DFSViewModel(sport: "WNBA")
        var batches: [Int] = []
        let ids = await vm.generateBotLineupsOffMain(count: 10, from: Self.pool(), salaryCap: 50000,
            lineupSize: 6, rosterSlots: ["MVP", "FLEX", "FLEX", "FLEX", "FLEX", "FLEX"], isSingleGame: true) {
            batches.append($0.count)
        }
        #expect(ids.count == 10 && batches == [10])
    }

    @Test func firstOpenShowsBothSubmittedLineupsWhileScoreRequestIsStillWaiting() async {
        let gate = ContestScoreGate()
        let (vm, tournament, records) = fixture(scoring: WaitingContestScores(gate: gate))
        vm.activeTournamentID = nil // Cold destination: it must select the requested entry itself.
        let start = ContinuousClock.now
        let open = Task { await vm.openContest(tournamentID: tournament.id, lineupNumber: 2) }
        var readyAt: Duration?
        for _ in 0..<500 {
            if vm.isTournamentReady(tournament.id), !vm.leaderboardEntries.isEmpty {
                readyAt = start.duration(to: .now)
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(readyAt != nil)
        #expect(vm.activeTournamentID == tournament.id && vm.activeLineupNumber == 2)
        #expect(Set(vm.fieldEntries.filter(\.isCurrentUser).map { $0.id.uuidString.lowercased() }) == Set(records.map { $0.id.lowercased() }))
        #expect(vm.currentUserEntry?.id.lowercased() == records[1].id.lowercased())
        // Keep the score request suspended after the field is complete too:
        // scores must refine the screen, never gate its initial presentation.
        for _ in 0..<500 {
            // Score fetching can now start alongside field preparation. Keep
            // it suspended until the whole field has painted, proving neither
            // operation holds the other one's presentation off screen.
            if await gate.hasStarted, vm.leaderboardEntries.count == 2000 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await gate.hasStarted)
        #expect(vm.isTournamentReady(tournament.id) && vm.leaderboardEntries.count == 2000)
        await gate.release()
        await open.value
        print("[ContestLoadBenchmark] first visit ready=\(String(describing: readyAt)), complete=\(start.duration(to: .now))")
        #expect(vm.fieldEntries.count == 2000 && vm.leaderboardEntries.count == 2000)
    }
}

private actor ContestScoreGate {
    private var released = false
    private(set) var hasStarted = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        hasStarted = true
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

private nonisolated struct WaitingContestScores: DFSLiveScoringProvider {
    let gate: ContestScoreGate
    @concurrent func fetchScoreSnapshot(for games: [DFSSlateGame]) async throws -> DFSScoreSnapshot {
        await gate.wait()
        return DFSScoreSnapshot(playerFantasyPoints: [:], playerLiveStats: [:], gameLiveInfo: [:], allGamesFinal: false)
    }
}
