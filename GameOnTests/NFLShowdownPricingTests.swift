import Foundation
import Testing
@testable import DuelFantasy

@MainActor struct NFLShowdownPricingTests {
    @Test func positionFloorsMatchNFLShowdownStyle() {
        for (position, classic) in [("RB", 4000), ("WR", 3000), ("TE", 2500)] {
            #expect(NFLShowdownPricing.salary(from: classic, position: position) == 200)
        }
        #expect(NFLShowdownPricing.salary(from: 4000, position: "QB") == 6000)
        #expect(NFLShowdownPricing.salary(from: 5400, position: "QB") >= 9000)
        for position in ["QB", "RB", "WR", "TE", "K", "DST"] {
            var last = 0
            for classic in stride(from: 0, through: 16000, by: 100) {
                let price = NFLShowdownPricing.salary(from: classic, position: position)
                #expect(price >= last && price >= 200 && price <= 16000 && price % 200 == 0)
                last = price
            }
        }
    }

    @Test func publishedUTILPricesAlwaysOverrideProductionAndRoleEstimates() {
        let start = DFSSlateDateScope.parseInstant("2099-01-11T18:00:00Z")!
        let players = (0..<8).map { i in DFSPlayer(id: "nfl-\(i)", name: "Player \(i)", team: "DEN", position: "TE", salary: 2500, projectedPoints: 1, gameID: "den") }
        let published = [200, 400, 800, 1200, 1600, 2400]
        let exact = Dictionary(uniqueKeysWithValues: players.prefix(6).enumerated().map { (RotoGrindersSalaryProvider.normalizeName($0.element.name), published[$0.offset]) })
        let averages = Dictionary(uniqueKeysWithValues: players.map { ($0.id, 10.0) })
        for singleDay in [true, false] {
            let games = [DFSSlateGame(id: "den", awayTeam: "DEN", homeTeam: "CAR", startTime: start)]
                + (singleDay ? [] : [.init(id: "other", awayTeam: "A", homeTeam: "B", startTime: start)])
            let slate = buildMultiTournamentSlate(baseID: "nfl-20990111", league: "NFL", mainSalaryCap: 50000,
                mainLineupSize: 9, mainRosterSlots: nil, isSingleGameSlate: singleDay, includedGames: games,
                mainPlayers: players, perGameShowdownSalaries: ["den": exact], nflSeasonAverages: averages)
            #expect(slate.singleGamePlayers["den"]?.count == 6)
            #expect(slate.singleGamePlayers["den"]?.map(\.salary).sorted() == published)
            for player in slate.singleGamePlayers["den"] ?? [] {
                #expect(player.salary == exact[RotoGrindersSalaryProvider.normalizeName(player.name)])
            }
        }
    }

    @Test func generatedBenchSpreadsAcrossCheapTiersOnSingleAndMultiGameDays() throws {
        let start = DFSSlateDateScope.parseInstant("2099-01-11T18:00:00Z")!
        let ranks = [3, 4, 2, 0, 5, 3]
        let points = [3.625, 0, 1, 0, 1.1, 0.4]
        let players = ["Nate Adkins", "Dallen Bentley", "Adam Trautman", "Mitchell Fraboni", "Backup Receiver", "Bench Runner"].enumerated().map { i, name in
            DFSPlayer(id: "nfl-\(i)", name: name, team: "DEN", position: i < 4 ? "TE" : i == 4 ? "WR" : "RB",
                salary: i < 4 ? 2500 : i == 4 ? 3000 : 4000, projectedPoints: 10, gameID: "den", nflDepthRank: ranks[i])
        }
        let averages = Dictionary(uniqueKeysWithValues: players.enumerated().map { ($0.element.id, points[$0.offset]) })
        for singleDay in [true, false] {
            let built = buildMultiTournamentSlate(baseID: "nfl-20990111", league: "NFL", mainSalaryCap: 50000,
                mainLineupSize: 9, mainRosterSlots: nil, isSingleGameSlate: singleDay,
                includedGames: [.init(id: "den", awayTeam: "DEN", homeTeam: "CAR", startTime: start)],
                mainPlayers: players, nflSeasonAverages: averages)
            let pool = try #require(built.singleGamePlayers["den"])
            #expect(Set(pool.map(\.salary)) == [200, 600, 800, 1000, 1400])
            #expect(pool.first { $0.name == "Nate Adkins" }?.salary == 1400)
            #expect(pool.first { $0.name == "Adam Trautman" }?.salary == 1000)
            #expect(pool.first { $0.name == "Dallen Bentley" }?.salary == 200)
            #expect(pool.first { $0.name == "Mitchell Fraboni" }?.salary == 200)
            #expect(pool.first { $0.name == "Bench Runner" }?.nflDepthRank == 3)
        }
        #expect(players.first?.salary == 2500 && players.last?.salary == 4000)
    }

    @Test func productionFillsTwoHundredDollarStepsAndBlendsIntoHigherTiers() {
        for (position, minimum) in [("RB", 4000), ("WR", 3000), ("TE", 2500)] {
            let player = DFSPlayer(id: "depth", name: "Depth", team: "A", position: position, salary: minimum, projectedPoints: 99)
            let prices = stride(from: 0.0, through: 5.5, by: 0.5).map { NFLShowdownPricing.salary(for: player, seasonAverage: $0) }
            #expect(prices == Array(stride(from: 200, through: 2400, by: 200)))
            for average in [0.0, 1, 3, 6] {
                var previous = 0
                for classic in stride(from: minimum, through: minimum + 1500, by: 100) {
                    var copy = player
                    copy = DFSPlayer(id: copy.id, name: copy.name, team: copy.team, position: copy.position, salary: classic, projectedPoints: copy.projectedPoints)
                    let price = NFLShowdownPricing.salary(for: copy, seasonAverage: average)
                    #expect(price >= previous && price % 200 == 0 && price <= 16000)
                    if previous > 0 { #expect(price - previous <= 1600) }
                    previous = price
                }
            }
        }
    }

    @Test func availabilityAndRoleMatterButBotProjectionsDoNotSetCheapPrices() {
        var player = DFSPlayer(id: "depth", name: "Depth", team: "A", position: "RB", salary: 4000, projectedPoints: 99, nflDepthRank: 3)
        #expect(NFLShowdownPricing.salary(for: player, seasonAverage: 2.7) == 1200)
        for injury in ["IR", "O", "D", "Inactive", "Suspended", "PUP"] {
            player.injuryStatus = injury
            #expect(NFLShowdownPricing.salary(for: player, seasonAverage: 12) == 200)
        }
        player.injuryStatus = "Q"
        #expect(NFLShowdownPricing.salary(for: player, seasonAverage: 2.7) == 1200)
        player.injuryStatus = nil
        player.nflDepthRank = 0
        #expect(NFLShowdownPricing.salary(for: player, seasonAverage: 12) == 200)
        player.nflDepthRank = nil
        #expect(NFLShowdownPricing.salary(for: player) == 200) // no invented $99-projection value
        #expect(NFLShowdownPricing.salary(for: player, seasonAverage: .nan) == 200)
        #expect(NFLShowdownPricing.salary(for: player, seasonAverage: .infinity) == 200)
        #expect(NFLShowdownPricing.salary(for: player, seasonAverage: -2) == 200)
        #expect(NFLShowdownPricing.salary(for: player, seasonAverage: 2.7) == 1200)
        player.nflDepthRank = 1
        #expect(NFLShowdownPricing.salary(for: player) == 1000) // promoted/new starter, no season data
        for (position, classic) in [("QB", 4000), ("K", 3000), ("DST", 3000), ("WR", 6000), ("RB", 6000), ("TE", 5000)] {
            let other = DFSPlayer(id: "other", name: "Other", team: "A", position: position, salary: classic, projectedPoints: 1, injuryStatus: "IR", nflDepthRank: 0)
            #expect(NFLShowdownPricing.salary(for: other, seasonAverage: 1) == NFLShowdownPricing.salary(from: classic, position: position))
        }
    }

    @Test func currentSeasonStatsMergeRushingReceivingAndRepeatedLeaderRows() throws {
        func section(_ values: [String: Double]) -> [String: Any] { ["stats": values.map { ["name": $0.key, "value": $0.value] as [String: Any] }] }
        func leader(_ values: [String: Double]) -> [String: Any] {
            ["athlete": ["id": "runner"], "statistics": [section(values)]]
        }
        let rushing = leader(["rushingYards": 40, "rushingTouchdowns": 1, "gamesPlayed": 2, "rushingFumblesLost": 1])
        let receiving = leader(["receptions": 5, "receivingYards": 30, "gamesPlayed": 2])
        let payload: [String: Any] = ["results": [["leaders": [rushing]], ["leaders": [receiving]], ["leaders": [rushing, receiving]]]]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let rating = try #require(ESPNNFLDFSSlateProvider.seasonRatings(from: data)["runner"])
        #expect(rating.gamesPlayed == 2 && rating.fppg == 8.5)
        #expect(ESPNNFLDFSSlateProvider.seasonRatings(from: Data("{}".utf8)).isEmpty)
        let legacy = Data(#"{"categories":[{"name":"rushing","labels":["GP","YDS","TD"],"athletes":[{"id":"legacy","stats":["2","40","1"]}]}]}"#.utf8)
        #expect(ESPNNFLDFSSlateProvider.seasonRatings(from: legacy)["legacy"]?.fppg == 5)
    }

    @Test func previouslySubmittedCheapSalariesStayFrozenAsNewEstimatesImprove() {
        let vm = DFSViewModel(sport: "NFL")
        let t = DFSTournament(id: "nfl-20990111-sg-den-2000", title: "DEN @ CAR", league: "NFL", entryCount: 2000,
            lineupSize: 6, salaryCap: 50000, isSingleGame: true, tournamentType: .singleGame, gameID: "den")
        let prices = [600, 1000, 1400, 6000, 9000, 11000]
        let pool = prices.enumerated().map { i, price in DFSPlayer(id: "nfl-\(i)", name: "Player \(i)", team: "DEN", position: "TE", salary: price, projectedPoints: 1, gameID: "den") }
        vm.tournaments = [t]; vm.activeTournamentID = t.id
        vm.players = pool; vm.singleGamePlayers["den"] = pool
        vm.enteredTournamentIDs = [t.id]
        let frozen = Dictionary(uniqueKeysWithValues: pool.enumerated().map { ($0.element.id, $0.offset < 3 ? 200 : $0.element.salary) })
        vm.tournamentPlayerSalaries[t.id] = frozen
        vm.selectedPlayerIDs = Set(pool.map(\.id)); vm.mvpPlayerID = pool[0].id
        for kickoff in [Date.distantFuture, .distantPast] {
            vm.slateGames = [.init(id: "den", awayTeam: "DEN", homeTeam: "CAR", startTime: kickoff)]
            #expect(!vm.canonicalNeedsShowdownRefresh(frozen, tournamentID: t.id))
            #expect(vm.activePlayers.filter { $0.salary == 200 }.count == 3)
            #expect(vm.selectedSalary == 26700)
        }
        // New, unentered formats use the fresh quote rather than that snapshot.
        vm.enteredTournamentIDs = []
        #expect(vm.activePlayers.map(\.salary) == prices)
    }

    @Test func enteredOldShelfRepairsBeforeLockAndKeepsStarPricesAndMVPOnce() throws {
        let vm = DFSViewModel(sport: "NFL")
        let start = DFSSlateDateScope.parseInstant("2099-01-11T18:00:00Z")!
        let t = DFSTournament(id: "nfl-20990111-sg-den-2000", title: "DEN @ CAR", league: "NFL", entryCount: 2000,
            lineupSize: 6, salaryCap: 50000, isSingleGame: true, tournamentType: .singleGame, gameID: "den")
        let prices = [200, 200, 200, 6000, 9000, 11000]
        let pool = prices.enumerated().map { i, price in DFSPlayer(id: "nfl-\(i)", name: "Player \(i)", team: "DEN", position: "TE", salary: price, projectedPoints: 1, gameID: "den") }
        vm.tournaments = [t]; vm.activeTournamentID = t.id
        vm.slateGames = [.init(id: "den", awayTeam: "DEN", homeTeam: "CAR", startTime: start)]
        vm.players = pool; vm.singleGamePlayers["den"] = pool; vm.enteredTournamentIDs = [t.id]
        var old = Dictionary(uniqueKeysWithValues: pool.enumerated().map { ($0.element.id, $0.offset < 3 ? [4100, 4500, 6100][$0.offset] : $0.element.salary) })
        old[pool[5].id] = 10400
        vm.tournamentPlayerSalaries[t.id] = old
        vm.selectedPlayerIDs = Set(pool.map(\.id)); vm.mvpPlayerID = pool[0].id
        #expect(vm.canonicalNeedsShowdownRefresh(old, tournamentID: t.id))
        #expect(vm.activePlayers.filter { $0.salary == 200 }.count == 3)
        #expect(vm.activePlayers.first { $0.id == pool[5].id }?.salary == 10400)
        #expect(vm.selectedSalary == 26100)
        #expect(vm.selectedPlayerIDs == Set(pool.map(\.id)))
        vm.slateGames = [.init(id: "den", awayTeam: "DEN", homeTeam: "CAR", startTime: .distantPast)]
        #expect(!vm.canonicalNeedsShowdownRefresh(old, tournamentID: t.id))
        #expect(vm.activePlayers.first?.salary == 4100)
    }
}
