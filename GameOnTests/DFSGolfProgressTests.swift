import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct DFSGolfProgressTests {
    private let eventID = "401850979"
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle(for: GolfProgressFixtureProtocol.self).url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }
    private func setup(statuses: Data? = nil) throws -> (ESPNPGADFSLiveScoringProvider, URLSession) {
        GolfProgressFixtureProtocol.install(scoreboard: try fixture("pga-wwt-round3-scoreboard-20261107"),
            statuses: try statuses ?? fixture("pga-wwt-round3-statuses-20261107"))
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GolfProgressFixtureProtocol.self]
        let session = URLSession(configuration: config)
        return (ESPNPGADFSLiveScoringProvider(session: session), session)
    }
    private var game: DFSSlateGame {
        .init(id: eventID, awayTeam: "El Cardonal", homeTeam: "World Wide Technology Championship",
              startTime: DFSSlateDateScope.parseInstant("2026-11-05T05:00:00Z")!, state: "in")
    }
    private func snapshot() async throws -> DFSScoreSnapshot {
        let (provider, _) = try setup()
        return try await provider.fetchScoreSnapshot(for: [game])
    }

    @Test func reportedHighsmithGetsConfirmedMissedCutWithoutFinishingTheTournament() async throws {
        let result = try await snapshot()
        let joe = try #require(result.playerLiveStats["pga-4868733"])
        #expect(joe.golfProgress?.status == .cut && joe.golfProgress?.holesRemaining == 0)
        #expect(joe.gameStatus == "Missed cut" && joe.minutes == "CUT")
        #expect(joe.steals == 1 && joe.fantasyPoints == 40.5)
        #expect(!result.allGamesFinal && !joe.gameFinal)
        #expect(GolfProgressFixtureProtocol.requests.filter { $0.contains("/leaderboard") }.count == 1)
        #expect(!GolfProgressFixtureProtocol.requests.contains { $0.contains("/competitors/") })
    }

    @Test func partialRoundStrokesAreNeverTreatedAsHolesAndBackNineStartsCountCorrectly() async throws {
        let result = try await snapshot()
        let nick = try #require(result.playerLiveStats["pga-3792"])
        #expect(nick.threePM == 31) // Strokes, not 31 completed holes.
        #expect(nick.golfProgress?.thru == 8 && nick.gameStatus == "R3 · Thru 8")
        #expect(nick.golfProgress?.holesRemaining == 28) // Ten today + eighteen in R4.
        let koivun = try #require(result.playerLiveStats["pga-5215013"])
        #expect(koivun.golfProgress?.thru == 15) // Started on 10, last scored hole was 6.
        #expect(koivun.golfProgress?.holesRemaining == 21)
    }

    @Test func eachEnteredLineupAndBotGetTheirOwnTotalWithCutGolfersAtZero() async throws {
        let result = try await snapshot()
        let vm = DFSViewModel(sport: "PGA")
        vm.slateGames = [game]; vm.livePlayerStats = result.playerLiveStats
        let own = ["pga-3792", "pga-4868733"]
        let bot = ["pga-5215013", "pga-6937"]
        let ownTime = vm.timeRemainingSummary(playerIDs: own)
        #expect(ownTime.text == "28 holes" && ownTime.remaining?.value == 28)
        #expect(ownTime.remaining?.capacity == 144)
        #expect(ownTime.remaining?.accessibilityLabel == "28 player holes remaining")
        #expect(vm.timeRemainingSummary(playerIDs: bot).remaining?.value == 49)
        #expect(vm.timeRemainingSummary(playerIDs: [own[0], "pga-unknown"]).remaining == nil)
        #expect(vm.pgaHolesRemaining(playerIDs: own, tournamentID: "pga-other-event-2000") == nil)
    }

    private func golfer(_ name: String = "Nick Taylor") throws -> ESPNPGACompetitor {
        let board = try JSONDecoder().decode(ESPNPGAScoreboardResponse.self, from: fixture("pga-wwt-round3-scoreboard-20261107"))
        return try #require(board.events[0].competitions[0].competitors.first { $0.athlete.displayName == name })
    }
    private func status(_ json: String) throws -> ESPNPGACompetitorStatus {
        try JSONDecoder().decode(ESPNPGACompetitorStatus.self, from: Data(json.utf8))
    }
    private func withoutHoles() throws -> ESPNPGACompetitor {
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(golfer())) as? [String: Any])
        var rounds = json["linescores"] as! [[String: Any]]
        for i in rounds.indices { rounds[i]["linescores"] = [] }
        json["linescores"] = rounds
        return try JSONDecoder().decode(ESPNPGACompetitor.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func explicitThruIsAFallbackAndMissingProgressNeverGuessesFromStrokes() throws {
        let c = try withoutHoles()
        let active = try status(#"{"period":3,"thru":6,"type":{"name":"STATUS_IN_PROGRESS","state":"in"}}"#)
        let progress = DFSGolfProgress(competitor: c, status: active, eventID: eventID, currentRound: 3,
            tournamentFinal: false, isCut: false, isWithdrawn: false)
        #expect(progress.label == "R3 · Thru 6" && progress.holesRemaining == 30)
        let unknown = DFSGolfProgress(competitor: c, status: nil, eventID: eventID, currentRound: 3,
            tournamentFinal: false, isCut: false, isWithdrawn: false)
        #expect(unknown.status == .unknown && unknown.holesRemaining == nil)
    }

    @Test func roundCompleteStillLeavesTheNextRoundAndTerminalStatesHaveNoHoles() throws {
        let c = try withoutHoles()
        let finishedRound = try status(#"{"period":3,"thru":18,"type":{"name":"STATUS_IN_PROGRESS","state":"in"}}"#)
        let r3 = DFSGolfProgress(competitor: c, status: finishedRound, eventID: eventID, currentRound: 3,
            tournamentFinal: false, isCut: false, isWithdrawn: false)
        #expect(r3.label == "R3 · Complete" && r3.holesRemaining == 18 && !r3.isTerminal)
        let final = DFSGolfProgress(competitor: c, status: nil, eventID: eventID, currentRound: 4,
            tournamentFinal: true, isCut: false, isWithdrawn: false)
        #expect(final.label == "Final" && final.holesRemaining == 0)
        let wd = DFSGolfProgress(competitor: c, status: nil, eventID: eventID, currentRound: 3,
            tournamentFinal: false, isCut: false, isWithdrawn: true)
        #expect(wd.label == "Withdrawn" && wd.holesRemaining == 0)
        let dq = DFSGolfProgress(competitor: c, status: try status(#"{"type":{"name":"STATUS_DISQUALIFIED"}}"#),
            eventID: eventID, currentRound: 3, tournamentFinal: false, isCut: false, isWithdrawn: true)
        #expect(dq.label == "Disqualified" && dq.holesRemaining == 0)
    }

    @Test func unavailableStatusFeedDoesNotInferACutFromMissingRoundThree() async throws {
        let (provider, _) = try setup(statuses: Data("{}".utf8))
        let result = try await provider.fetchScoreSnapshot(for: [game])
        let joe = try #require(result.playerLiveStats["pga-4868733"])
        #expect(joe.golfProgress?.status == .unknown && joe.golfProgress?.holesRemaining == nil)
        #expect(joe.steals == 0 && !result.allGamesFinal)
    }

    @Test func statusCacheStaysWithinItsExactEventAndRetainsTheLastGoodSnapshot() async throws {
        let (_, session) = try setup()
        let provider = DFSGolfStatusProvider(session: session, cacheLifetime: 0)
        let first = await provider.statuses(eventID: eventID)
        GolfProgressFixtureProtocol.install(scoreboard: Data(), statuses: Data("{}".utf8), clearRequests: false)
        #expect(await provider.statuses(eventID: eventID)["4868733"]?.type?.name == "STATUS_CUT")
        #expect(!first.isEmpty)
        #expect(await provider.statuses(eventID: "other-event").isEmpty)
    }
}

private final class GolfProgressFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var board = Data()
    nonisolated(unsafe) private static var statusBoard = Data()
    nonisolated(unsafe) private static var seen: [String] = []
    static var requests: [String] { lock.lock(); defer { lock.unlock() }; return seen }
    static func install(scoreboard: Data, statuses: Data, clearRequests: Bool = true) {
        lock.lock(); defer { lock.unlock() }; board = scoreboard; statusBoard = statuses
        if clearRequests { seen = [] }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.lock.lock(); Self.seen.append(url.absoluteString)
        let data = url.path.hasSuffix("leaderboard") ? Self.statusBoard : Self.board
        Self.lock.unlock()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
