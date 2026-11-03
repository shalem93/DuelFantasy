import Foundation
import Testing
@testable import DuelFantasy

struct SoccerShowdownPricingTests {
    /// BAR @ PSG (UCL, Oct 2026) had no DK showdown, so its single-game
    /// prices come from the soccer curve. The flat ×1.27 put Yamal at
    /// $13,100; DK's real showdowns that day topped out near $11K.
    @Test func starsCompressLikeDKShowdowns() {
        let yamal = singleGameSalary(from: 10400, league: "UCL")
        let dembele = singleGameSalary(from: 10200, league: "UCL")
        #expect((10800...11400).contains(yamal))
        #expect((10800...11300).contains(dembele))
        // Real pairs from LIV-VIL: Szoboszlai 9,500 → 11,000, Wirtz 7,800 → 10,000.
        #expect(abs(singleGameSalary(from: 9500, league: "UCL") - 11000) <= 300)
        #expect(abs(singleGameSalary(from: 7800, league: "UCL") - 10000) <= 300)
    }

    @Test func benchFloorsAtThreeThousand() {
        #expect(singleGameSalary(from: 2500, league: "EPL") == 3000)
        #expect(singleGameSalary(from: 3500, league: "WC") >= 3500)
    }

    @Test func monotoneAcrossTheRange() {
        var last = 0
        for classic in stride(from: 2500, through: 12000, by: 100) {
            let sd = singleGameSalary(from: classic, league: "UCL")
            #expect(sd >= last)
            last = sd
        }
    }

    @Test @MainActor func earlyClassicSuppliesTwoCompleteSingleGamePools() throws {
        let (games, players, board) = fixtures()
        let scope = try #require(SoccerPublishedClassicScope(boards: [board], games: games, sport: "UCL"))
        let pools = SoccerPublishedPlayerPools(players: players, scope: scope, showdown: [:]) { _, salary in Double(salary) / 1000 }
        let built = buildMultiTournamentSlate(baseID: "ucl-20990108", league: "UCL", mainSalaryCap: 50000,
            mainLineupSize: 8, mainRosterSlots: nil, isSingleGameSlate: false, includedGames: games,
            mainPlayers: pools.classic, mainWindowGameIDs: scope.mainGameIDs, mainSlateLabel: scope.mainLabel)
        #expect(built.tournaments.filter { $0.tournamentType == .main }.allSatisfy { $0.slateLabel == "Early Only Main Slate" })
        #expect(Set(built.tournaments.filter(\.isSingleGame).compactMap(\.gameID)) == ["early1", "early2"])
        #expect(built.tournaments.filter(\.isSingleGame).count == 10)
        #expect(built.singleGamePlayers["early1"]?.first?.salary == singleGameSalary(from: 8000, league: "UCL"))
        #expect(pools.showdownOnly.isEmpty)
        #expect(built.singleGamePlayers.values.flatMap { $0 }.allSatisfy { !$0.isConfirmedActive && $0.playedRecently })
    }

    @Test @MainActor func realShowdownPricesOverrideTheCurveAndStayWithinTheirGame() throws {
        let (games, players, board) = fixtures()
        let scope = try #require(SoccerPublishedClassicScope(boards: [board], games: games, sport: "UCL"))
        let prices = Dictionary(uniqueKeysWithValues: players.filter { $0.gameID == "early1" }.prefix(6).map { (RotoGrindersSalaryProvider.normalizeName($0.name), 5500) })
        let built = buildMultiTournamentSlate(baseID: "ucl-20990108", league: "UCL", mainSalaryCap: 50000,
            mainLineupSize: 8, mainRosterSlots: nil, isSingleGameSlate: false, includedGames: games,
            mainPlayers: players, perGameShowdownSalaries: ["early1": prices], mainWindowGameIDs: scope.mainGameIDs)
        #expect(built.singleGamePlayers["early1"]?.count == 6)
        #expect(built.singleGamePlayers["early1"]?.allSatisfy { $0.salary == 5500 } == true)
        let classicByID = Dictionary(uniqueKeysWithValues: players.map { ($0.id, $0.salary) })
        #expect(built.singleGamePlayers["early2"]?.allSatisfy { $0.salary == singleGameSalary(from: classicByID[$0.id]!, league: "UCL") } == true)
    }

    @Test @MainActor func showdownOnlyGamesRemainEnterableOutsideTheClassicWindow() throws {
        let (games, players, board) = fixtures()
        let scope = try #require(SoccerPublishedClassicScope(boards: [board], games: games, sport: "UCL"))
        let late = DFSSlateGame(id: "late", awayTeam: "E", homeTeam: "F", startTime: games[0].startTime.addingTimeInterval(8100))
        let extras = (1...6).map { i in DFSPlayer(id: "late-\(i)", name: "Late Athlete \(i)", team: "E", position: "MID", salary: 3500, projectedPoints: 8, gameID: "late") }
        let prices = Dictionary(uniqueKeysWithValues: extras.map { (RotoGrindersSalaryProvider.normalizeName($0.name), 4200) })
        let pools = SoccerPublishedPlayerPools(players: players + extras, scope: scope, showdown: ["late": prices]) { _, salary in Double(salary) / 1000 }
        #expect(pools.classic.allSatisfy { $0.gameID != "late" })
        #expect(pools.showdownOnly.count == 6)
        let built = buildMultiTournamentSlate(baseID: "ucl-20990108", league: "UCL", mainSalaryCap: 50000,
            mainLineupSize: 8, mainRosterSlots: nil, isSingleGameSlate: false, includedGames: games + [late],
            mainPlayers: pools.classic, perGameShowdownSalaries: ["late": prices], mainWindowGameIDs: scope.mainGameIDs, showdownOnlyPlayers: pools.showdownOnly)
        #expect(built.singleGamePlayers["late"]?.count == 6)
        #expect(built.singleGamePlayers["late"]?.allSatisfy { $0.salary == 4200 } == true)
        #expect(built.tournaments.filter { $0.gameID == "late" }.count == 5)
    }

    @Test @MainActor func standaloneShowdownDoesNotCreateAnUnpricedClassic() {
        let (games, players, _) = fixtures()
        let oneGamePlayers = players.filter { $0.gameID == "early1" }
        let prices = Dictionary(uniqueKeysWithValues: oneGamePlayers.map { (RotoGrindersSalaryProvider.normalizeName($0.name), 5000) })
        let pools = SoccerPublishedPlayerPools(players: oneGamePlayers, scope: nil, showdown: ["early1": prices]) { _, _ in 10 }
        let built = buildMultiTournamentSlate(baseID: "ucl-20990108", league: "UCL", mainSalaryCap: 50000,
            mainLineupSize: 8, mainRosterSlots: nil, isSingleGameSlate: true, includedGames: [games[0]],
            mainPlayers: pools.classic, perGameShowdownSalaries: ["early1": prices], buildMainSlate: false, showdownOnlyPlayers: pools.showdownOnly)
        #expect(pools.classic.isEmpty)
        #expect(built.tournaments.count == 5 && built.tournaments.allSatisfy(\.isSingleGame))
        #expect(built.singleGamePlayers["early1"]?.allSatisfy { $0.salary == 5000 } == true)
    }

    @Test @MainActor func addingALaterBoardKeepsTheEarlyContestsIdentityAndScope() throws {
        let (earlyGames, players, earlyBoard) = fixtures()
        let laterGames = (1...3).map { i in DFSSlateGame(id: "late-\(i)", awayTeam: "X\(i)", homeTeam: "Y\(i)", startTime: earlyGames[0].startTime.addingTimeInterval(8100)) }
        let laterBoard = RotoGrindersSalaryProvider.DKClassicSlate(id: "later", name: "UCL", start: laterGames[0].startTime,
            games: laterGames.map { ($0.awayTeam, $0.homeTeam, $0.startTime) }, salaries: ["late player": 4000])
        let before = try #require(SoccerPublishedClassicScope(boards: [earlyBoard], games: earlyGames, sport: "UCL"))
        let after = try #require(SoccerPublishedClassicScope(boards: [earlyBoard, laterBoard], games: earlyGames + laterGames, sport: "UCL"))
        let initial = buildMultiTournamentSlate(baseID: "ucl-20990108", league: "UCL", mainSalaryCap: 50000,
            mainLineupSize: 8, mainRosterSlots: nil, isSingleGameSlate: false, includedGames: earlyGames, mainPlayers: players,
            mainWindowGameIDs: before.mainGameIDs, mainSlateToken: before.mainToken)
        let refreshed = buildMultiTournamentSlate(baseID: "ucl-20990108", league: "UCL", mainSalaryCap: 50000,
            mainLineupSize: 8, mainRosterSlots: nil, isSingleGameSlate: false, includedGames: earlyGames + laterGames, mainPlayers: players,
            mainWindowGameIDs: after.mainGameIDs, windowSlates: after.windows, mainSlateToken: after.mainToken)
        let earlyID = "ucl-20990108-dk-155764-2000"
        #expect(initial.tournaments.contains { $0.id == earlyID })
        #expect(refreshed.tournaments.first { $0.id == earlyID }?.windowGameIDs == before.mainGameIDs)
        #expect(refreshed.tournaments.contains { $0.id == "ucl-20990108-dk-later-2000" })
    }

    @MainActor private func fixtures() -> ([DFSSlateGame], [DFSPlayer], RotoGrindersSalaryProvider.DKClassicSlate) {
        let start = DFSSlateDateScope.parseInstant("2099-01-08T17:45:00Z")!
        let games: [DFSSlateGame] = [.init(id: "early1", awayTeam: "A", homeTeam: "B", startTime: start), .init(id: "early2", awayTeam: "C", homeTeam: "D", startTime: start)]
        let players: [DFSPlayer] = games.enumerated().flatMap { index, game in
            (1...8).map { i in
                DFSPlayer(id: "p\(index)-\(i)", name: "Squad\(index) Athlete \(i)", team: game.awayTeam, position: "MID",
                          salary: i == 1 ? 8000 : 3500, projectedPoints: 20, gameID: game.id, isConfirmedActive: false)
            }
        }
        let prices = Dictionary(uniqueKeysWithValues: players.map { (RotoGrindersSalaryProvider.normalizeName($0.name), $0.salary) })
        let board = RotoGrindersSalaryProvider.DKClassicSlate(id: "155764", name: "2026-11-04 12:45pm (UCL Early)", start: start,
            games: games.map { ($0.awayTeam, $0.homeTeam, $0.startTime) }, salaries: prices)
        return (games, players, board)
    }

}
