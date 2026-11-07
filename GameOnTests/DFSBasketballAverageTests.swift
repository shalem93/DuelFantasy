import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct DFSBasketballAverageTests {
    private let now = DFSSlateDateScope.parseInstant("2026-11-07T11:00:00Z")!
    private func fixture(_ name: String = "ncaam-payne-current-2027") throws -> Data {
        let url = try #require(Bundle(for: BasketballAverageFixtureProtocol.self).url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }
    private func json() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: fixture()) as? [String: Any])
    }
    private func provider(_ routes: [String: Data]) -> DFSAveragePointsProvider {
        BasketballAverageFixtureProtocol.install(routes)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BasketballAverageFixtureProtocol.self]
        return DFSAveragePointsProvider(session: URLSession(configuration: config))
    }
    private var game: DFSSlateGame {
        .init(id: "maryland", awayTeam: "MD", homeTeam: "GTWN", startTime: now.addingTimeInterval(3600))
    }
    private func player(_ id: String = "5105823", sport: String = "NCAAM") -> DFSPlayer {
        .init(id: "\(sport.lowercased())-\(id)", name: id == "5210434" ? "Baba Oladotun" : "Pharrel Payne",
              team: "MD", position: "F", salary: 11900, projectedPoints: 45, gameID: game.id)
    }

    @Test func picturedPlayersUseThisSeasonInsteadOfDKOrLastYear() async throws {
        let source = provider(["5105823|2027": try fixture(), "5105823|2026": try fixture("ncaam-payne-previous-2026"),
                               "5210434|2027": try fixture("ncaam-oladotun-current-2027")])
        let players = [player(), player("5210434")]
        let values = await source.averages(sport: "NCAAM", players: players, games: [game], now: now)
        #expect(values[players[0].id] == 27.5)
        #expect(values[players[1].id] == 17)
        #expect(values[players[0].id] != 30.7)
        #expect(BasketballAverageFixtureProtocol.requests.count == 2)
        #expect(BasketballAverageFixtureProtocol.requests.allSatisfy { $0.contains("season=2027") && !$0.contains("draftkings") })
    }

    @Test func nbaAndWNBAIncludeMonthGroupsAndBonusesButExcludePreseason() async throws {
        // Match the shared contest scorer's mutually exclusive DD/TD bonuses.
        let cases: [(String, String, Int, String, Double)] = [
            ("NBA", "1966", 2027, "nba-current-average-2027", 308.25 / 8),
            ("WNBA", "4433403", 2026, "wnba-current-average-2026", 1860.0 / 44)
        ]
        for (sport, id, season, file, expected) in cases {
            let p = player(id, sport: sport)
            let source = provider(["\(id)|\(season)": try fixture(file)])
            let values = await source.averages(sport: sport, players: [p], games: [game], now: now)
            #expect(abs((values[p.id] ?? 0) - expected) < 0.00001)
            #expect(BasketballAverageFixtureProtocol.requests.first?.contains("basketball/" + sport.lowercased()) == true)
        }
    }

    @Test func basketballUsesEndingYearAndWNBAUsesCalendarYearAcrossRollover() {
        for sport in ["NBA", "NCAAM"] {
            #expect(DFSBasketballSeason.year(sport: sport, at: now) == 2027)
            #expect(DFSBasketballSeason.year(sport: sport, at: DFSSlateDateScope.parseInstant("2027-01-02T12:00:00Z")!) == 2027)
            #expect(DFSBasketballSeason.year(sport: sport, at: DFSSlateDateScope.parseInstant("2027-08-02T12:00:00Z")!) == 2028)
        }
        #expect(DFSBasketballSeason.year(sport: "WNBA", at: now) == 2026)
    }

    private func synthetic(events: [(String, String, Int, String)], preseason: Bool = false) throws -> Data {
        var payload = try json()
        let labels = payload["labels"] as! [String]
        var metadata: [String: Any] = [:]
        var rows: [[String: Any]] = []
        for (id, date, points, result) in events {
            metadata[id] = ["gameDate": date, "gameResult": result, "atVs": "vs", "opponent": ["abbreviation": "OPP"]]
            var stats = labels.map { _ in "0" }
            stats[labels.firstIndex(of: "MIN")!] = "20"
            stats[labels.firstIndex(of: "PTS")!] = String(points)
            rows.append(["eventId": id, "stats": stats])
        }
        var categories: [[String: Any]] = [["splitType": "2", "events": rows]]
        if preseason, let row = rows.first { categories.append(["splitType": "1", "events": [row]]) }
        payload["events"] = metadata
        payload["seasonTypes"] = [["categories": categories]]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    @Test func usesTheWholeSeasonBeyondTheLastFifteenGames() async throws {
        let data = try synthetic(events: (1...17).map { n in
            ("game-\(n)", String(format: "2026-10-%02dT12:00:00Z", n), n == 1 ? 50 : 2, "W")
        })
        let values = await provider(["5105823|2027": data]).averages(sport: "NCAAM", players: [player()], games: [game], now: now)
        #expect(abs((values[player().id] ?? 0) - 82.0 / 17) < 0.00001)
    }

    @Test func rejectsPreviousSeasonResponseEvenIfDKWouldHaveAnAverage() async throws {
        let source = provider(["5105823|2027": try fixture("ncaam-payne-previous-2026")])
        #expect(await source.averages(sport: "NCAAM", players: [player()], games: [game], now: now).isEmpty)
        #expect(BasketballAverageFixtureProtocol.requests.count == 1)
    }

    @Test func excludesLiveFuturePriorSeasonExhibitionsDNPAndDuplicateRowsButKeepsZero() async throws {
        var payload = try #require(JSONSerialization.jsonObject(with: synthetic(events: [
            ("zero", "2026-11-01T12:00:00Z", 0, "W"), ("played", "2026-11-02T12:00:00Z", 20, "L"),
            ("live", "2026-11-07T10:00:00Z", 100, ""), ("future", "2026-11-08T12:00:00Z", 100, "W"),
            ("old", "2025-11-01T12:00:00Z", 100, "W"), ("exhibition", "2026-10-01T12:00:00Z", 100, "W"),
            ("dnp", "2026-11-03T12:00:00Z", 0, "W")])) as? [String: Any])
        let labels = payload["labels"] as! [String]
        var types = payload["seasonTypes"] as! [[String: Any]]
        var categories = types[0]["categories"] as! [[String: Any]]
        var rows = categories[0]["events"] as! [[String: Any]]
        let exhibition = rows.remove(at: rows.firstIndex { ($0["eventId"] as? String) == "exhibition" }!)
        var dnp = rows.last!["stats"] as! [String]
        dnp[labels.firstIndex(of: "MIN")!] = "DNP"
        rows[rows.count - 1]["stats"] = dnp
        rows.append(rows[1])
        categories[0]["events"] = rows
        categories.append(["splitType": "1", "events": [exhibition]])
        types[0]["categories"] = categories; payload["seasonTypes"] = types
        let data = try JSONSerialization.data(withJSONObject: payload)
        #expect(await provider(["5105823|2027": data]).averages(sport: "NCAAM", players: [player()], games: [game], now: now)[player().id] == 10)
    }

    @Test func cacheIsSharedAcrossFormatsAndKeyedBySeason() async throws {
        let source = provider(["5105823|2027": try fixture(), "5105823|2028": try fixture()])
        let p = player()
        async let classic = source.averages(sport: "NCAAM", players: [p], games: [game], now: now)
        async let showdown = source.averages(sport: "NCAAM", players: [p], games: [game], now: now)
        let (a, b) = await (classic, showdown)
        #expect(a[p.id] == 27.5 && b[p.id] == 27.5)
        #expect(BasketballAverageFixtureProtocol.requests.count == 1)
        _ = await source.averages(sport: "NCAAM", players: [p], games: [game], now: DFSSlateDateScope.parseInstant("2027-11-07T12:00:00Z")!)
        #expect(BasketballAverageFixtureProtocol.requests.count == 2)
    }

    @Test func builderSortsByCurrentAverageAndNeverFallsBackForAnEmptySeason() async throws {
        let source = provider(["5105823|2027": try fixture(), "5210434|2027": Data("{}".utf8)])
        let vm = DFSViewModel(sport: "NCAAM")
        vm.players = [player("5210434"), player()]; vm.slateGames = [game]; vm.sortOrder = .average
        let original = vm.players
        await vm.loadAveragePoints(provider: source, now: now)
        #expect(vm.averagePointsLabel == "SZN AVG")
        #expect(vm.averagePlayerPoints == [player().id: 27.5])
        #expect(vm.filteredPlayers.map(\.id) == [player().id, player("5210434").id])
        #expect(vm.players == original)
        #expect(BasketballAverageFixtureProtocol.requests.count == 2)
    }
}

private final class BasketballAverageFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var routes: [String: Data] = [:]
    nonisolated(unsafe) private static var seen: [String] = []
    static func install(_ values: [String: Data]) { lock.lock(); defer { lock.unlock() }; routes = values; seen = [] }
    static var requests: [String] { lock.lock(); defer { lock.unlock() }; return seen }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let athlete = url.pathComponents.dropLast().last ?? ""
        let season = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "season" }?.value ?? ""
        Self.lock.lock()
        Self.seen.append(url.absoluteString)
        let data = Self.routes["\(athlete)|\(season)"]
        Self.lock.unlock()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: data == nil ? 503 : 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
