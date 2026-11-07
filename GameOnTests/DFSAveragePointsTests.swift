import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized)
@MainActor
struct DFSAveragePointsTests {
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle(for: AverageFixtureProtocol.self).url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }

    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    private var games: [DFSSlateGame] {
        [DFSSlateGame(id: "liverpool", awayTeam: "FUL", homeTeam: "LIV", startTime: date("2026-09-12T14:00:00Z")),
         DFSSlateGame(id: "chelsea", awayTeam: "HUL", homeTeam: "CHE", startTime: date("2026-09-12T14:00:00Z")),
         DFSSlateGame(id: "palace", awayTeam: "IPS", homeTeam: "CRY", startTime: date("2026-09-12T14:00:00Z"))]
    }
    private var players: [DFSPlayer] {
        [DFSPlayer(id: "epl-157892", name: "Virgil van Dijk", team: "LIV", position: "DEF", salary: 4200, projectedPoints: 9.1, gameID: "liverpool"),
         DFSPlayer(id: "davis", name: "Leif Davis", team: "IPS", position: "DEF", salary: 4300, projectedPoints: 9.8, gameID: "palace"),
         DFSPlayer(id: "mendy", name: "Nobel Mendy", team: "HUL", position: "DEF", salary: 4200, projectedPoints: 10.1, gameID: "chelsea"),
         DFSPlayer(id: "hato", name: "Jorrel Hato", team: "CHE", position: "DEF", salary: 4100, projectedPoints: 8.6, gameID: "chelsea"),
         DFSPlayer(id: "ekitike", name: "Hugo Ekitiké", team: "LIV", position: "FWD", salary: 8000, projectedPoints: 17, gameID: "liverpool")]
    }

    @Test func screenshotPlayersShowPublishedAverageInsteadOfProjection() throws {
        let pool = try JSONDecoder().decode(DFSAveragePointsProvider.Pool.self, from: fixture("dfs-average-153257"))
        let averages = pool.averages(for: players, games: games, sport: "EPL")
        #expect(averages == ["epl-157892": 4.7, "davis": 9.1, "mendy": 9.1, "hato": 6.9])
        #expect(averages["ekitike"] == nil) // DK publishes "-", RG substitutes 17.
        #expect(players[0].projectedPoints == 9.1)
    }

    @Test func captainDuplicatesDoNotMultiplyAverage() throws {
        let pool = try JSONDecoder().decode(DFSAveragePointsProvider.Pool.self, from: fixture("dfs-average-153258"))
        #expect(pool.averages(for: players, games: games, sport: "EPL") == ["mendy": 9.1, "hato": 6.9])
    }

    @Test func selectsCorrectLeagueDateAndScoringFormat() throws {
        let index = try JSONDecoder().decode(DFSAveragePointsProvider.Index.self, from: fixture("dfs-average-draftgroups"))
        let candidates = index.candidates(sport: "EPL", games: games)
        #expect(candidates.map(\.draftGroupId) == [153257, 153258])
        #expect(index.candidates(sport: "UCL", games: games).isEmpty)
    }

    @Test func teamAliasesMatchButWrongPositionDateAndAmbiguousNameDoNot() throws {
        let pool = try JSONDecoder().decode(DFSAveragePointsProvider.Pool.self, from: fixture("dfs-average-153257"))
        let teamAlias = DFSPlayer(id: "alias", name: "Virgil van Dijk", team: "LIVERPOOL", position: "DEF", salary: 4200, projectedPoints: 9.1, gameID: "liverpool")
        let wrongPosition = DFSPlayer(id: "wrong", name: "Virgil van Dijk", team: "LIV", position: "GK", salary: 4200, projectedPoints: 9.1, gameID: "liverpool")
        let tomorrow = [DFSSlateGame(id: "liverpool", awayTeam: "FUL", homeTeam: "LIV", startTime: date("2026-09-13T14:00:00Z"))]
        #expect(pool.averages(for: [teamAlias], games: games, sport: "EPL") == ["alias": 4.7])
        #expect(pool.averages(for: [wrongPosition], games: games, sport: "EPL").isEmpty)
        #expect(pool.averages(for: [players[0]], games: tomorrow, sport: "EPL").isEmpty)
        var json = try JSONSerialization.jsonObject(with: fixture("dfs-average-153257")) as! [String: Any]
        var rows = json["draftables"] as! [[String: Any]]
        var duplicate = rows.first { ($0["displayName"] as? String) == "Virgil van Dijk" }!
        duplicate["playerId"] = 9999999
        rows.append(duplicate)
        json["draftables"] = rows
        let ambiguous = try JSONDecoder().decode(DFSAveragePointsProvider.Pool.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(ambiguous.averages(for: [players[0]], games: games, sport: "EPL").isEmpty)
    }

    @Test func nflUsesItsOwnStatIDAndMatchesTeamDefense() throws {
        let pool = try JSONDecoder().decode(DFSAveragePointsProvider.Pool.self, from: fixture("dfs-average-151307"))
        let game = DFSSlateGame(id: "detroit", awayTeam: "NO", homeTeam: "DET", startTime: date("2026-09-13T17:00:00Z"))
        let gibbs = DFSPlayer(id: "gibbs", name: "Jahmyr Gibbs", team: "DET", position: "RB", salary: 8000, projectedPoints: 8.5, gameID: game.id)
        let lions = DFSPlayer(id: "lions", name: "Detroit Lions", team: "DET", position: "DST", salary: 3200, projectedPoints: 6, gameID: game.id)
        let values = pool.averages(for: [gibbs, lions], games: [game], sport: "NFL")
        #expect(values["gibbs"] == 22.3)
        #expect(values["lions"] != nil)
    }

    @Test func zeroNegativeAndMissingAveragesRemainDistinct() throws {
        let cases: [(Any, Double?)] = [(0, 0), ("-2.5", -2.5), ("-", nil), ("NaN", nil)]
        for (raw, expected) in cases {
            var json = try JSONSerialization.jsonObject(with: fixture("dfs-average-153257")) as! [String: Any]
            var row = (json["draftables"] as! [[String: Any]]).first { ($0["displayName"] as? String) == "Virgil van Dijk" }!
            row["draftStatAttributes"] = [["id": 745, "value": raw], ["id": -2, "value": "18"]]
            json["draftables"] = [row]
            let pool = try JSONDecoder().decode(DFSAveragePointsProvider.Pool.self, from: JSONSerialization.data(withJSONObject: json))
            #expect(pool.averages(for: players, games: games, sport: "EPL")[players[0].id] == expected)
            json["draftStats"] = [["id": -2, "abbr": "OPRK"]]
            let noAverageDefinition = try JSONDecoder().decode(DFSAveragePointsProvider.Pool.self, from: JSONSerialization.data(withJSONObject: json))
            #expect(noAverageDefinition.averages(for: players, games: games, sport: "EPL").isEmpty)
        }
    }

    @Test func loadsOncePerPoolCachesAndSortsByAverage() async throws {
        AverageFixtureProtocol.index = try fixture("dfs-average-draftgroups")
        AverageFixtureProtocol.pool = try fixture("dfs-average-153257")
        AverageFixtureProtocol.requests = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AverageFixtureProtocol.self]
        let provider = DFSAveragePointsProvider(session: URLSession(configuration: config))
        let viewModel = DFSViewModel(sport: "EPL")
        viewModel.players = players
        viewModel.slateGames = games
        viewModel.sortOrder = .average
        _ = viewModel.filteredPlayers // Prime the cache before averages arrive.
        await viewModel.loadAveragePoints(provider: provider)
        #expect(viewModel.averagePlayerPoints["epl-157892"] == 4.7)
        #expect(viewModel.filteredPlayers.map(\.id) == ["davis", "mendy", "hato", "epl-157892", "ekitike"])
        let before = AverageFixtureProtocol.requests
        await viewModel.loadAveragePoints(provider: provider)
        // A failed LineupHQ lookup may retry; the DK index/pool stay cached.
        #expect(AverageFixtureProtocol.requests.filter { $0.hasPrefix("https://api.draftkings.com/") }
            == before.filter { $0.hasPrefix("https://api.draftkings.com/") })
        #expect(before.filter { $0.contains("153258/") }.isEmpty) // Covered by classic.
        viewModel.averagePlayerPoints = ["davis": 0, "mendy": -1]
        #expect(viewModel.filteredPlayers.prefix(2).map(\.id) == ["davis", "mendy"])
        #expect(viewModel.players[0].projectedPoints == 9.1)
    }
}

private final class AverageFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var index = Data()
    nonisolated(unsafe) static var pool = Data()
    nonisolated(unsafe) static var requests: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.requests.append(url.absoluteString)
        let isIndex = url.lastPathComponent == "v1"
        let found = isIndex || url.path.contains("153257/")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: found ? 200 : 503, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: isIndex ? Self.index : Self.pool)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
