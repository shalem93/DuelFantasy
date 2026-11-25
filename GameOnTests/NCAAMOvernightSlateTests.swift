import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct NCAAMOvernightSlateTests {
    private let day = DFSSlateDateScope.parseInstant("2026-11-24T17:00:00Z")!
    private let texas = "401915942", gonzaga = "401909800", baylor = "401906762"
    private let evening: Set<String> = ["401916319", "401915942", "401921711", "401906762", "401915943", "401921712", "401909800"]
    private func fixture() throws -> [String: Any] {
        let url = try #require(Bundle(for: NCAAMOvernightProtocol.self).url(forResource: "ncaam-nov24-published", withExtension: "json"))
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }
    private func session(_ response: [String: Any]) throws -> URLSession {
        NCAAMOvernightProtocol.responses = try response.mapValues { try JSONSerialization.data(withJSONObject: $0) }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [NCAAMOvernightProtocol.self]
        return URLSession(configuration: config)
    }
    private func slate(_ response: [String: Any], date: Date? = nil) async throws -> DFSSlate {
        try await DFSDateScopedSlateProvider(provider: ESPNNCAAMDFSSlateProvider(session: session(response)), date: date ?? day).fetchSlate()
    }

    @Test func actualNovember24BoardsRestoreTheWholeEveningAndBothReportedSingleGames() async throws {
        let data = try fixture(), loaded = try await slate(data)
        #expect(loaded.includedGames.count == 15) // Old calendar-day filter kept only 9.
        let night = try #require(loaded.tournaments.first { !$0.isSingleGame && Set($0.windowGameIDs ?? []) == evening })
        #expect(night.slateLabel == "Night Only Slate")
        #expect(loaded.tournaments.first { $0.id == "ncaam-20261124-2000" }?.windowGameIDs?.count == 8)
        for id in [texas, gonzaga] {
            let contest = try #require(loaded.tournaments.first { $0.gameID == id && $0.entryCount == 2000 })
            #expect(contest.id.hasPrefix("ncaam-20261124-") && contest.isSingleGame)
            let players = try #require(loaded.singleGamePlayers[id])
            #expect(players.count >= 12 && players.allSatisfy { $0.gameID == id && $0.id.hasPrefix("ncaam-") && $0.salary > 0 })
            #expect(Set(players.map(\.team)).count == 2)
        }
        #expect(Set(loaded.singleGamePlayers[texas]!.map(\.team)) == ["TTU", "LOU"])
        #expect(Set(loaded.singleGamePlayers[gonzaga]!.map(\.team)) == ["GONZ", "KSU"])
        #expect(loaded.realShowdownGameIDs == [baylor, "401915941"])
        // Baylor retains its separately posted UTIL salaries rather than the
        // classic-derived curve used by Texas Tech and Gonzaga.
        let rows = data["157027.json"] as! [[String: Any]]
        let first = rows[0], person = first["player"] as! [String: Any]
        let name = "\(person["first_name"]!) \(person["last_name"]!)"
        let player = try #require(loaded.singleGamePlayers[baylor]?.first { ESPNNCAAMDFSSlateProvider.nameKey($0.name) == ESPNNCAAMDFSSlateProvider.nameKey(name) })
        let salaries = (first["schedule"] as! [String: Any])["salaries"] as! [[String: Any]]
        #expect(player.salary == salaries.compactMap { $0["salary"] as? Int }.min())
    }

    @Test func aMissingEveningEventStillBlocksTheIncompleteClassicRatherThanShrinkingIt() async throws {
        var data = try fixture(); var board = data["scoreboard"] as! [String: Any]
        board["events"] = (board["events"] as! [[String: Any]]).filter { $0["id"] as? String != gonzaga }
        data["scoreboard"] = board
        let loaded = try await slate(data)
        #expect(loaded.includedGames.count == 9)
        #expect(!loaded.tournaments.contains { Set($0.windowGameIDs ?? []) == evening.subtracting([gonzaga]) })
        #expect(loaded.tournaments.contains { $0.gameID == baylor && $0.isSingleGame })
    }

    @Test func overnightGamesStayOnThePriorContestDayUntilFourAMEastern() throws {
        let parse = DFSSlateDateScope.parseInstant
        #expect(ESPNNCAAMDFSSlateProvider.contestDayKey(parse("2026-11-25T08:59:59Z")!) == "20261124")
        #expect(ESPNNCAAMDFSSlateProvider.contestDayKey(parse("2026-11-25T09:00:00Z")!) == "20261125")
        let late = ESPNNCAAMDFSSlateProvider.Event(id: gonzaga, date: parse("2026-11-25T05:30:00Z")!, state: "pre",
            away: .init(id: "2250", abbreviation: "GONZ", nickname: "Bulldogs"), home: .init(id: "2306", abbreviation: "KSU", nickname: "Wildcats"))
        #expect(ESPNNCAAMDFSSlateProvider.slateDay([late], now: parse("2026-11-25T05:01:00Z")!) == "20261124")
        #expect(ESPNNCAAMDFSSlateProvider.etDayKey(late.date) == "20261125") // Schedule requests still read calendar days.
    }

    @Test func upcomingDiscoveryDoesNotMislabelTonightsGonzagaGameAsTomorrow() async throws {
        let response = try fixture(), now = DFSSlateDateScope.parseInstant("2026-11-24T17:00:00Z")!
        let boards = await RotoGrindersSalaryProvider.shared.fetchUpcomingSlates(sport: "NCAAM", now: now, session: try session(response))
        #expect(boards.isEmpty) // The actual master has only Nov 24 contest-day boards.
    }

    @Test func theSameOvernightBoardsValidateWhenPublishedForAFutureContestDay() async throws {
        // Shift this captured slate by one day to exercise the actual future
        // discovery/provider/catalog path. Keep the real 25-minute Michigan
        // tournament delay and the neutral-site team orientation differences.
        var response = try fixture()
        let local = DateFormatter(); local.locale = Locale(identifier: "en_US_POSIX"); local.timeZone = DFSSlateDateScope.calendar.timeZone; local.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let utc = DateFormatter(); utc.locale = Locale(identifier: "en_US_POSIX"); utc.timeZone = TimeZone(secondsFromGMT: 0); utc.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var master = (response["cbb-master.json"] as! [String: Any])["draftkings"] as! [String: [String: Any]]
        for id in Array(master.keys) {
            master[id]!["start"] = local.string(from: local.date(from: master[id]!["start"] as! String)!.addingTimeInterval(86400))
            var games = master[id]!["games"] as! [[String: Any]]
            for i in games.indices { games[i]["date"] = utc.string(from: utc.date(from: games[i]["date"] as! String)!.addingTimeInterval(86400)) }
            master[id]!["games"] = games
            var rows = response[id + ".json"] as! [[String: Any]]
            for i in rows.indices {
                var game = rows[i]["schedule"] as! [String: Any]
                game["date"] = utc.string(from: utc.date(from: game["date"] as! String)!.addingTimeInterval(86400)); rows[i]["schedule"] = game
            }
            response[id + ".json"] = rows
        }
        response["cbb-master.json"] = ["draftkings": master]
        var board = response["scoreboard"] as! [String: Any], events = board["events"] as! [[String: Any]]
        let iso = ISO8601DateFormatter()
        for i in events.indices {
            events[i]["date"] = iso.string(from: DFSSlateDateScope.parseInstant(events[i]["date"] as! String)!.addingTimeInterval(86400))
            events[i]["status"] = ["type": ["state": "pre"]]
            var comps = events[i]["competitions"] as! [[String: Any]]; comps[0]["status"] = ["type": ["state": "pre"]]; events[i]["competitions"] = comps
        }
        board["events"] = events; response["scoreboard"] = board
        let session = try session(response)
        let posted = await RotoGrindersSalaryProvider.shared.fetchUpcomingSlates(sport: "NCAAM", now: day, session: session)
        #expect(posted.count == 4 && posted.allSatisfy { DFSSlateDateScope.key($0.day) == "20261125" })
        let catalog = DFSUpcomingCatalog { _ in posted }
        await catalog.refresh(sport: "NCAAM", now: day) { date in try await DFSDateScopedSlateProvider(provider: ESPNNCAAMDFSSlateProvider(session: session), date: date).fetchSlate() }
        let future = try #require(catalog.slate(sport: "NCAAM", day: DFSSlateDateScope.day(day.addingTimeInterval(86400)), now: day))
        #expect(future.includedGames.count == 15)
        #expect(future.tournaments.contains { $0.gameID == texas } && future.tournaments.contains { $0.gameID == gonzaga })
        #expect(Set(catalog.slates["NCAAM"]!.map(\.id)) == Set(posted.map(\.id)))
    }
}

private final class NCAAMOvernightProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responses: [String: Data] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let key: String
        if let range = url.path.range(of: "teams/") { key = String(url.path[range.lowerBound...]) }
        else if url.path.hasSuffix("scoreboard") { key = "scoreboard" }
        else { key = url.lastPathComponent }
        guard let data = Self.responses[key] else { client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
