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

@MainActor
struct CFBLiveLineupTests {
    private let slots = ["QB", "RB", "RB", "WR", "WR", "WR", "FLEX", "SFLEX"]
    private let tid = "cfb-20261230-2000"

    private func contest(_ positions: [String], template: [String]? = nil) -> DFSViewModel {
        let vm = DFSViewModel(sport: "CFB")
        vm.tournaments = [.init(id: tid, title: "CFB", league: "CFB", entryCount: 2000,
            lineupSize: 8, salaryCap: 50000, rosterSlots: template)]
        vm.activeTournamentID = tid
        vm.players = positions.enumerated().map { i, position in
            DFSPlayer(id: "p\(i)", name: "Player \(i)", team: "AUB",
                      position: position, salary: 7000 - 300 * i, projectedPoints: 12, gameID: "game")
        }
        vm.selectedPlayerIDs = Set(vm.players.map(\.id))
        return vm
    }

    @Test func reopenedSalaryOrderedRosterMatchesDraftIncludingSuperflex() {
        let positions = ["QB", "QB", "WR", "WR", "RB", "RB", "WR", "WR"]
        let draft = contest(positions, template: slots)
        let live = contest(positions)
        let rows = live.liveSelectedLineup
        #expect(rows.map(\.slot) == slots)
        #expect(rows.map(\.player.id) == draft.slotStatus.compactMap { $0.player?.id })
        #expect(rows.first?.player.id == "p0")
        #expect(rows.last?.player.id == "p1")
        #expect(rows.last?.player.position == "QB")
        #expect(live.selectedPlayers.map(\.id) == live.players.map(\.id))
    }

    @Test func leaderboardMatchesOneQBAndFiveReceiversBeforeHidingUnstartedPlayers() {
        let vm = contest(["WR", "WR", "WR", "RB", "WR", "WR", "QB", "RB"], template: [])
        let pool = Dictionary(uniqueKeysWithValues: vm.players.map { ($0.id, $0) })
        let ids = vm.players.map(\.id)
        let rows = vm.arrangedLineupForDisplay(ids, pool: pool)
        #expect(rows.map(\.slot) == slots)
        #expect(rows.map(\.playerID) == ["p6", "p3", "p7", "p0", "p1", "p2", "p4", "p5"])
        #expect(Set(rows.map(\.playerID)) == Set(ids))
    }

    @Test func savedOrderSurvivesPartialPoolButCannotRestoreASwappedOutPlayer() {
        let vm = contest(["QB", "QB", "WR", "WR", "RB", "RB", "WR", "TE"], template: slots)
        let saved = ["p1", "p5", "p4", "p2", "p3", "p6", "p7", "p0"]
        vm.userID = "me"
        vm.userEntryRecords[tid] = [.init(id: "entry", tournamentID: tid, userID: "me",
            lineupPlayerIDs: saved, submittedAt: nil, lineupTotalPoints: nil, displayName: nil,
            lineupPlayerSalaries: nil, lineupPlayerNames: nil, lineupNumber: 1)]
        #expect(vm.liveSelectedLineup.map(\.player.id) == saved)
        let partial = Dictionary(uniqueKeysWithValues: vm.players.filter { $0.id != "p1" }.map { ($0.id, $0) })
        #expect(vm.arrangedLineupForDisplay(saved, pool: partial).map(\.playerID) == saved)
        vm.players.append(DFSPlayer(id: "new", name: "New player", team: "UTAH", position: "RB", salary: 4500, projectedPoints: 1))
        vm.selectedPlayerIDs.remove("p1")
        vm.selectedPlayerIDs.insert("new")
        #expect(Set(vm.liveSelectedLineup.map(\.player.id)) == vm.selectedPlayerIDs)
        #expect(vm.liveSelectedLineup.map(\.slot) == slots)
    }

    @Test func singleGameKeepsCaptainAndNativePositions() {
        let vm = contest(["QB", "QB", "RB", "RB", "WR", "K"])
        vm.tournaments = [.init(id: tid, title: "Showdown", league: "CFB", entryCount: 2000,
            lineupSize: 6, salaryCap: 50000, rosterSlots: ["MVP", "FLEX", "FLEX", "FLEX", "FLEX", "FLEX"],
            isSingleGame: true, tournamentType: .singleGame, gameID: "game")]
        vm.singleGamePlayers["game"] = vm.players
        vm.mvpPlayerID = "p2"
        let ids = vm.selectedPlayers.map(\.id)
        #expect(ids.first == "p2")
        #expect(vm.liveSelectedLineup.map(\.player.id) == ids)
        #expect(vm.liveSelectedLineup.map(\.slot) == vm.selectedPlayers.map(\.position))
        let pool = Dictionary(uniqueKeysWithValues: vm.players.map { ($0.id, $0) })
        #expect(vm.arrangedLineupForDisplay(ids, pool: pool).map(\.playerID) == ids)
    }
}
