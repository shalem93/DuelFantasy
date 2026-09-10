import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized)
@MainActor
struct SoccerGradingTests {
    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func contest(_ suffix: String = "2000", gameID: String? = nil, window: [String]? = nil) -> DFSTournament {
        DFSTournament(id: "ucl-20260909-\(suffix)", title: "UCL", league: "UCL",
                      entryCount: 2000, lineupSize: gameID == nil ? 8 : 6, salaryCap: 50000,
                      isSingleGame: gameID != nil, tournamentType: gameID == nil ? .main : .singleGame,
                      gameID: gameID, windowGameIDs: window)
    }

    private var finished: DFSSlateGame {
        DFSSlateGame(id: "401915446", awayTeam: "ATM", homeTeam: "LIV",
                     startTime: date("2026-09-09T19:00:00Z"), state: "post")
    }

    private var tomorrow: DFSSlateGame {
        DFSSlateGame(id: "401915442", awayTeam: "SAB", homeTeam: "MAN",
                     startTime: date("2026-09-10T19:00:00Z"))
    }

    @Test func finishedContestDoesNotUseTomorrow() {
        #expect(SoccerContestScope.games(for: contest(), in: [finished, tomorrow]).map(\.id) == [finished.id])
        #expect(!SoccerContestScope.isLoaded(contest(), in: [tomorrow]))
    }

    @Test func showdownAndWindowKeepTheirOwnGames() {
        let other = DFSSlateGame(id: "other", awayTeam: "ARS", homeTeam: "NAP", startTime: finished.startTime)
        let sg = contest("sg-401915446-2000", gameID: finished.id)
        #expect(SoccerContestScope.games(for: sg, in: [finished, other]).map(\.id) == [finished.id])
        #expect(!SoccerContestScope.isLoaded(sg, in: [other]))
        #expect(!SoccerContestScope.isLoaded(contest(window: [finished.id, other.id]), in: [finished]))
    }

    @Test func midnightKickoffBelongsToPreviousSlateUntilFourAM() {
        let midnight = DFSSlateGame(id: "midnight", awayTeam: "A", homeTeam: "B", startTime: date("2026-09-10T04:00:00Z"))
        let nextDay = DFSSlateGame(id: "four-am", awayTeam: "C", homeTeam: "D", startTime: date("2026-09-10T08:00:00Z"))
        #expect(SoccerContestScope.games(for: contest(), in: [midnight, nextDay]).map(\.id) == [midnight.id])
    }

    @Test func rolloverCannotOfferLateSwapOrTomorrowsPlayers() {
        let vm = DFSViewModel(sport: "UCL")
        vm.tournaments = [contest()]
        vm.activeTournamentID = contest().id
        vm.slateGames = [tomorrow]
        vm.players = [DFSPlayer(id: "ucl-tomorrow", name: "Tomorrow", team: "MAN", position: "MID",
                                salary: 7000, projectedPoints: 10, gameID: tomorrow.id)]
        #expect(vm.allGamesStarted)
        #expect(!vm.allowsLineupEditing)
        #expect(vm.activePlayers.isEmpty)
    }

    @Test func soccerNavigationRetainsCompetitionSelection() {
        let pills = DFSSport.groupedPills([.nfl, .epl, .ucl, .wc, .mlb], selected: .ucl)
        #expect(pills == [.nfl, .ucl, .mlb])
        #expect(DFSSport.ucl.competitionName == "Champions League")
    }

    @Test func worldCupStaysHiddenBetweenEditions() {
        #expect(DFSSport.soccerCompetitions(on: date("2026-09-09T19:00:00Z")) == [.epl, .ucl])
        #expect(DFSSport.soccerCompetitions(on: date("2027-06-20T19:00:00Z")) == [.epl, .ucl])
        #expect(DFSSport.soccerCompetitions(on: date("2026-06-20T19:00:00Z")).contains(.wc))
        #expect(DFSSport.soccerCompetitions(on: date("2030-06-20T19:00:00Z"), hasWorldCupFixtures: true).contains(.wc))
    }

    @Test func recoveryFindsAllEnteredContestsWhenTomorrowIsSelected() {
        let vm = DFSViewModel(sport: "UCL")
        vm.userID = "user"
        vm.activeTournamentID = "ucl-20260910-2000"
        vm.slateGames = [tomorrow]
        func entry(_ id: String, lineup: Int = 1, user: String = "user") -> DFSEntryRecord {
            DFSEntryRecord(id: "\(id)-\(lineup)", tournamentID: id, userID: user, lineupPlayerIDs: [],
                           submittedAt: nil, lineupTotalPoints: nil, displayName: nil,
                           lineupPlayerSalaries: nil, lineupPlayerNames: nil, lineupNumber: lineup)
        }
        let reported = ["ucl-20260909-2000", "ucl-20260909-sg-401915423-2000", "ucl-20260909-sg-401915446-2000"]
        let entries = reported.map { entry($0) } + [
            entry(reported[1], lineup: 2), entry("ucl-20260910-2000"),
            entry("epl-20260909-2000"), entry("ucl-20260901-2000"), entry("ucl-20260909-3", user: "someone-else")
        ]
        #expect(vm.soccerRecoveryCandidates(from: entries, now: date("2026-09-09T23:00:00Z")).map(\.tournamentID) == reported)
        vm.settledTournamentData = try! JSONEncoder().encode(Set([reported[0]]))
        #expect(vm.soccerRecoveryCandidates(from: entries, now: date("2026-09-09T23:00:00Z")).count == 2)
    }

    private func scoringProvider(includeStats: Bool = true) throws -> ESPNSoccerDFSLiveScoringProvider {
        // Captured from ESPN on Sep 9, 2026; only scoring fields are retained.
        let url = try #require(Bundle(for: SoccerFixtureProtocol.self).url(forResource: "ucl-liverpool-atletico-final", withExtension: "json"))
        var payload = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        if !includeStats { payload.removeValue(forKey: "rosters") }
        SoccerFixtureProtocol.summary = try JSONSerialization.data(withJSONObject: payload)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SoccerFixtureProtocol.self]
        return ESPNSoccerDFSLiveScoringProvider(league: .ucl, session: URLSession(configuration: config))
    }

    @Test func finishedUCLSummaryProducesFinalPlayerScores() async throws {
        let snapshot = try await scoringProvider().fetchScoreSnapshot(for: [finished])
        #expect(snapshot.allGamesFinal)
        #expect(snapshot.gameLiveInfo[finished.id]?.state == "post")
        #expect(snapshot.playerFantasyPoints.values.contains { $0 > 0 })
        #expect(snapshot.playerLiveStats["ucl-149622"]?.name == "Jan Oblak")
        #expect(snapshot.playerLiveStats["ucl-149622"]?.gameID == finished.id)
    }

    @Test func missingSummaryCannotBecomeFinalJustBecauseItIsOld() async throws {
        let missing = DFSSlateGame(id: "missing", awayTeam: "A", homeTeam: "B", startTime: .distantPast, state: "post")
        let snapshot = try await scoringProvider().fetchScoreSnapshot(for: [finished, missing])
        #expect(!snapshot.allGamesFinal)
        #expect(!snapshot.playerFantasyPoints.isEmpty)
    }

    @Test func finalStatusWithoutPlayerStatsCannotSettle() async throws {
        let snapshot = try await scoringProvider(includeStats: false).fetchScoreSnapshot(for: [finished])
        #expect(!snapshot.allGamesFinal)
        #expect(snapshot.playerFantasyPoints.isEmpty)
    }
}

private final class SoccerFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var summary = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let isSummary = url.path.hasSuffix("/summary")
        let found = !isSummary || url.query == "event=401915446"
        let data = isSummary && found ? Self.summary : Data("{}".utf8)
        let response = HTTPURLResponse(url: url, statusCode: found ? 200 : 404, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
