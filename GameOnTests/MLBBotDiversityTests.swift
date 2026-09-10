import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized)
@MainActor
struct MLBBotDiversityTests {
    private func fixture(_ name: String) throws -> [String: Any] {
        let url = try #require(Bundle(for: MLBFixtureBundle.self).url(forResource: name, withExtension: "json"))
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func pool() throws -> [DFSPlayer] {
        let summary = try fixture("mlb-tor-ath-summary")
        let prices = try fixture("mlb-tor-ath-prices")
        let salaries = try #require(prices["salaries"] as? [String: Int])
        let positions = try #require(prices["positions"] as? [String: String])
        let box = try #require(summary["boxscore"] as? [String: Any])
        let teams = try #require(box["players"] as? [[String: Any]])
        var players: [DFSPlayer] = []
        for team in teams {
            let abbreviation = (team["team"] as? [String: Any])?["abbreviation"] as? String ?? ""
            for category in team["statistics"] as? [[String: Any]] ?? [] {
                for row in category["athletes"] as? [[String: Any]] ?? [] {
                    let athlete = try #require(row["athlete"] as? [String: Any])
                    let id = "mlb-" + (try #require(athlete["id"] as? String))
                    guard let salary = salaries[id] else { continue }
                    var p = DFSPlayer(id: id, name: athlete["displayName"] as? String ?? id, team: abbreviation,
                                      position: positions[id] ?? "UTIL", salary: salary, projectedPoints: Double(salary) / 1000,
                                      gameID: "401816881", battingOrder: MLBDFSLineupStatus.battingOrder(row))
                    // A price listing must not admit a non-starting batter.
                    p.isConfirmedActive = true
                    players.append(p)
                }
            }
        }
        return players
    }

    @Test func aSubstitutesBattingOrderDoesNotMakeHimAStarter() throws {
        #expect(MLBDFSLineupStatus.battingOrder(["starter": false, "batOrder": 2]) == nil)
        #expect(MLBDFSLineupStatus.battingOrder(["starter": true, "batOrder": "9"]) == 9)
        #expect(MLBDFSLineupStatus.battingOrder(["starter": 1, "batOrder": 0]) == nil)
        let starters = MLBDFSBotPolicy.starters(from: try pool())
        #expect(starters.count == 20)
        #expect(!starters.contains { $0.id == "mlb-32078" }) // Springer substituted into slot 2
        #expect(starters.contains { $0.id == "mlb-42081" })  // Kirk started, even below the old spend target
    }

    @Test func scoringSnapshotPreservesStartingRolesAndTeamsForSettlement() async throws {
        MLBFixtureProtocol.summary = try JSONSerialization.data(withJSONObject: fixture("mlb-tor-ath-summary"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MLBFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let game = DFSSlateGame(id: "mlb-regression-fixture", awayTeam: "TOR", homeTeam: "ATH", startTime: .distantPast)
        let snapshot = try await ESPNMLBDFSLiveScoringProvider(session: session).fetchScoreSnapshot(for: [game])
        #expect(snapshot.allGamesFinal)
        #expect(snapshot.playerLiveStats["mlb-32078"]?.extraStats?["BO"] == nil)
        #expect(snapshot.playerLiveStats["mlb-32078"]?.extraStats?["XI"] == nil)
        #expect(snapshot.playerLiveStats["mlb-41318"]?.extraStats?["XI"] == 1)
        #expect(snapshot.playerLiveStats["mlb-41318"]?.team == "TOR")
        #expect(snapshot.playerLiveStats["mlb-4179551"]?.team == "ATH")
        #expect(snapshot.playerLiveStats.values.filter { $0.extraStats?["XI"] == 1 }.count == 20)
        let reconstructed = try pool().compactMap { p -> DFSPlayer? in
            guard let stats = snapshot.playerLiveStats[p.id], stats.extraStats?["XI"] == 1 else { return nil }
            return DFSPlayer(id: p.id, name: p.name, team: stats.team ?? "", position: p.position,
                             salary: p.salary, projectedPoints: Double(p.salary) / 1000,
                             battingOrder: stats.extraStats?["BO"])
        }
        #expect(MLBDFSBotPolicy.hasCompleteLineups(reconstructed))
    }

    @Test func missingTeamOrPartialAnnouncementCannotDraftAField() throws {
        let players = try pool()
        #expect(MLBDFSBotPolicy.hasCompleteLineups(players))
        #expect(!MLBDFSBotPolicy.hasCompleteLineups(players.filter { $0.team == "TOR" }))
        let partial = players.filter { $0.id != "mlb-42081" }
        #expect(MLBDFSBotPolicy.generateShowdown(from: partial, salaryCap: 50000, lineupSize: 6).isEmpty)
    }

    @Test func reorderedClonesAreRejectedBeforeSettlement() {
        let clone = ["a", "b", "c", "d", "e", "f"]
        let field = (0..<2000).map { _ in clone.shuffled() }
        #expect(!MLBDFSBotPolicy.isDiverseField(field, lineupSize: 6))
        #expect(!MLBDFSBotPolicy.isDiverseField([["a"]], lineupSize: 6))
    }

    private func expensivePitcherPool() throws -> [DFSPlayer] {
        let url = try #require(Bundle(for: MLBFixtureBundle.self).url(forResource: "mlb-tex-sea-starters", withExtension: "json"))
        let rows = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        return try rows.map { row in
            let salary = try #require(row["salary"] as? Int)
            return DFSPlayer(id: try #require(row["id"] as? String), name: try #require(row["name"] as? String),
                             team: try #require(row["team"] as? String), position: try #require(row["position"] as? String),
                             salary: salary, projectedPoints: Double(salary) / 1000,
                             gameID: "401816887", battingOrder: row["battingOrder"] as? Int)
        }
    }

    @Test func expensivePitchersStillFillEveryBotAcrossAllBatches() async throws {
        let players = try expensivePitcherPool()
        let vm = DFSViewModel(sport: "MLB")
        var published: [[String]] = []
        let field = await vm.generateBotLineupsOffMain(count: 2000, from: players, salaryCap: 50000,
                                                     lineupSize: 6, isSingleGame: true) { batch in
            #expect(batch.allSatisfy { $0.count == 6 })
            published += batch
        }
        #expect(MLBDFSBotPolicy.isCompleteField(field, expectedCount: 2000, lineupSize: 6))
        #expect(published == field)
        #expect(MLBDFSBotPolicy.isDiverseField(field, lineupSize: 6))
        let byID = Dictionary(uniqueKeysWithValues: players.map { ($0.id, $0) })
        var twoPitcherBuilds = 0
        for ids in field {
            let picks = ids.compactMap { byID[$0] }
            #expect(picks.count == 6)
            #expect(Set(picks.map(\.team)).count == 2)
            let spent = picks.enumerated().reduce(0) { $0 + $1.element.salary + ($1.offset == 0 ? $1.element.salary / 2 : 0) }
            #expect(spent <= 50000)
            if picks.filter(MLBDFSBotPolicy.isPitcher).count == 2 { twoPitcherBuilds += 1 }
        }
        #expect(twoPitcherBuilds > 200)
        print("[MLB TEX/SEA] \(field.count)/2000 complete; \(twoPitcherBuilds) two-pitcher lineups")
    }

    @Test func incompleteFieldsStayIncompleteAndImpossiblePoolsPublishNoEmptyBots() async throws {
        let ids = ["a", "b", "c", "d", "e", "f"]
        #expect(!MLBDFSBotPolicy.isCompleteField(Array(repeating: ids, count: 25), expectedCount: 2000, lineupSize: 6))
        #expect(!MLBDFSBotPolicy.isCompleteField([ids, []], expectedCount: 2, lineupSize: 6))
        #expect(!MLBDFSBotPolicy.isCompleteField([Array(repeating: "a", count: 6)], expectedCount: 1, lineupSize: 6))
        let vm = DFSViewModel(sport: "MLB")
        let field = await vm.generateBotLineupsOffMain(count: 50, from: try expensivePitcherPool(), salaryCap: 100,
                                                     lineupSize: 6, isSingleGame: true) { batch in
            #expect(batch.isEmpty)
        }
        #expect(field.isEmpty)
    }

    @Test func cachedCompletionCountsRealEntriesAndRequiresEveryBotSlot() {
        let vm = DFSViewModel(sport: "MLB")
        let tournament = DFSTournament(id: "mlb-test-sg-3", title: "TEX @ SEA", league: "MLB",
                                       entryCount: 3, lineupSize: 6, salaryCap: 50000, isSingleGame: true)
        let ids = ["a", "b", "c", "d", "e", "f"]
        let human = DFSFieldEntry(id: UUID(), name: "Human", playerIDs: ids, isCurrentUser: true, isRealUser: true)
        let bot = DFSFieldEntry(id: UUID(), name: "Bot", playerIDs: ids, isCurrentUser: false)
        let empty = DFSFieldEntry(id: UUID(), name: "Empty", playerIDs: [], isCurrentUser: false)
        #expect(!vm.hasCompleteBotField([human, bot], for: tournament))
        #expect(!vm.hasCompleteBotField([human, bot, empty], for: tournament))
        let other = DFSFieldEntry(id: UUID(), name: "Other human", playerIDs: ids, isCurrentUser: false, isRealUser: true)
        #expect(vm.hasCompleteBotField([human, bot, other], for: tournament))
    }

    @Test func actualGamePricesProduceDiverseTwoThousandEntryField() async throws {
        let players = try pool()
        let gen = DFSBotGenerator(sport: "MLB", activeTournamentID: "mlb-20260909-sg-401816881-2000", poolRevision: 1,
                                  slateGames: [], startedGameIDs: [], poolsCache: DFSBotGenPoolsCache())
        let lineups = await Task.detached {
            (0..<2000).map { _ in gen.generateBotLineup(from: players, salaryCap: 50000, lineupSize: 6, isSingleGame: true) }
        }.value
        let byID = Dictionary(uniqueKeysWithValues: players.map { ($0.id, $0) })
        let starterIDs = Set(MLBDFSBotPolicy.starters(from: players).map(\.id))
        var ownership: [String: Int] = [:]
        var pitcherCounts: [Int: Int] = [:]
        var salaries: [Int] = []
        for ids in lineups {
            #expect(ids.count == 6 && Set(ids).count == 6)
            #expect(Set(ids).isSubset(of: starterIDs))
            let picks = ids.compactMap { byID[$0] }
            #expect(Set(picks.map(\.team)).count == 2)
            let spent = picks.enumerated().reduce(0) { $0 + Int(Double($1.element.salary) * ($1.offset == 0 ? 1.5 : 1)) }
            #expect(spent <= 50000)
            salaries.append(spent)
            pitcherCounts[picks.filter(MLBDFSBotPolicy.isPitcher).count, default: 0] += 1
            for id in ids { ownership[id, default: 0] += 1 }
        }
        #expect(MLBDFSBotPolicy.isDiverseField(lineups, lineupSize: 6))
        #expect(ownership.count == 20)
        #expect((ownership.values.max() ?? 2000) < 1900)
        #expect((pitcherCounts[0] ?? 0) > 200 && (pitcherCounts[1] ?? 0) > 600 && (pitcherCounts[2] ?? 0) > 300)
        print("[MLB regression] unique rosters=\(Set(lineups.map { $0.sorted().joined(separator: "|") }).count), max ownership=\(ownership.values.max() ?? 0)/2000, pitcher counts=\(pitcherCounts), spend=\(salaries.min() ?? 0)...\(salaries.max() ?? 0)")

    }
}

private final class MLBFixtureBundle: NSObject {}

private final class MLBFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var summary = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.summary)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
