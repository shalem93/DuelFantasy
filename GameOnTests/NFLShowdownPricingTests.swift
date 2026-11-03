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

    @Test func publishedTwoHundredDollarUTILPricesAlwaysOverrideEstimates() {
        let start = DFSSlateDateScope.parseInstant("2099-01-11T18:00:00Z")!
        let players = (0..<8).map { i in DFSPlayer(id: "nfl-\(i)", name: "Player \(i)", team: "DEN", position: "TE", salary: 2500, projectedPoints: 1, gameID: "den") }
        let exact = Dictionary(uniqueKeysWithValues: players.prefix(6).map { (RotoGrindersSalaryProvider.normalizeName($0.name), 200) })
        for singleDay in [true, false] {
            let games = [DFSSlateGame(id: "den", awayTeam: "DEN", homeTeam: "CAR", startTime: start)]
                + (singleDay ? [] : [.init(id: "other", awayTeam: "A", homeTeam: "B", startTime: start)])
            let slate = buildMultiTournamentSlate(baseID: "nfl-20990111", league: "NFL", mainSalaryCap: 50000,
                mainLineupSize: 9, mainRosterSlots: nil, isSingleGameSlate: singleDay, includedGames: games,
                mainPlayers: players, perGameShowdownSalaries: ["den": exact])
            #expect(slate.singleGamePlayers["den"]?.count == 6)
            #expect(slate.singleGamePlayers["den"]?.allSatisfy { $0.salary == 200 } == true)
        }
    }

    @Test func generatedBroncosBenchHasALowEndWithoutChangingClassicPrices() {
        let start = DFSSlateDateScope.parseInstant("2099-01-11T18:00:00Z")!
        let players = ["Nate Adkins", "Dallen Bentley", "Adam Trautman", "Mitchell Fraboni", "Backup Receiver", "Bench Runner"].enumerated().map { i, name in
            DFSPlayer(id: "nfl-\(i)", name: name, team: "DEN", position: i < 4 ? "TE" : i == 4 ? "WR" : "RB",
                salary: i < 4 ? 2500 : i == 4 ? 3000 : 4000, projectedPoints: 1, gameID: "den")
        }
        let built = buildMultiTournamentSlate(baseID: "nfl-20990111", league: "NFL", mainSalaryCap: 50000,
            mainLineupSize: 9, mainRosterSlots: nil, isSingleGameSlate: false,
            includedGames: [.init(id: "den", awayTeam: "DEN", homeTeam: "CAR", startTime: start)], mainPlayers: players)
        #expect(built.singleGamePlayers["den"]?.allSatisfy { $0.salary == 200 } == true)
        #expect(players.first?.salary == 2500 && players.last?.salary == 4000)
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
