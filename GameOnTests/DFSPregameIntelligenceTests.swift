import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct DFSPregameIntelligenceTests {
    private let now = Date()
    private var game: DFSSlateGame { .init(id: "g", awayTeam: "A", homeTeam: "IND", startTime: now.addingTimeInterval(900)) }
    private var braden: DFSPlayer { .init(id: "nba-braden", name: "Braden Smith", team: "IND", position: "PG", salary: 3100, projectedPoints: 1.5, gameID: "g") }
    private func signal(projection: Double = 24, out: Bool = false, starter: Bool = true, at: Date? = nil, gameID: String = "g") -> DFSPregameSignal {
        .init(projection: projection, out: out, starter: starter, battingOrder: nil, observedAt: at ?? now, gameID: gameID, sources: ["rotowire-confirmed-lineups"])
    }

    @Test func starterEstimateChangesOnlyGeneratorCopiesAndKeepsSalaryAndIdentity() {
        let result = DFSPregameProjection.applying(to: [braden], signals: [braden.id: signal()], games: [game], sport: "NBA", now: now)
        #expect(result[0].projectedPoints == 24)
        #expect(result[0].salary == 3100 && result[0].id == braden.id && result[0].gameID == "g")
        #expect(braden.projectedPoints == 1.5)
    }

    @Test func wrongGameFutureStaleAndPostTipObservationsAreIgnored() {
        let bad = [signal(gameID: "other"), signal(at: now.addingTimeInterval(1)), signal(at: game.startTime), signal(at: game.startTime.addingTimeInterval(-7*3600)), signal(projection: .nan)]
        for s in bad {
            let result = DFSPregameProjection.applying(to: [braden], signals: [braden.id: s], games: [game], sport: "NBA", now: now)
            #expect(result == [braden])
        }
    }

    @Test func preTipSnapshotCanBeRestoredAfterLockWithoutReadingGamePerformance() {
        let result = DFSPregameProjection.applying(to: [braden], signals: [braden.id: signal()], games: [game], sport: "NBA", now: now.addingTimeInterval(7200))
        #expect(result[0].projectedPoints == 24)
    }

    @Test func availabilityAndGoalieChangesOverrideOldProbablesForBots() {
        var goalie = DFSPlayer(id: "goalie", name: "Goalie", team: "IND", position: "G", salary: 8000, projectedPoints: 18, gameID: "g")
        goalie.isStartingGoalie = true
        var s = signal(projection: 0, out: true, starter: false); s.roleKnown = true
        let result = DFSPregameProjection.applying(to: [goalie], signals: [goalie.id: s], games: [game], sport: "NHL", now: now)[0]
        #expect(result.injuryStatus == "O" && !result.isStartingGoalie && result.projectedPoints == 0)
        #expect(goalie.isStartingGoalie && goalie.injuryStatus == nil)
    }

    @Test func freshAvailableSignalClearsAnOldOutFlagWithoutInventingAStarter() {
        let old = DFSPlayer(id: braden.id, name: braden.name, team: braden.team, position: braden.position,
            salary: braden.salary, projectedPoints: 0, gameID: "g", injuryStatus: "O", isConfirmedActive: false)
        let result = DFSPregameProjection.applying(to: [old], signals: [old.id: signal(projection: 18, starter: false)], games: [game], sport: "NBA", now: now)[0]
        #expect(result.injuryStatus == nil && result.projectedPoints == 18)
        #expect(!result.isConfirmedActive && old.injuryStatus == "O")
    }

    @Test func everySportUsesTheSamePregameAvailabilityGuard() {
        for sport in ["NBA","WNBA","NCAAM","NFL","CFB","MLB","NHL","EPL","UCL","WC","PGA","UFC","NASCAR"] {
            let result = DFSPregameProjection.applying(to: [braden], signals: [braden.id: signal(projection: 0, out: true)], games: [game], sport: sport, now: now)
            #expect(result[0].injuryStatus == "O" && result[0].projectedPoints == 0)
        }
    }

    @Test func serializedServerSnapshotRetainsTimestampAndRoleProvenance() throws {
        let json = """
        {"revision":4,"signals":{"nba-braden":{"projection":24,"out":false,"starter":true,"role_known":true,"observed_at":"2026-11-03T00:15:00.123Z","game_id":"g","sources":["rotowire-confirmed-lineups"]}}}
        """
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let row = try decoder.decode(DFSPregameSnapshot.self, from: Data(json.utf8))
        #expect(row.revision == 4 && row.signals[braden.id]?.roleKnown == true)
        #expect(row.signals[braden.id]?.sources == ["rotowire-confirmed-lineups"])
    }

    @Test func futureEntryManifestUsesExactScopeAndFrozenPrices() throws {
        let vm = DFSViewModel()
        let later = DFSSlateGame(id: "later", awayTeam: "C", homeTeam: "D", startTime: now.addingTimeInterval(3*86400))
        vm.slateGames = [game, later]
        vm.players = [braden, .init(id: "other", name: "Other", team: "C", position: "PG", salary: 5000, projectedPoints: 25, gameID: "later")]
        let t = DFSTournament(id: "future", title: "Future", league: "NBA", entryCount: 2000, lineupSize: 8, salaryCap: 50000, windowGameIDs: ["later"])
        let scope = try #require(vm.makePregameScope(for: t, prices: [braden.id: 3100, "other": 4700]))
        #expect(scope.games.map(\.id) == ["later"] && scope.players.map(\.id) == ["other"])
        #expect(scope.players[0].salary == 4700 && scope.tournamentID == "future")
    }

    @Test func cheapAnnouncedStarterReceivesBotExposureInsteadOfFailingTheHistoricalFloor() {
        var pool: [DFSPlayer] = [braden]
        for i in 0..<30 {
            let position = ["PG","SG","SF","PF","C"][i%5]
            pool.append(.init(id: "p\(i)", name: "Player \(i)", team: i%2 == 0 ? "A" : "IND", position: position,
                salary: 5000 + (i%8)*500, projectedPoints: 23 + Double(i%8)*2, gameID: "g"))
        }
        let cold = DFSBotGenerator(sport: "NBA", activeTournamentID: "test", poolRevision: 1, slateGames: [game], startedGameIDs: [], poolsCache: DFSBotGenPoolsCache())
        var fresh = cold
        fresh.pregameSignals = [braden.id: signal()]
        // Separate pool caches represent the VM's revision bump when a snapshot arrives.
        fresh = DFSBotGenerator(sport: "NBA", activeTournamentID: "test", poolRevision: 2, slateGames: [game], startedGameIDs: [], poolsCache: DFSBotGenPoolsCache(), pregameSignals: fresh.pregameSignals)
        let old = (0..<20).map { _ in cold.generateBotLineup(from: pool, salaryCap: 50000, lineupSize: 8, rosterSlots: NBARosterSlots.classic) }
        #expect(old.allSatisfy { !$0.contains(braden.id) })
        let lineups = (0..<200).map { _ in fresh.generateBotLineup(from: pool, salaryCap: 50000, lineupSize: 8, rosterSlots: NBARosterSlots.classic) }
        #expect(lineups.contains { $0.contains(braden.id) })
        let byID = Dictionary(uniqueKeysWithValues: pool.map { ($0.id,$0) })
        #expect(lineups.allSatisfy { ids in ids.count == 8 && Set(ids).count == 8 && ids.reduce(0) { $0 + byID[$1]!.salary } <= 50000 })
        #expect(Set(lineups.map { $0.sorted().joined(separator: ",") }).count > 50)
    }

    @Test func coldRefreshReplacesEarlyDiskFieldBeforeAnyScreenIsOpen() throws {
        let vm = DFSViewModel(sport: "NBA")
        let id = "nba-20261225-test-\\(UUID().uuidString)"
        defer { LockedTournamentDiskCache.remove(id) }
        let first = DFSSlateGame(id: "early", awayTeam: "NY", homeTeam: "SA", startTime: now.addingTimeInterval(-7200), state: "post")
        vm.slateGames = [first, game]
        let t = DFSTournament(id: id, title: "NBA", league: "NBA", entryCount: 2000, lineupSize: 8, salaryCap: 50000)
        vm.tournaments = [t]
        func record(_ count: Int) -> DFSTournamentRecord {
            let bots = (0..<1999).map { index in
                BotFieldEntry(name: "bot-\\(index)", playerIDs: ["pg","sg","sf",index < count ? "starter" : "other","c","g","f","util"])
            }
            return .init(id: id, title: "NBA", league: "NBA", lockTime: first.startTime, botField: bots)
        }
        func displayed() throws -> String {
            let bots = try #require(LockedTournamentDiskCache.load(id)?.botField)
            var counter = DFSOwnershipCounter(hasMVP: false)
            for bot in bots { counter.record(lineup: bot.playerIDs) }
            counter.record(lineup: ["starter"])
            return try #require(counter.ownership(for: "starter")).text
        }
        let early = record(2)
        LockedTournamentDiskCache.save(early)
        #expect(try displayed() == "0.15%")
        #expect(vm.adoptPregameField(record(354), for: t, revision: 18))
        #expect(vm.fieldEntries.isEmpty)
        #expect(try displayed() == "18%")
        #expect(!vm.adoptPregameField(early, for: t, revision: 17))
        #expect(try displayed() == "18%")
    }

    @Test func pregameChangesRefreshBothLeaderboardsAndKeepHumanEntriesAndBotIDs() throws {
        let vm = DFSViewModel(sport: "NBA")
        vm.userID = "me"
        vm.slateGames = [game]
        let tid = "nba-20261225-test-\\(UUID().uuidString)"
        defer { LockedTournamentDiskCache.remove(tid) }
        let t = DFSTournament(id: tid, title: "NBA", league: "NBA", entryCount: 3, lineupSize: 1, salaryCap: 50000)
        vm.tournaments = [t]
        vm.activeTournamentID = tid
        vm.players = ["old","new","mine","theirs"].map {
            DFSPlayer(id: $0, name: $0, team: "IND", position: "PF", salary: 7300, projectedPoints: 36, gameID: game.id)
        }
        let own = DFSFieldEntry(id: UUID(), name: "You", playerIDs: ["mine"], isCurrentUser: true)
        let friend = DFSFieldEntry(id: UUID(), name: "Friend", playerIDs: ["theirs"], isCurrentUser: false, isRealUser: true)
        let bot = DFSFieldEntry(id: UUID(), name: "Bot", playerIDs: ["old"], isCurrentUser: false)
        vm.publishPreparedContest(tournamentID: tid, viewerID: "me", field: [own, friend, bot], leaderboard: [],
                                  entries: [], profileNames: [:], complete: true)
        vm.livePlayerPoints = ["mine": 20, "theirs": 10, "new": 40, "old": 5]
        vm.livePlayerPointsSlatePrefix = "nba-20261225"
        let record = DFSTournamentRecord(id: tid, title: "NBA", league: "NBA", lockTime: game.startTime,
            botField: [.init(name: "Bot", playerIDs: ["new"]), .init(name: "overflow", playerIDs: ["old"])])
        #expect(vm.adoptPregameField(record, for: t, revision: 2))
        #expect(vm.fieldEntries.count == 3 && vm.fieldEntries.contains(own) && vm.fieldEntries.contains(friend))
        #expect(vm.fieldEntries.first { $0.id == bot.id }?.playerIDs == ["new"])
        #expect(vm.leaderboardEntries.first?.id == bot.id)
        #expect(vm.cachedLeaderboard(for: tid)?.first?.points == 40)
    }
}
