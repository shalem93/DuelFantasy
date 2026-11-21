import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct CFBKickerScoringTests {
    private let athleteID = "5103116"
    private let eventID = "401856863"

    private func fixture() throws -> [String: Any] {
        let url = try #require(Bundle(for: CFBKickerFixtureProtocol.self).url(forResource: "cfb-harrington-kicking-2026", withExtension: "json"))
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }
    private func session(log: [String: Any], summaries: [String: Any], live: Bool = false) throws -> URLSession {
        CFBKickerFixtureProtocol.log = try JSONSerialization.data(withJSONObject: log)
        CFBKickerFixtureProtocol.summaries = try summaries.mapValues { try JSONSerialization.data(withJSONObject: $0) }
        CFBKickerFixtureProtocol.events = try JSONSerialization.data(withJSONObject: ["events": ["items": live ? [["event": ["$ref": "https://sports.core.api.espn.com/events/\(eventID)"]]] : []]])
        CFBKickerFixtureProtocol.resetRequests()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CFBKickerFixtureProtocol.self]
        return URLSession(configuration: config)
    }
    private func logs(_ fixture: [String: Any], summaries: [String: Any]? = nil, live: Bool = false) async throws -> [DFSPlayerGameLog] {
        let session = try session(log: fixture["gamelog"] as! [String: Any], summaries: summaries ?? fixture["summaries"] as! [String: Any], live: live)
        return try await ESPNPlayerGameLogProvider(session: session).fetchGameLog(
            playerID: "cfb-\(athleteID)", position: "K", season: Calendar.current.component(.year, from: Date()), includeLive: live)
    }
    private func snapshot(_ summary: [String: Any]) async throws -> DFSScoreSnapshot {
        let session = try session(log: [:], summaries: [eventID: summary])
        return try await ESPNNCAAFBDFSLiveScoringProvider(session: session).fetchScoreSnapshot(
            for: [.init(id: eventID, awayTeam: "TTU", homeTeam: "OKST", startTime: .distantPast)])
    }
    private func setLive(_ summary: inout [String: Any]) {
        var header = summary["header"] as! [String: Any]
        var competitions = header["competitions"] as! [[String: Any]]
        competitions[0]["status"] = ["period": 4, "displayClock": "1:00", "type": ["state": "in", "shortDetail": "Q4 1:00"]]
        header["competitions"] = competitions; summary["header"] = header
    }

    @Test func picturedSeasonCountsAllFieldGoalsAndTheirActualDistances() async throws {
        let rows = try await logs(fixture())
        let expected: [String: Double] = ["401856863": 12, "401856856": 10, "401856842": 11,
                                        "401856840": 14, "401856828": 18, "401856821": 14,
                                        "401856805": 7, "401856811": 4, "401856783": 5, "401856770": 16]
        #expect(rows.count == 10)
        for row in rows { #expect(row.fantasyPoints == expected[row.id], "event \(row.id)") }
        #expect(abs(rows.reduce(0) { $0 + $1.fantasyPoints } / 10 - 11.1) < 0.001)
        let latest = try #require(rows.first)
        #expect(latest.id == eventID && latest.fantasyPoints == 12)
        #expect(latest.extraStats?["FGM"] == 1 && latest.extraStats?["XPM"] == 7)
        #expect(latest.extraStats?["FG50"] == 1 && latest.fgm == 54)
        let requests = CFBKickerFixtureProtocol.requests()
        #expect(requests.filter { $0.contains("/summary") }.count == 7) // zero-FG games need no enrichment
    }

    @Test func missingOrWrongEventSummariesKeepBaseFieldGoalPoints() async throws {
        let fixture = try fixture()
        let base: [String: Double] = ["401856863": 10, "401856856": 9, "401856842": 10,
                                    "401856840": 12, "401856828": 17, "401856821": 11,
                                    "401856805": 7, "401856811": 4, "401856783": 5, "401856770": 15]
        for summaries in [[String: Any](), [eventID: (fixture["summaries"] as! [String: Any])["401856856"]!]] {
            let rows = try await logs(fixture, summaries: summaries)
            for row in rows { #expect(row.fantasyPoints == base[row.id]) }
        }
    }

    @Test func coherentGamelogDistanceBucketsNeedNoSummary() async throws {
        var f = try fixture(); var log = f["gamelog"] as! [String: Any]
        let names = log["names"] as! [String]
        var types = log["seasonTypes"] as! [[String: Any]]
        for t in types.indices {
            var categories = types[t]["categories"] as! [[String: Any]]
            for c in categories.indices {
                var events = categories[c]["events"] as! [[String: Any]]
                for i in events.indices {
                    var values = events[i]["stats"] as! [String]
                    let made = values[names.firstIndex(of: "fieldGoalsMade-fieldGoalAttempts")!].split(separator: "-")[0]
                    values[names.firstIndex(of: "fieldGoalsMade30_39-fieldGoalAttempts30_39")!] = "\(made)-\(made)"
                    events[i]["stats"] = values
                }
                categories[c]["events"] = events
            }
            types[t]["categories"] = categories
        }
        log["seasonTypes"] = types; f["gamelog"] = log
        let rows = try await logs(f, summaries: [:])
        #expect(rows.first?.fantasyPoints == 10)
        #expect(!CFBKickerFixtureProtocol.requests().contains { $0.contains("/summary") })
    }

    @Test func liveAndFinalSnapshotsAndPlayerDetailAgreeOnKickerPoints() async throws {
        var f = try fixture(); var summary = (f["summaries"] as! [String: Any])[eventID] as! [String: Any]
        let final = try await snapshot(summary)
        let stats = try #require(final.playerLiveStats["cfb-\(athleteID)"])
        #expect(final.playerFantasyPoints["cfb-\(athleteID)"] == 12 && stats.fantasyPoints == 12)
        #expect(stats.gameFinal && final.allGamesFinal)
        #expect(stats.extraStats?["FG50"] == 1 && stats.extraStats?["FGM"] == 1)
        #expect(stats.team == "TTU" && stats.gameID == eventID)
        #expect(DFSStatChipBuilder.football(stats).contains { $0.label == "FG" && $0.value == "1/1" })
        setLive(&summary)
        let live = try await snapshot(summary)
        #expect(live.playerFantasyPoints["cfb-\(athleteID)"] == 12 && !live.allGamesFinal)
        var emptyLog = f["gamelog"] as! [String: Any]; emptyLog["seasonTypes"] = []; f["gamelog"] = emptyLog
        let rows = try await logs(f, summaries: [eventID: summary], live: true)
        let row = try #require(rows.first)
        #expect(rows.count == 1 && row.fantasyPoints == 12)
        #expect(row.extraStats?["_LIVE"] == 1 && row.extraStats?["K"] == 1)
        #expect(row.points == 1 && row.rebounds == 1 && row.assists == 7 && row.fgm == 54)
    }

    @Test func partialDuplicateWrongTeamAndMissedScoringPlaysCannotInflateScores() async throws {
        let summary = (try fixture()["summaries"] as! [String: Any])[eventID] as! [String: Any]
        let plays = summary["scoringPlays"] as! [[String: Any]]
        let index = try #require(plays.firstIndex { ($0["text"] as? String)?.hasPrefix("Stone Harrington ") == true })
        var duplicate = summary; var repeated = plays; repeated.append(plays[index]); duplicate["scoringPlays"] = repeated
        #expect(try await snapshot(duplicate).playerFantasyPoints["cfb-\(athleteID)"] == 12)
        for mode in ["missing", "wrongTeam", "wrongKicker", "missed", "conflictingDuplicate"] {
            var changed = summary; var p = plays
            switch mode {
            case "missing": p.remove(at: index)
            case "wrongTeam": p[index]["team"] = ["abbreviation": "OKST"]
            case "wrongKicker": p[index]["text"] = "Sam Keltner 54 Yd Field Goal"
            case "missed": p[index]["type"] = ["id": "60", "text": "Field Goal Missed"]
            default: var conflict = p[index]; conflict["text"] = "Stone Harrington 45 Yd Field Goal"; p.append(conflict)
            }
            changed["scoringPlays"] = p
            #expect(try await snapshot(changed).playerFantasyPoints["cfb-\(athleteID)"] == 10, "\(mode)")
        }
    }

    @Test func fieldGoalDistanceBoundariesAndMissesHaveTheCorrectValue() throws {
        let summary = (try fixture()["summaries"] as! [String: Any])[eventID] as! [String: Any]
        let plays = (0..<3).map { i in ["id": "kick-\(i)", "text": "Stone Harrington \([39,40,50][i]) Yd Field Goal", "team": ["abbreviation": "TTU"], "type": ["id": "59"]] as [String: Any] }
        var modified = summary; modified["scoringPlays"] = plays
        let distances = DFSFootballKicking.distances(payload: modified, name: "Stone Harrington", team: "TTU", made: 3)
        #expect(distances?.bonus == 3 && distances?.mid == 1 && distances?.long == 1)
        let line = DFSFootballKicking.Line(name: "Stone Harrington", team: "TTU", made: 3, attempted: 5, extraPoints: 1, extraPointAttempts: 2, longest: 50)
        #expect(line.gameLog(id: eventID, date: "11/14", sortDate: .distantPast, opponent: "@ OKST", distances: distances).fantasyPoints == 13)
    }
}

private final class CFBKickerFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var log = Data()
    nonisolated(unsafe) static var events = Data()
    nonisolated(unsafe) static var summaries: [String: Data] = [:]
    private static let lock = NSLock()
    nonisolated(unsafe) private static var urls: [String] = []
    static func resetRequests() { lock.withLock { urls = [] } }
    static func requests() -> [String] { lock.withLock { urls } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.lock.withLock { Self.urls.append(url.absoluteString) }
        let data: Data?
        if url.path.hasSuffix("/gamelog") { data = Self.log }
        else if url.path.hasSuffix("/eventlog") { data = Self.events }
        else if url.path.hasSuffix("/summary") {
            let event = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "event" }?.value ?? ""
            data = Self.summaries[event]
        } else { data = nil }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: data == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data ?? Data("{}".utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
