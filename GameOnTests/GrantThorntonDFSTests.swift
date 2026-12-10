import Foundation
import Testing
import os
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct GrantThorntonDFSTests {
    @Test func golfOffersThePublishedFridayFieldAsUniqueTeams() async throws {
        let provider = ESPNPGADFSSlateProvider(session: try session())
        let lock = try #require(DFSSlateDateScope.parseInstant("2026-12-11T14:00Z"))
        let slate = try await DFSSlateDateScope.$selectedDate.withValue(lock) {
            try await provider.fetchSlate()
        }
        #expect(slate.includedGames.first?.id == GrantThorntonDFS.eventID)
        #expect(slate.includedGames.first?.startTime == lock)
        #expect(slate.tournaments.first?.lineupSize == 6)
        #expect(Set(slate.players.map(\.id)).count == 16)
        #expect(slate.players.first { $0.name == "Ruoning Yin / Akshay Bhatia" }?.salary == 8900)
        #expect(slate.players.first { $0.name == "Jennifer Kupcho / Chris Gotterup" }?.salary == 9600)
    }

    @Test func eventWindowSkipsThursdayOnlyRequestsAndKeepsTheWeekend() throws {
        let thursday = try #require(DFSSlateDateScope.parseInstant("2026-12-10T14:00Z"))
        let sunday = try #require(DFSSlateDateScope.parseInstant("2026-12-13T14:00Z"))
        #expect(GrantThorntonDFS.shouldLoad(requestedDay: nil, now: thursday))
        #expect(!GrantThorntonDFS.shouldLoad(requestedDay: thursday))
        #expect(GrantThorntonDFS.shouldLoad(requestedDay: sunday))
        let event = ESPNPGAEvent(id: "401909147", name: "PGA Tour Q-School presented by Korn Ferry", shortName: nil,
            date: "2026-12-10T05:00Z", endDate: nil, competitions: [],
            status: .init(type: .init(id: nil, name: nil, state: "pre", completed: false)), season: nil)
        #expect(GrantThorntonDFS.excludesFromLobby(event))
    }

    @Test func threeCompleteCardsSettleAndMissingHolesKeepTheContestOpen() async throws {
        for (incomplete, reportedRound) in [(false, 4), (true, 3)] {
            let session = try session(completed: true, incomplete: incomplete, reportedRound: reportedRound)
            let provider = ESPNPGADFSLiveScoringProvider(session: session)
            let game = DFSSlateGame(id: GrantThorntonDFS.eventID, awayTeam: "Tiburón", homeTeam: GrantThorntonDFS.title,
                                   startTime: GrantThorntonDFS.startsAt)
            let score = try await provider.fetchScoreSnapshot(for: [game])
            let id = "pga-R2026551team00017"
            #expect(score.allGamesFinal == !incomplete)
            #expect(score.gameLiveInfo[game.id]?.period == 3)
            #expect(score.playerLiveStats[id]?.golfProgress?.holesRemaining == (incomplete ? 1 : 0))
            if !incomplete { #expect(score.playerFantasyPoints[id] == 66) }
        }
    }

    private func session(completed: Bool = false, incomplete: Bool = false, reportedRound: Int = 3) throws -> URLSession {
        let url = try #require(Bundle(for: GrantThorntonFixtureProtocol.self).url(forResource: "grant-thornton-2026-field", withExtension: "json"))
        let payload = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var board = try #require(payload["leaderboard"] as? [String: Any])
        var teams = try #require(board["leaderboard"] as? [[String: Any]])
        if completed {
            board["currentRound"] = reportedRound
            for index in teams.indices { teams[index]["position"] = String(index + 1) }
            board["leaderboard"] = teams
        }
        let query: [String: Any] = ["queryKey": ["teamStrokePlayLeaderboard"], "state": ["data": board]]
        let competition: [String: Any] = ["tournamentId": GrantThorntonDFS.eventID,
                                          "tournamentStatus": completed ? "COMPLETED" : "NOT_STARTED"]
        let page: [String: Any] = ["tournament": competition, "dehydratedState": ["queries": [query]]]
        let json = try JSONSerialization.data(withJSONObject: ["props": ["pageProps": page]])
        let html = "<script id=\"__NEXT_DATA__\" type=\"application/json\">" + String(decoding: json, as: UTF8.self) + "</script>"
        var routes = ["leaderboard": Data(html.utf8), "157955.json": try JSONSerialization.data(withJSONObject: try #require(payload["prices"]))]
        if completed {
            for round in 1...3 {
                let cards = Dictionary(uniqueKeysWithValues: try teams.enumerated().map { index, team -> (String, [String: Any]) in
                    let teamID = try #require(team["teamId"] as? String)
                    let rows = (1...18).map { hole -> [String: Any] in
                        ["holeNumber": String(hole), "parValue": "4", "teamplayHoleScore": [
                            "teamId": teamID, "strokesValue": "4", "playComplete": !(incomplete && index == 0 && round == 3 && hole == 18)
                        ]]
                    }
                    return ("team\(index)", ["id": "R2026551-\(round)-\(teamID)", "roundNumber": round,
                        "firstNine": ["holes": Array(rows.prefix(9))], "secondNine": ["holes": Array(rows.suffix(9))]])
                })
                routes["round\(round)"] = try JSONSerialization.data(withJSONObject: ["data": cards])
            }
        }
        GrantThorntonFixtureProtocol.routes.withLock { $0 = routes }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GrantThorntonFixtureProtocol.self]
        return URLSession(configuration: config)
    }
}

private final class GrantThorntonFixtureProtocol: URLProtocol, @unchecked Sendable {
    static let routes = OSAllocatedUnfairLock(initialState: [String: Data]())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        var key = url.lastPathComponent
        if key == "graphql" {
            var body = request.httpBody ?? Data()
            if body.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 1024)
                while true {
                    let count = stream.read(&bytes, maxLength: bytes.count)
                    guard count > 0 else { break }
                    body.append(contentsOf: bytes.prefix(count))
                }
            }
            let text = String(decoding: body, as: UTF8.self)
            key = (1...3).first { text.contains("roundNum: \($0),") }.map { "round\($0)" } ?? ""
        }
        guard let data = Self.routes.withLock({ $0[key] }),
              let reply = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
