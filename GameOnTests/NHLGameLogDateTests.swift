import Foundation
import Testing
import os
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct NHLGameLogDateTests {
    @Test(arguments: ["D", "G"])
    func newlyFinalGameShowsTheScheduledDate(position: String) async throws {
        let start = "2026-12-08T02:00Z"
        let gameDate = try #require(DFSSlateDateScope.parseInstant(start))
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        let games = try await gameLog(position: position, date: start)
        #expect(games.map(\.id) == ["200", "100"])
        #expect(games.map(\.date) == [formatter.string(from: gameDate), "12/6"])
        #expect(games.first?.opponent == "@ EDM")
        #expect(games.first?.sortDate == gameDate)
    }

    @Test func inProgressGameStillShowsLive() async throws {
        let games = try await gameLog(state: "in", date: "2026-12-07T12:00Z")
        #expect(games.first?.date == "LIVE")
    }

    @Test func olderBoxScoreRowDoesNotDisplaceTheLatestGame() async throws {
        let games = try await gameLog(date: "2026-12-05T12:00Z")
        #expect(games.map(\.date) == ["12/6", "12/5"])
    }

    @Test func missingBoxScoreDateKeepsTheStatLineWithAnEmptyDate() async throws {
        let games = try await gameLog(date: nil)
        #expect(games.map(\.date) == ["12/6", "—"])
        #expect(games.last?.rebounds == 1)
    }

    private func gameLog(position: String = "D", state: String = "post", date: String?) async throws -> [DFSPlayerGameLog] {
        var competition: [String: Any] = [
            "id": "200", "status": ["type": ["state": state]],
            "competitors": [
                ["homeAway": "home", "team": ["id": "6", "abbreviation": "EDM"], "score": "4"],
                ["homeAway": "away", "team": ["id": "25", "abbreviation": "ANA"], "score": "3"]
            ]
        ]
        competition["date"] = date
        let isGoalie = position == "G"
        let labels = isGoalie ? ["SV", "GA"] : ["G", "A", "S", "BS"]
        let box: [String: Any] = ["players": [[
            "team": ["id": "25"],
            "statistics": [["labels": labels, "athletes": [
                ["athlete": ["id": "42"], "stats": isGoalie ? ["30", "4"] : ["0", "1", "1", "3"]]
            ]]]
        ]]]
        let summary = try JSONSerialization.data(withJSONObject: ["header": ["competitions": [competition]], "boxscore": box])
        NHLDateFixtureProtocol.summary.withLock { $0 = summary }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NHLDateFixtureProtocol.self]
        let provider = ESPNPlayerGameLogProvider(session: URLSession(configuration: config))
        return try await provider.fetchGameLog(playerID: "nhl-42", position: position)
    }
}

private final class NHLDateFixtureProtocol: URLProtocol, @unchecked Sendable {
    static let summary = OSAllocatedUnfairLock(initialState: Data())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let data: Data
        switch url.lastPathComponent {
        case "gamelog":
            data = Data("""
            {"labels":["G","A"],"events":{"100":{"gameDate":"2026-12-06T12:00Z","opponent":{"abbreviation":"WPG"}}},
             "categories":[{"events":[{"eventId":"100","stats":["0","1"]}]}]}
            """.utf8)
        case "eventlog":
            data = Data(#"{"events":{"items":[{"event":{"$ref":"https://sports.core.api.espn.com/events/200"}}]}}"#.utf8)
        case "summary":
            data = Self.summary.withLock { $0 }
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
