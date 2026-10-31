import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct CFBShowdownPricingTests {
    private let kickoff = ISO8601DateFormatter().date(from: "2099-01-05T17:00:00Z")!

    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle(for: CFBShowdownFixtureProtocol.self).url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }

    private func session(missingGameDay: Bool = false) throws -> URLSession {
        // Actual published ARIZ–TTU slate, moved into a future test window
        // so a Date()-based lookup cannot accidentally satisfy this test.
        CFBShowdownFixtureProtocol.master = try fixture("cfb-master-20261031")
        CFBShowdownFixtureProtocol.detail = try fixture("cfb-showdown-155785")
        CFBShowdownFixtureProtocol.missingGameDay = missingGameDay
        CFBShowdownFixtureProtocol.requested = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CFBShowdownFixtureProtocol.self]
        return URLSession(configuration: config)
    }

    private func roster() throws -> [DFSPlayer] {
        let rows = try #require(JSONSerialization.jsonObject(with: fixture("cfb-showdown-155785")) as? [[String: Any]])
        return rows.map { row in
            let player = row["player"] as! [String: Any]
            return DFSPlayer(id: "cfb-\(player["id"] as! String)",
                name: "\(player["first_name"] as! String) \(player["last_name"] as! String)",
                team: player["team_id"] as? String == "3462" ? "ARIZ" : "TTU",
                position: player["position"] as! String, salary: 3000, projectedPoints: 1,
                gameID: "game", injuryStatus: "Q", isConfirmedActive: false,
                gamesPlayed: 3, playedRecently: false, nflDepthRank: 2)
        }
    }

    private func game(_ start: Date? = nil) -> DFSSlateGame {
        .init(id: "game", awayTeam: "ARIZ", homeTeam: "TTU", startTime: start ?? kickoff)
    }

    @Test func futureGameReadsItsOwnBoardAndRetainsEveryPublishedPrice() async throws {
        let prices = await RotoGrindersSalaryProvider.shared.fetchShowdownSalariesForGame(
            sport: "cfb", awayHashtag: "ARIZ", homeHashtag: "TTU", startTime: kickoff, session: try session())
        #expect(prices.count == 71)
        #expect(prices.values.min() == 1000 && prices.values.max() == 11600)
        #expect(prices[RotoGrindersSalaryProvider.normalizeName("DJ Jordan")] == 1000)
        #expect(CFBShowdownFixtureProtocol.requested.contains { $0.contains("/2099/01/05/slates/cfb-master.json") })
        let rows = try #require(JSONSerialization.jsonObject(with: fixture("cfb-showdown-155785")) as? [[String: Any]])
        for row in rows {
            let p = row["player"] as! [String: Any]
            let salaries = (row["schedule"] as! [String: Any])["salaries"] as! [[String: Any]]
            let util = salaries.compactMap { $0["salary"] as? Int }.filter { $0 > 0 }.min()!
            let name = "\(p["first_name"] as! String) \(p["last_name"] as! String)"
            #expect(RotoGrindersSalaryProvider.lookupSalary(espnName: name, in: prices) == util)
        }
    }

    @Test func lateNightAndUnpublishedDayUseTheCorrectFantasyDay() async throws {
        let late = ISO8601DateFormatter().date(from: "2099-01-06T07:00:00Z")! // Jan 6, 2 AM ET -> Jan 5 slate
        let prices = await RotoGrindersSalaryProvider.shared.fetchShowdownSalariesForGame(
            sport: "cfb", awayHashtag: "ARIZ", homeHashtag: "TTU", startTime: late, session: try session())
        #expect(prices.values.min() == 1000)
        #expect(CFBShowdownFixtureProtocol.requested.first?.contains("/2099/01/05/") == true)
        let prior = await RotoGrindersSalaryProvider.shared.fetchShowdownSalariesForGame(
            sport: "cfb", awayHashtag: "ARIZ", homeHashtag: "TTU", startTime: kickoff,
            session: try session(missingGameDay: true))
        #expect(prior.count == 71)
        #expect(CFBShowdownFixtureProtocol.requested.contains { $0.contains("/2099/01/04/") })
    }

    @Test func realDKDepthPlayersAndKickersSurviveBothSlateShapes() async throws {
        let prices = await RotoGrindersSalaryProvider.shared.fetchShowdownSalariesForGame(
            sport: "cfb", awayHashtag: "ARIZ", homeHashtag: "TTU", startTime: kickoff, session: try session())
        let full = try roster(), classic = Array(full.prefix(10))
        let extras = CFBShowdownPricing.additionalPlayers(roster: full, classicPool: classic, perGameSalaries: ["game": prices])
        #expect(extras.count == full.count - classic.count)
        #expect(extras.contains { $0.position == "K" })
        #expect(extras.allSatisfy { $0.gameID == "game" && $0.injuryStatus == "Q" && $0.gamesPlayed == 3 && !$0.playedRecently && $0.nflDepthRank == 2 })
        #expect(classic.allSatisfy { $0.salary == 3000 }) // Extras never change classic prices.
        for singleDay in [true, false] {
            let built = buildMultiTournamentSlate(baseID: "cfb-20990105", league: "CFB", mainSalaryCap: 50000,
                mainLineupSize: 8, mainRosterSlots: ["QB", "RB", "RB", "WR", "WR", "WR", "FLEX", "SFLEX"], isSingleGameSlate: singleDay,
                includedGames: singleDay ? [game()] : [game(), .init(id: "other", awayTeam: "UF", homeTeam: "UGA", startTime: kickoff)],
                mainPlayers: classic, perGameShowdownSalaries: ["game": prices], showdownOnlyPlayers: extras)
            let pool = try #require(built.singleGamePlayers["game"])
            #expect(pool.count == 71)
            for player in pool {
                #expect(player.salary == RotoGrindersSalaryProvider.lookupSalary(espnName: player.name, in: prices))
            }
            #expect(pool.map(\.salary).min() == 1000)
        }
    }

    @Test func cfbFallbackHasARealLowEndWithoutChangingOtherSports() {
        #expect(singleGameSalary(from: 3000, league: "CFB") == 1000)
        #expect(singleGameSalary(from: 3100, league: "CFB") < 4000)
        #expect(singleGameSalary(from: 8300, league: "CFB") == 11600)
        var last = 0
        for classic in stride(from: 0, through: 16000, by: 100) {
            let price = singleGameSalary(from: classic, league: "CFB")
            #expect(price >= last && price >= 1000 && price <= 16000 && price % 200 == 0)
            last = price
        }
        #expect(singleGameSalary(from: 3000, league: "NFL") == 4500)
        #expect(singleGameSalary(from: 3000, league: "NBA") == 1000)
    }

    @Test(arguments: ["CFB", "NBA"]) func anEnteredUpcomingLineupRefreshesTheOldFloorIncludingCaptainMath(sport: String) throws {
        let vm = DFSViewModel(sport: sport)
        let tournament = DFSTournament(id: "\(sport.lowercased())-20990105-sg-game-2000", title: "ASU @ BYU", league: sport,
            entryCount: 2000, lineupSize: 6, salaryCap: 50000, isSingleGame: true, tournamentType: .singleGame, gameID: "game")
        var pool = Array(try roster().prefix(6))
        let prices = [1000, 1200, 2000, 6000, 9000, 11000]
        pool = pool.enumerated().map { i, p in
            DFSPlayer(id: p.id, name: p.name, team: p.team, position: p.position, salary: prices[i], projectedPoints: p.projectedPoints, gameID: "game")
        }
        vm.tournaments = [tournament]; vm.activeTournamentID = tournament.id; vm.slateGames = [game()]
        vm.players = pool; vm.singleGamePlayers["game"] = pool
        vm.enteredTournamentIDs = [tournament.id]
        let old = Dictionary(uniqueKeysWithValues: pool.enumerated().map { ($0.element.id, $0.offset < 3 ? 4000 : $0.element.salary) })
        vm.tournamentPlayerSalaries[tournament.id] = old
        vm.selectedPlayerIDs = Set(pool.map(\.id)); vm.mvpPlayerID = pool[0].id
        #expect(vm.canonicalNeedsShowdownRefresh(old, tournamentID: tournament.id))
        #expect(vm.activePlayers.map(\.salary).sorted() == prices.sorted())
        #expect(vm.selectedSalary == 30700) // $1K captain costs $1.5K once, plus five FLEX.
        #expect(vm.selectedPlayerIDs == Set(pool.map(\.id)))
        if sport == "CFB" {
            var withDifferentStarPrice = old
            withDifferentStarPrice[pool[5].id] = 10400
            vm.tournamentPlayerSalaries[tournament.id] = withDifferentStarPrice
            #expect(vm.activePlayers.first { $0.id == pool[5].id }?.salary == 10400)
            #expect(vm.selectedSalary == 30100)
            vm.realShowdownGameIDs = ["game"]
            // Once actual DK salaries are available, they take precedence.
            vm.tournamentPlayerSalaries[tournament.id] = withDifferentStarPrice
            #expect(vm.selectedSalary == 30700)
        }
        vm.slateGames = [game(.distantPast)]
        #expect(!vm.canonicalNeedsShowdownRefresh(old, tournamentID: tournament.id))
        #expect(vm.activePlayers.first { $0.id == pool[0].id }?.salary == 4000)
    }
}

private final class CFBShowdownFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var master = Data(), detail = Data()
    nonisolated(unsafe) static var missingGameDay = false
    nonisolated(unsafe) static var requested: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!, path = url.absoluteString
        Self.requested.append(path)
        let isMaster = path.hasSuffix("cfb-master.json")
        let available = !isMaster || path.contains(Self.missingGameDay ? "/2099/01/04/" : "/2099/01/05/")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: available ? 200 : 404, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        if available { client?.urlProtocol(self, didLoad: isMaster ? Self.master : Self.detail) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
