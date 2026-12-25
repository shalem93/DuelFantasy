import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct NFLShowdownOpportunityTests {
    // Houston at Philadelphia. Only pregame inputs, including the board's
    // 3.3 FPPG for the new RB1. No results, ownership or player identities.
    private static func board() throws -> (pool: [DFSPlayer], game: DFSSlateGame, signals: [String: DFSPregameSignal]) {
        let url = try #require(Bundle(for: ShowdownFixture.self).url(forResource: "nfl-showdown-20261224", withExtension: "csv"))
        let start = try #require(ISO8601DateFormatter().date(from: "2026-12-25T01:15:00Z"))
        let game = DFSSlateGame(id: "game", awayTeam: "HOU", homeTeam: "PHI", startTime: start)
        var signals: [String: DFSPregameSignal] = [:]
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").dropFirst()
        let pool = try rows.enumerated().map { i, row in
            let f = row.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            let id = "p\(i)"
            if let projection = Double(f[6]) {
                signals[id] = DFSPregameSignal(projection: projection, out: f[7] == "1", starter: false,
                    battingOrder: nil, observedAt: start.addingTimeInterval(-5100), gameID: game.id, sources: ["board"])
            }
            return DFSPlayer(id: id, name: id, team: f[0], position: f[1], salary: try #require(Int(f[2])),
                             projectedPoints: try #require(Double(f[3])), gameID: game.id,
                             injuryStatus: f[5].isEmpty ? nil : f[5], nflDepthRank: Int(f[4]))
        }
        return (pool, game, signals)
    }

    @Test func fullFieldRecognizesThePromotedBackBeforeTheFeedArrives() async throws {
        let (pool, game, _) = try Self.board()
        let lead = try #require(pool.first { $0.team == "PHI" && $0.position == "RB" && $0.nflDepthRank == 1 })
        let vm = DFSViewModel(sport: "NFL")
        vm.slateGames = [game]
        let field = await vm.generateBotLineupsOffMain(count: 2000, from: pool, salaryCap: 50000, lineupSize: 6,
            rosterSlots: ["MVP", "FLEX", "FLEX", "FLEX", "FLEX", "FLEX"], isSingleGame: true)
        let picks = field.filter { $0.contains(lead.id) }.count
        print("NFL showdown RB1 in \(picks)/\(field.count) entries before the feed")
        #expect(field.count == 2000)
        #expect((750...1250).contains(picks))
        #expect(Set(field.map { $0.sorted() }).count > 1000)
    }

    @Test func leadBackSurvivesTheSixPointTrimAndDraftsAtStarterRates() async throws {
        let (pool, game, signals) = try Self.board()
        let lead = try #require(pool.first { $0.team == "PHI" && $0.position == "RB" && $0.nflDepthRank == 1 })
        #expect(lead.salary == 7600 && signals[lead.id]?.projection == 3.3)
        let adjusted = DFSPregameProjection.applying(to: pool, signals: signals, games: [game], sport: "NFL", now: game.startTime)
        let floors = NFLDFSBotPolicy.leadBackFloors(original: pool, adjusted: adjusted, games: [game],
            startedGameIDs: [game.id], signals: signals, isSingleGame: true, now: game.startTime)
        #expect(floors == [lead.id: 10])
        let generator = DFSBotGenerator(sport: "NFL", activeTournamentID: "test", poolRevision: 1,
            slateGames: [game], startedGameIDs: [game.id], poolsCache: DFSBotGenPoolsCache(), pregameSignals: signals)
        let field = await Task.detached {
            (0..<2000).map { _ in
                generator.generateBotLineup(from: pool, salaryCap: 50000, lineupSize: 6,
                    rosterSlots: ["MVP", "FLEX", "FLEX", "FLEX", "FLEX", "FLEX"], isSingleGame: true)
            }
        }.value
        let picks = field.filter { $0.contains(lead.id) }.count
        print("NFL showdown RB1 in \(picks)/\(field.count) drafts")
        // Individual drafts precede the field's duplicate rerolls. Allow
        // variance, but catch both exclusion and near-automatic upgrades.
        #expect((800...1400).contains(picks))
        #expect(Set(field.map { $0.sorted() }).count > 500)
        let salaries = Dictionary(uniqueKeysWithValues: pool.map { ($0.id, $0.salary) })
        #expect(field.allSatisfy { ids in
            DFSLineupBudget.isValid(playerIDs: ids, salaries: salaries, salaryCap: 50000, lineupSize: 6, isSingleGame: true)
                && ids.allSatisfy { signals[$0]?.out != true }
        })
    }
}

private final class ShowdownFixture: NSObject {}
