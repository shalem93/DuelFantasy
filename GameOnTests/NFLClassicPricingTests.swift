import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized)
@MainActor
struct NFLClassicPricingTests {
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle(for: NFLClassicFixtureProtocol.self).url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }

    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    private func games() throws -> [DFSSlateGame] {
        let master = try JSONSerialization.jsonObject(with: fixture("nfl-lineuphq-dk-master-20260910")) as! [String: Any]
        let slate = (master["draftkings"] as! [String: [String: Any]])["151307"]!
        return (slate["games"] as! [[String: Any]]).enumerated().map { index, game in
            let start = (game["date"] as! String).replacingOccurrences(of: " ", with: "T") + "Z"
            let away = game["teamAwayHashtag"] as! String
            return DFSSlateGame(id: "game-\(index)", awayTeam: away == "WAS" ? "WSH" : away,
                                homeTeam: game["teamHomeHashtag"] as! String, startTime: date(start))
        }
    }

    private func session(missingFutureMaster: Bool = false, missingDetail: Bool = false) throws -> URLSession {
        NFLClassicFixtureProtocol.master = try fixture("nfl-lineuphq-dk-master-20260910")
        NFLClassicFixtureProtocol.detail = try fixture("nfl-lineuphq-dk-main-151307")
        NFLClassicFixtureProtocol.missingFutureMaster = missingFutureMaster
        NFLClassicFixtureProtocol.missingDetail = missingDetail
        NFLClassicFixtureProtocol.requested = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NFLClassicFixtureProtocol.self]
        return URLSession(configuration: config)
    }

    private func player(_ name: String, salary: Int = 8000, position: String = "QB") -> DFSPlayer {
        DFSPlayer(id: name, name: name, team: "TB", position: position, salary: salary,
                  projectedPoints: 17.2, gameID: "game-0", isConfirmedActive: false,
                  gamesPlayed: 0, playedRecently: false, nflDepthRank: 2)
    }

    @Test func selectsExactMainFromMixedClassicAndShowdownIndex() async throws {
        let session = try session()
        let slate = try #require(await RotoGrindersSalaryProvider.shared.fetchNFLMainClassicSlate(
            games: games(), date: date("2026-09-13T17:00:00Z"), session: session))
        #expect(slate.id == "151307")
        #expect(slate.games.count == 12)
        #expect(slate.salaries.count == 746)
        let detailRequests = NFLClassicFixtureProtocol.requested.filter { $0.contains("/slates/draftkings/") }
        #expect(detailRequests.count == 1)
        #expect(detailRequests.first?.hasSuffix("/07/151307.json") == true)
    }

    @Test func reportedQuarterbacksUseFourThousandDollarDKPrices() async throws {
        let slate = try #require(await RotoGrindersSalaryProvider.shared.fetchNFLMainClassicSlate(
            games: games(), date: date("2026-09-13T17:00:00Z"), session: session()))
        let original = [player("Jahmyr Gibbs", position: "RB"), player("Easton Stick"),
                        player("Mark Gronowski"), player("Cooper Rush", salary: 7800)]
        let priced = NFLClassicPricing.pricedPlayers(original, salaries: slate.salaries)
        #expect(priced.map(\.salary) == [8000, 4000, 4000, 4000])
        #expect(priced.map(\.id) == original.map(\.id))
        #expect(priced.allSatisfy { $0.nflDepthRank == 2 && !$0.isConfirmedActive && !$0.playedRecently })
        #expect(!NFLDFSBotPolicy.isEligible(priced[1]))
    }

    @Test func everyPublishedSalarySurvivesSlateLoadingAndBuilderBudgetMath() async throws {
        struct PublishedPrices: Decodable {
            struct Player: Decodable {
                let playerId: Int
                let displayName: String
                let position: String
                let salary: Int
            }
            let players: [Player]
        }
        // Captured directly from DraftKings, with FLEX duplicates removed.
        let official = try JSONDecoder().decode(PublishedPrices.self, from: fixture("nfl-draftkings-main-151307-prices"))
        let classic = try #require(await RotoGrindersSalaryProvider.shared.fetchNFLMainClassicSlate(
            games: games(), date: date("2026-09-13T17:00:00Z"), session: session()))
        let original = official.players.map {
            DFSPlayer(id: "nfl-\($0.playerId)", name: $0.displayName, team: "TB", position: $0.position,
                      salary: 8000, projectedPoints: 5, gameID: "game-0",
                      injuryStatus: "Q", isConfirmedActive: false, gamesPlayed: 0,
                      playedRecently: false, nflDepthRank: 2)
        }
        let priced = NFLClassicPricing.pricedPlayers(original, salaries: classic.salaries)
        #expect(priced.count == 746)
        let tournament = DFSTournament(id: "nfl-test-\(UUID().uuidString)-2000", title: "NFL Main", league: "NFL",
                                      entryCount: 2000, lineupSize: 9, salaryCap: 50000,
                                      rosterSlots: ["QB", "RB", "RB", "WR", "WR", "WR", "TE", "FLEX", "DST"])
        let vm = DFSViewModel(sport: "NFL", slateProvider: NFLPriceSlateFixture(
            slate: DFSSlate(tournament: tournament, includedGames: try games(), players: priced)))
        await vm.loadSlate(force: true)
        #expect(vm.error == nil)
        #expect(vm.players == priced) // Includes depth, injury and participation flags.
        let loaded = Dictionary(uniqueKeysWithValues: vm.activePlayers.map { ($0.id, $0.salary) })
        for player in official.players {
            #expect(loaded["nfl-\(player.playerId)"] == player.salary)
        }
        for (position, floor) in [("DST", 2000), ("TE", 2500), ("WR", 3000), ("RB", 4000), ("QB", 4000)] {
            #expect(vm.activePlayers.filter { $0.position == position }.map(\.salary).min() == floor)
        }
        let defense = try #require(vm.activePlayers.first { $0.position == "DST" && $0.salary == 2000 })
        let tightEnd = try #require(vm.activePlayers.first { $0.position == "TE" && $0.salary == 2500 })
        vm.selectedPlayerIDs = [defense.id, tightEnd.id]
        #expect(vm.selectedSalary == 4500)
        #expect(vm.salaryRemaining == 45500)
    }

    @Test func upcomingMainCanBePublishedInTodaysMaster() async throws {
        let slate = try #require(await RotoGrindersSalaryProvider.shared.fetchNFLMainClassicSlate(
            games: games(), date: date("2026-09-13T17:00:00Z"), listingDate: date("2026-09-10T20:00:00Z"),
            session: session(missingFutureMaster: true)))
        #expect(slate.id == "151307")
        #expect(NFLClassicFixtureProtocol.requested.contains { $0.contains("/2026/09/13/") })
        #expect(NFLClassicFixtureProtocol.requested.contains { $0.contains("/2026/09/10/") })
    }

    @Test func missingClassicPricesDoNotFallBackToAnotherFormat() async throws {
        let slate = await RotoGrindersSalaryProvider.shared.fetchNFLMainClassicSlate(
            games: try games(), date: date("2026-09-13T17:00:00Z"), listingDate: date("2026-09-13T17:00:00Z"),
            session: try session(missingDetail: true))
        #expect(slate == nil)
        #expect(NFLClassicPricing.pricedPlayers([player("Easton Stick")], salaries: [:]).isEmpty)
        #expect(NFLClassicFixtureProtocol.requested.allSatisfy { $0.hasSuffix("nfl-master.json") || $0.hasSuffix("/07/151307.json") })
    }

    @Test func wrongDateOrPartialGameSetCannotMatchMain() throws {
        let games = try games()
        let exact = games.map { (away: $0.awayTeam, home: $0.homeTeam, start: Optional($0.startTime)) }
        #expect(NFLClassicPricing.matches(exact, games: games))
        #expect(!NFLClassicPricing.matches(Array(exact.dropLast()), games: games))
        #expect(!NFLClassicPricing.matches(exact + [exact[0]], games: games))
        let nextWeek = exact.map { (away: $0.away, home: $0.home, start: $0.start?.addingTimeInterval(7 * 86400)) }
        #expect(!NFLClassicPricing.matches(nextWeek, games: games))
    }

    @Test func primetimeAndCarryOverStayOutOfSundayMain() throws {
        let main = try games()
        let night = DFSSlateGame(id: "night", awayTeam: "DAL", homeTeam: "NYG", startTime: date("2026-09-14T00:20:00Z"))
        let carry = DFSSlateGame(id: "carry", awayTeam: "SF", homeTeam: "LAR", startTime: date("2026-09-11T00:35:00Z"))
        #expect(NFLClassicPricing.mainGames(in: main + [night, carry], excluding: [carry.id]).map(\.id) == main.map(\.id))
    }

    @Test func unlistedPlayersCannotReceiveEstimatesOrSomeoneElsesSalary() {
        let players = [player("John Wilson"), player("Joe Wilson"), player("Unknown Backup")]
        let prices = ["joe wilson": 7200]
        #expect(NFLClassicPricing.pricedPlayers(players, salaries: prices).map(\.name) == ["Joe Wilson"])
        #expect(NFLClassicPricing.pricedPlayers(players, salaries: prices).map(\.salary) == [7200])
    }

    @Test func teamDefensesAndNameSuffixesKeepExactDKPrices() {
        let players = [player("Detroit Lions", position: "DST"), player("Marvin Harrison Jr.", position: "WR")]
        #expect(NFLClassicPricing.pricedPlayers(players, salaries: ["lions": 3200, "marvin harrison": 5600]).map(\.salary) == [3200, 5600])
        #expect(NFLClassicPricing.pricedPlayers([players[1]], salaries: ["marvin harrison": 5600, "marvin harrison jr": 6100]).isEmpty)
    }
}

private struct NFLPriceSlateFixture: DFSSlateProvider {
    let slate: DFSSlate
    func fetchSlate() async throws -> DFSSlate { slate }
}

private final class NFLClassicFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var master = Data()
    nonisolated(unsafe) static var detail = Data()
    nonisolated(unsafe) static var missingFutureMaster = false
    nonisolated(unsafe) static var missingDetail = false
    nonisolated(unsafe) static var requested: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.requested.append(url.absoluteString)
        let isMaster = url.path.hasSuffix("nfl-master.json")
        // The lookup can walk back two day files before trying listingDate.
        // In this scenario only Sep 10 exists; Sep 11–13 must all be absent.
        let found = isMaster ? !(Self.missingFutureMaster && !url.path.contains("/09/10/"))
            : (!Self.missingDetail && url.path.hasSuffix("/07/151307.json"))
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: found ? 200 : 404, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: found ? (isMaster ? Self.master : Self.detail) : Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
