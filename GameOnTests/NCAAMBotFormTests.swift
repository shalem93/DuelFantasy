import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized) struct NCAAMBotFormTests {
    private let tip = DFSSlateDateScope.parseInstant("2026-11-08T00:30:00Z")!
    private var game: DFSSlateGame { .init(id: "401909513", awayTeam: "MD", homeTeam: "GTWN", startTime: tip) }
    private var values: [DFSPlayer] {
        [("5142725", "Kaden House", 4800), ("5315585", "Tomislav Buljan", 2000)].map { id, name, salary in
            var p = DFSPlayer(id: "ncaam-\(id)", name: name, team: "MD", position: "G/F", salary: salary,
                              projectedPoints: Double(salary) / 50000 * 72, gameID: game.id)
            p.isConfirmedActive = true
            return p
        }
    }
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle(for: NCAAMFormFixtureProtocol.self).url(forResource: "ncaam-\(name)-pregame-form-2027", withExtension: "json"))
        return try Data(contentsOf: url)
    }
    private func provider(_ routes: [String: Data]? = nil) throws -> NCAAMBotFormProvider {
        NCAAMFormFixtureProtocol.install(try routes ?? ["5142725": fixture("house"), "5315585": fixture("buljan")])
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [NCAAMFormFixtureProtocol.self]
        return NCAAMBotFormProvider(session: URLSession(configuration: config))
    }
    private func forms() async throws -> [String: NCAAMBotForm] {
        await (try provider()).forms(players: values, games: [game], now: tip.addingTimeInterval(86400))
    }

    @Test func reportedValuesUseOnlyTheOpenerEvenWhenFetchedAfterGeorgetownFinished() async throws {
        let forms = try await forms()
        let house = try #require(forms[values[0].id]); let buljan = try #require(forms[values[1].id])
        #expect(house.production.games == 1 && house.production.average == 23.75 && house.production.minutes == 18)
        #expect(buljan.production.games == 1 && buljan.production.average == 22.25 && buljan.production.minutes == 20)
        #expect(house.asOf < tip && buljan.asOf < tip)
        #expect(house.production.isRotation && buljan.production.isRotation)
        #expect(NCAAMFormFixtureProtocol.requests.filter { $0.contains("/gamelog") }.allSatisfy { $0.contains("season=2027") })
    }

    @Test func exactTargetEventIsExcludedEvenIfItsMetadataClaimsAnEarlierDate() async throws {
        var payload = try #require(JSONSerialization.jsonObject(with: fixture("house")) as? [String: Any])
        var events = payload["events"] as! [String: [String: Any]]
        events[game.id]?["gameDate"] = "2026-11-04T00:30:00Z"; payload["events"] = events
        let source = try provider(["5142725": JSONSerialization.data(withJSONObject: payload)])
        let result = await source.forms(players: [values[0]], games: [game])
        #expect(result[values[0].id]?.production.average == 23.75 && result[values[0].id]?.production.games == 1)
    }

    @Test func samplesAreBlendedWithoutChangingSalariesAveragesOrAvailability() async throws {
        let source = values; let forms = try await forms()
        let result = NCAAMBotForm.applying(to: source, baseline: source, forms: forms, games: [game], signals: [:])
        #expect(result[0].projectedPoints > 18 && result[0].projectedPoints < 23.75)
        #expect(result[1].projectedPoints > 16 && result[1].projectedPoints < 22.25)
        #expect(result.map(\.salary) == source.map(\.salary))
        #expect(values == source)
        var out = source[0]; out.injuryStatus = "O"
        #expect(NCAAMBotForm.applying(to: [out], baseline: source, forms: forms, games: [game], signals: [:])[0] == out)
        let signal = DFSPregameSignal(projection: 0, out: true, starter: false, battingOrder: nil,
            observedAt: tip.addingTimeInterval(-60), gameID: game.id, sources: ["fixture"])
        #expect(NCAAMBotForm.applying(to: source, baseline: source, forms: forms, games: [game], signals: [out.id: signal])[0] == source[0])
    }

    @Test func wrongEventSeasonAndPostLockProofCannotInfluencePicks() async throws {
        let p = values[0]; let form = try #require(try await forms()[p.id])
        for invalid in [NCAAMBotForm(gameID: "other", season: 2027, asOf: form.asOf, production: form.production),
                        .init(gameID: game.id, season: 2026, asOf: form.asOf, production: form.production),
                        .init(gameID: game.id, season: 2027, asOf: tip, production: form.production)] {
            #expect(NCAAMBotForm.applying(to: [p], baseline: [p], forms: [p.id: invalid], games: [game], signals: [:]) == [p])
        }
    }

    @Test func seasonFallbackAndMissingFeedsKeepTheOriginalEstimate() async throws {
        var json = try #require(JSONSerialization.jsonObject(with: fixture("house")) as? [String: Any])
        var filters = json["filters"] as! [[String: Any]]
        for i in filters.indices where filters[i]["name"] as? String == "season" { filters[i]["value"] = "2026" }
        json["filters"] = filters
        let source = try provider(["5142725": JSONSerialization.data(withJSONObject: json)])
        #expect(await source.forms(players: values, games: [game]).isEmpty)
    }

    @Test func requestCacheIsSharedButNeverCarriesProductionIntoAnEarlierGame() async throws {
        let source = try provider()
        async let a = source.forms(players: values, games: [game]); async let b = source.forms(players: values, games: [game])
        let pair = await (a, b)
        #expect(pair.0.count == 2 && pair.1.count == 2)
        #expect(NCAAMFormFixtureProtocol.requests.filter { $0.contains("/gamelog") }.count == 2)
        let earlier = DFSSlateGame(id: "401916296", awayTeam: "MD", homeTeam: "BUCK", startTime: DFSSlateDateScope.parseInstant("2026-11-03T00:00:00Z")!)
        let earlierPlayers = values.map { DFSPlayer(id: $0.id, name: $0.name, team: $0.team, position: $0.position, salary: $0.salary,
            projectedPoints: $0.projectedPoints, gameID: earlier.id) }
        #expect(await source.forms(players: earlierPlayers, games: [earlier]).isEmpty)
    }

    @Test func aFullFieldDiscoversCheapRotationValuesAndKeepsLegalDiverseLineups() async throws {
        let forms = try await forms()
        // Price/projection controls, not tonight's results. Both pictured
        // values start below the old 10-FPTS NBA eligibility floor.
        let controls = (0..<14).map { i in
            var p = DFSPlayer(id: "control-\(i)", name: "Control \(i)", team: i % 2 == 0 ? "MD" : "GTWN", position: "G/F",
                salary: 7200 + i * 400, projectedPoints: 18 + Double(i) * 1.3, gameID: game.id)
            p.isConfirmedActive = true; return p
        }
        let pool = controls + values
        let prices = Dictionary(uniqueKeysWithValues: pool.map { ($0.id, $0.salary) })
        let gen = DFSBotGenerator(sport: "NCAAM", activeTournamentID: "form-test", poolRevision: 1, slateGames: [game],
            startedGameIDs: [], poolsCache: DFSBotGenPoolsCache(), ncaamSeasonForms: forms)
        let field = await Task.detached { (0..<1999).map { _ in gen.generateBotLineup(from: pool, salaryCap: 50000, lineupSize: 6, isSingleGame: true) } }.value
        for lineup in field {
            #expect(DFSLineupBudget.isValid(playerIDs: lineup, salaries: prices, salaryCap: 50000, lineupSize: 6, isSingleGame: true))
        }
        for player in values {
            let count = field.filter { $0.contains(player.id) }.count
            print("[NCAAM-FORM] \(player.name): \(count)/1999")
            #expect(count > 50 && count < 1900)
        }
        #expect(Set(field.map { $0.joined(separator: ",") }).count > 300)
    }

    @Test func generationPipelineLoadsSeasonEvidenceBeforeTakingItsWorkerSnapshot() async throws {
        for captain in [true, false] {
            let vm = DFSViewModel(sport: "NCAAM"); vm.slateGames = [game]
            _ = await vm.generateBotLineupsOffMain(count: 1, from: values, salaryCap: 50000, lineupSize: captain ? 6 : 8,
                                                   isSingleGame: captain, collegeFormProvider: try provider())
            #expect(vm.makeBotGenerator().ncaamSeasonForms.count == 2)
            #expect(vm.players.isEmpty && vm.livePlayerPoints.isEmpty && vm.averagePlayerPoints.isEmpty)
        }
    }
}

private final class NCAAMFormFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var routes: [String: Data] = [:]
    nonisolated(unsafe) private static var seen: [String] = []
    static func install(_ values: [String: Data]) { lock.lock(); defer { lock.unlock() }; routes = values; seen = [] }
    static var requests: [String] { lock.lock(); defer { lock.unlock() }; return seen }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!; let id = url.pathComponents.dropLast().last ?? ""
        Self.lock.lock(); Self.seen.append(url.absoluteString); let data = Self.routes[id]; Self.lock.unlock()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: data == nil ? 503 : 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data ?? Data()); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
