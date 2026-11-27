import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized) struct NCAAMRotationTests {
    private let tip = DFSSlateDateScope.parseInstant("2026-11-27T04:57:00Z")!
    private var game: DFSSlateGame { .init(id: "401920531", awayTeam: "TTU", homeTeam: "ORE", startTime: tip) }
    private var riley: DFSPlayer { .init(id: "ncaam-5037875", name: "Tyrone Riley IV", team: "ORE", position: "G", salary: 9000, projectedPoints: 36, gameID: game.id) }
    private func fixture() throws -> [String: Any] {
        let url = try #require(Bundle(for: RotationFixtureProtocol.self).url(forResource: "ncaam-riley-rotation-2027", withExtension: "json"))
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }
    private func provider(_ f: [String: Any]) throws -> NCAAMBotFormProvider {
        RotationFixtureProtocol.data = try f.mapValues { try JSONSerialization.data(withJSONObject: $0) }
        let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [RotationFixtureProtocol.self]
        return NCAAMBotFormProvider(session: URLSession(configuration: c))
    }
    private func forms() async throws -> [String: NCAAMBotForm] {
        await (try provider(fixture())).forms(players: [riley], games: [game], now: tip.addingTimeInterval(-60))
    }

    @Test func rileyOpenerCannotOutweighFiveSubsequentTeamGamesWithoutAnAppearance() async throws {
        let form = try #require(try await forms()[riley.id])
        #expect(form.production.games == 1 && form.production.average == 36 && form.production.minutes == 33)
        #expect(form.recentTeamGames == ["401915943", "401930884", "401926073"])
        #expect(form.missedRecentGames == 3)
        #expect(form.production.playedEvents.keys.sorted() == ["401922029"])
        #expect(NCAAMBotForm.eligible([riley], forms: [riley.id: form], games: [game], signals: [:], now: tip.addingTimeInterval(-1)).isEmpty)
    }

    @Test func confirmedPregameReturnCanRestoreEligibilityButInjuryAndPostTipSignalsCannot() async throws {
        let form = try #require(try await forms()[riley.id])
        func signal(_ date: Date) -> DFSPregameSignal { .init(projection: 24, out: false, starter: true, battingOrder: nil, observedAt: date, gameID: game.id, sources: ["confirmed-lineup"]) }
        let now = tip.addingTimeInterval(-1)
        #expect(NCAAMBotForm.eligible([riley], forms: [riley.id: form], games: [game], signals: [riley.id: signal(tip.addingTimeInterval(-60))], now: now).count == 1)
        #expect(NCAAMBotForm.eligible([riley], forms: [riley.id: form], games: [game], signals: [riley.id: signal(tip)], now: tip.addingTimeInterval(10)).isEmpty)
        var injured = riley; injured.injuryStatus = "O"
        #expect(NCAAMBotForm.eligible([injured], forms: [riley.id: form], games: [game], signals: [riley.id: signal(tip.addingTimeInterval(-60))], now: now).isEmpty)
        #expect(NCAAMBotForm.eligible([riley], forms: [:], games: [game], signals: [:]).count == 1) // A failed feed is not evidence of an absence.
    }

    @Test func emptyValidSeasonLogsExcludeNonParticipantsWhenTheTeamHasAlreadyPlayed() async throws {
        var f = try fixture(); var log = f["log"] as! [String: Any]
        log["seasonTypes"] = []; log["events"] = [String: Any](); f["log"] = log
        let found = await (try provider(f)).forms(players: [riley], games: [game], now: tip.addingTimeInterval(-60))
        #expect(found[riley.id]?.production.games == 0 && found[riley.id]?.missedRecentGames == 3)
        #expect(NCAAMBotForm.eligible([riley], forms: found, games: [game], signals: [:]).isEmpty)
    }

    @Test func bothClassicAndCaptainFieldsExcludeMultipleLongAbsencesIncludingFallbackPaths() async throws {
        let stale = try #require(try await forms()[riley.id])
        let other = DFSPlayer(id: "ncaam-absent", name: "Other long absence", team: "ORE", position: "F", salary: 8000, projectedPoints: 32, gameID: game.id)
        var healthy: [DFSPlayer] = []
        for i in 0..<20 {
            healthy.append(DFSPlayer(id: "healthy-\(i)", name: "Rotation \(i)", team: i % 2 == 0 ? "ORE" : "TTU",
                position: i % 2 == 0 ? "G" : "F", salary: 3500 + i * 200, projectedPoints: 16 + Double(i) / 2, gameID: game.id))
        }
        let pool: [DFSPlayer] = healthy + [riley, other]
        let prices: [String: Int] = Dictionary(pool.map { ($0.id, $0.salary) }, uniquingKeysWith: { a, _ in a })
        let gen = DFSBotGenerator(sport: "NCAAM", activeTournamentID: "rotation-field", poolRevision: 1, slateGames: [game], startedGameIDs: [], poolsCache: DFSBotGenPoolsCache(), ncaamSeasonForms: [riley.id: stale, other.id: stale])
        for captain in [true, false] {
            let slots = captain ? nil : NBARosterSlots.collegeClassic
            let field = await Task.detached { (0..<1000).map { _ in gen.generateBotLineup(from: pool, salaryCap: 50000, lineupSize: captain ? 6 : 8, rosterSlots: slots, isSingleGame: captain) } }.value
            for picks in field {
                #expect(!picks.contains(riley.id) && !picks.contains(other.id))
                #expect(DFSLineupBudget.isValid(playerIDs: picks, salaries: prices, salaryCap: 50000, lineupSize: captain ? 6 : 8, isSingleGame: captain))
            }
            #expect(Set(field.map { $0.joined(separator: ",") }).count > 50)
        }
    }
}
private final class RotationFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var data: [String: Data] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let p = request.url!.path
        let key = p.hasSuffix("summary") ? "summary" : p.contains("/2483/schedule") ? "ore" : p.contains("/2641/schedule") ? "ttu" : "log"
        let data = Self.data[key]!
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
