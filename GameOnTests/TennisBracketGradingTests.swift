import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized)
@MainActor
struct TennisBracketGradingTests {
    private func fixture(_ tour: String) throws -> (draw: [TennisBracketPlayer], pages: [[String: Any]]) {
        let url = try #require(Bundle(for: TennisGradingFixtureProtocol.self).url(forResource: "tennis-uso-2026-\(tour)", withExtension: "json"))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let draw = try JSONDecoder().decode([TennisBracketPlayer].self, from: JSONSerialization.data(withJSONObject: json["draw"]!))
        return (draw, json["pages"] as! [[String: Any]])
    }
    private var cutoff: Date { ISO8601DateFormatter().date(from: "2026-08-30T09:00:00Z")! }
    private func competitions(_ pages: [[String: Any]]) -> [[String: Any]] { pages.flatMap { $0["items"] as! [[String: Any]] } }
    private func resolve(_ tour: String) throws -> TennisBracketResultsSnapshot {
        let data = try fixture(tour)
        return TennisBracketResultResolver.resolve(competitions: competitions(data.pages), draw: data.draw,
                                                   drawType: tour == "atp" ? .atp : .wta, notBefore: cutoff)
    }

    @Test func alcarazAndJodarLossesResolveThroughCompleteMensDraw() throws {
        let snapshot = try resolve("atp")
        #expect(snapshot.results.count == 124)
        #expect(snapshot.results.filter { $0.key.hasPrefix("R1-") }.count == 64)
        #expect(snapshot.results["R1-9"] == "Bu Yunchaokete")
        #expect(snapshot.results["R3-16"] == "C. Alcaraz")
        #expect(snapshot.results["R4-8"] == "C. Alcaraz")
        #expect(snapshot.results["QF-4"] == "B. Shelton")
        #expect(snapshot.results["SF-2"] == nil)
        #expect(snapshot.results["F-1"] == nil)
        #expect(TennisBracketEngine.structurallyValidResults(snapshot.results) == snapshot.results)
        let original = try fixture("atp").draw
        let changes = zip(original, snapshot.drawPlayers).filter { $0.name != $1.name }
        #expect(changes.map { $0.0.drawPosition } == [18, 24, 87])
        #expect(changes.map { $0.1.name } == ["Bu Yunchaokete", "Arthur Gea", "Otto Virtanen"])
    }

    @Test func keysAndSwiatekLossesResolveDespiteAbbreviationsAndTypo() throws {
        let snapshot = try resolve("wta")
        #expect(snapshot.results.count == 126)
        #expect(snapshot.results.filter { $0.key.hasPrefix("R1-") }.count == 64)
        #expect(snapshot.results["R1-27"] == "X. Wang")
        #expect(snapshot.results["R1-50"] == "N. Podorska") // Preserve frozen pick spelling.
        #expect(snapshot.results["R1-55"] == "Q. Zheng")
        #expect(snapshot.results["R2-25"] == "I. Swiatek")
        #expect(snapshot.results["R3-13"] == "I. Swiatek")
        #expect(snapshot.results["R3-14"] == "Q. Zheng")
        #expect(snapshot.results["R4-7"] == "Q. Zheng")
        #expect(snapshot.results["QF-4"] == "E. Rybakina")
        #expect(snapshot.results["F-1"] == nil)
        let changes = zip(try fixture("wta").draw, snapshot.drawPlayers).filter { $0.name != $1.name }
        #expect(changes.map { $0.0.drawPosition } == [74])
        #expect(changes.map { $0.1.name } == ["Darja Semenistaja"])
    }

    @Test func reversedNamesAndAmbiguousWangsUseOpponentContext() throws {
        let provider = ESPNTennisResultsProvider()
        let atp = try fixture("atp").draw, wta = try fixture("wta").draw
        #expect(provider.findDrawPosition(name: "Wu Yibing", in: atp) == 123)
        #expect(provider.findDrawPosition(name: "Zheng Qinwen", in: wta) == 109)
        #expect(provider.findDrawPosition(name: "Nadia Podoroska", in: wta) == 99)
        #expect(provider.findDrawPositions(name: "Wang Xinyu", in: wta) == [54, 98])
        #expect(provider.findDrawPosition(name: "Wang Xinyu", in: wta) == nil)
        #expect(provider.findDrawPosition(name: "Michael Zheng", in: wta) == nil)
        #expect(provider.findDrawPosition(name: "Tomas Barrios Vera", in: atp) == 58)
        #expect(provider.findDrawPosition(name: "Mayar Sherif", in: wta) == 70)
        #expect(provider.findDrawPosition(name: "Maja Chwalinska", in: wta) == 9)
    }

    @Test func repairedDrawReloadKeepsEveryResultAndExistingPickSpelling() throws {
        for tour in ["atp", "wta"] {
            let snapshot = try resolve(tour)
            let replay = TennisBracketResultResolver.resolve(competitions: competitions(try fixture(tour).pages),
                draw: snapshot.drawPlayers, drawType: tour == "atp" ? .atp : .wta, notBefore: cutoff)
            #expect(replay.results == snapshot.results)
            #expect(replay.drawPlayers.map(\.name) == snapshot.drawPlayers.map(\.name))
            let provider = ESPNTennisResultsProvider()
            for (slot, winner) in replay.results where slot.hasPrefix("R1-") {
                let match = try #require(Int(slot.dropFirst(3)))
                #expect(provider.findDrawPositions(name: winner, in: replay.drawPlayers)
                    .contains { $0 == 2 * match - 1 || $0 == 2 * match })
            }
        }
    }

    @Test func firstRoundLoserCannotRemainAliveInFuturePicksOrMaxScore() throws {
        let results = ["R1-9": "Bu Yunchaokete"]
        let picks = ["R1-9": "R. Jodar", "R2-5": "R. Jodar", "R3-3": "R. Jodar", "R4-2": "R. Jodar", "QF-1": "R. Jodar", "SF-1": "R. Jodar", "F-1": "R. Jodar"]
        #expect(TennisBracketEngine.eliminatedPlayerNames(results: results, picks: picks).contains("r jodar"))
        #expect(TennisBracketEngine.maxPossibleScore(picks: picks, results: results) == 0)
        let entry = TennisBracketEntry(id: UUID(), tournamentID: "test", userID: "user", entryName: "Test", picks: picks, totalPoints: 0, rank: 0, isBot: false, isCurrentUser: true)
        #expect(TennisBracketEngine.computeLeaderboard(entries: [entry], results: results, currentUserID: "user")[0].maxPossiblePoints == 0)
        let alcaraz = ["R1-64": "C. Alcaraz", "R2-32": "C. Alcaraz", "R3-16": "C. Alcaraz", "R4-8": "C. Alcaraz", "QF-4": "C. Alcaraz", "SF-2": "C. Alcaraz", "F-1": "C. Alcaraz"]
        #expect(TennisBracketEngine.scoreBracket(picks: alcaraz, results: try resolve("atp").results).0 == 15)
        #expect(TennisBracketEngine.maxPossibleScore(picks: alcaraz, results: try resolve("atp").results) == 15)
    }

    @Test func qualifiersDoublesUndatedAndWrongRoundMatchesNeverGrade() throws {
        let data = try fixture("atp")
        let source = try #require(competitions(data.pages).first { ($0["id"] as? String) == "182780" })
        var qualifier = source
        qualifier["round"] = ["roundType": 11]
        var wrongRound = source
        wrongRound["round"] = ["roundType": 1]
        var undated = source
        undated.removeValue(forKey: "date")
        let noResults = TennisBracketResultResolver.resolve(competitions: [qualifier, wrongRound, undated], draw: data.draw, drawType: .atp, notBefore: cutoff)
        #expect(noResults.results.isEmpty)
        // Feed every tour's qualifying/doubles match: only the correct,
        // completed main singles can survive the production resolver.
        #expect(try resolve("atp").results["F-1"] == nil)
    }

    @Test func paginatedInlineResultsLoadWithoutHundredsOfDetailRequests() async throws {
        let data = try fixture("atp")
        TennisGradingFixtureProtocol.pages = try data.pages.map { try JSONSerialization.data(withJSONObject: $0) }
        TennisGradingFixtureProtocol.requests = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TennisGradingFixtureProtocol.self]
        let provider = ESPNTennisResultsProvider(session: URLSession(configuration: config))
        let snapshot = await provider.fetchMatchSnapshot(drawType: .atp, drawPlayers: data.draw, grandSlam: .usOpen, notBefore: cutoff)
        #expect(snapshot.results.count == 124)
        #expect(TennisGradingFixtureProtocol.requests.count == 18)
        #expect(TennisGradingFixtureProtocol.requests.filter { $0.contains("page=2") }.count == 1)
    }
}

private final class TennisGradingFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var pages: [Data] = []
    nonisolated(unsafe) static var requests: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.requests.append(url.absoluteString)
        let data: Data
        if url.path.contains("scoreboard") {
            data = Data(#"{"events":[{"id":"189-2026","name":"US Open"},{"id":"999-2026","name":"Other Open"}]}"#.utf8)
        } else { data = Self.pages[url.query?.contains("page=2") == true ? 1 : 0] }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
