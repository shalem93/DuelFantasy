import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct CFBRosterTests {
    private let name = "Demond Williams Jr."
    private let gameID = "401874411"
    private var provider: ESPNNCAAFBDFSSlateProvider {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CFBRosterFixture.self]
        return ESPNNCAAFBDFSSlateProvider(session: URLSession(configuration: config))
    }

    @Test func rosterIncludesPricedStartersBeyondTheDefaultPage() async throws {
        let roster = await provider.fetchNCAAFBRoster(
            teamID: "264", teamAbbreviation: "WASH", gameID: gameID, ratings: [:])
        let qb = try #require(roster.first { $0.id == "cfb-5079653" })
        #expect(qb.name == name && qb.position == "QB")
        #expect(qb.team == "WASH" && qb.gameID == gameID)
        #expect(roster.count == 2)
    }

    @Test func partialRosterUsesTheCorrectSchoolGameAndSlatePrice() async throws {
        // A namesake at another school must neither hide nor replace the missing QB.
        let namesake = DFSPlayer(id: "cfb-other", name: name, team: "ASU", position: "WR",
                                 salary: 3400, projectedPoints: 0, gameID: gameID)
        let key = RotoGrindersSalaryProvider.normalizeName(name)
        let priced = RotoGrindersSalaryProvider.DKPricedEntry(
            name: name, normalizedName: key, team: "UW", position: "QB", salary: 11000)
        let players = await provider.supplementMissingDKContributors(
            into: [namesake], priced: [priced],
            teamRefs: [("9", "ASU"), ("264", "WASH")],
            teamToGameID: ["ASU": gameID, "WASH": gameID], slateSalaries: [key: 8200])
        #expect(players.count == 2)
        let vm = DFSViewModel(sport: "CFB")
        vm.players = players
        vm.selectedGameFilter = gameID
        vm.selectedPositionFilter = "QB"
        vm.searchText = "Demond"
        #expect(vm.filteredPlayers.map(\.id) == ["cfb-5079653"])
        let qb = try #require(vm.filteredPlayers.first)
        #expect(qb.team == "WASH" && qb.salary == 8200 && qb.isConfirmedActive)
    }
}

// Reduced ASU–Washington responses. ESPN's 100-player page omitted Williams.
private final class CFBRosterFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let body: String
        if url.path.hasSuffix("/teams/264/roster") {
            let limit = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "limit" }?.value
            let extra = (Int(limit ?? "") ?? 100) >= 104
                ? #",{"id":"5079653","displayName":"Demond Williams Jr.","position":{"abbreviation":"QB"}}"# : ""
            body = #"{"athletes":[{"items":[{"id":"5148598","displayName":"Dash Beierly","position":{"abbreviation":"QB"}}\#(extra)]}]}"#
        } else if url.path.hasSuffix("/search") {
            body = """
            {"items":[
              {"league":"college-football","id":"other","displayName":"Demond Williams Jr.","teamRelationships":[{"core":{"id":"9"}}]},
              {"league":"college-football","id":"5079653","displayName":"Demond Williams Jr.","teamRelationships":[{"core":{"id":"264"}}]}
            ]}
            """
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
