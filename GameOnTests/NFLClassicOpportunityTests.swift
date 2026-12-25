import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct NFLClassicOpportunityTests {
    private let kickoff = Date(timeIntervalSince1970: 1_798_900_000)
    private func back(_ id: String, depth: Int?, salary: Int = 4200, projection: Double = 4.8,
                      injury: String? = nil, team: String = "TB", game: String = "game") -> DFSPlayer {
        DFSPlayer(id: id, name: id, team: team, position: "RB", salary: salary, projectedPoints: projection,
                  gameID: game, injuryStatus: injury, nflDepthRank: depth)
    }

    private func floors(_ players: [DFSPlayer], signals: [String: DFSPregameSignal] = [:], locked: Bool = false) -> [String: Double] {
        let games = [DFSSlateGame(id: "game", awayTeam: "NO", homeTeam: "TB", startTime: kickoff)]
        let now = kickoff.addingTimeInterval(locked ? 60 : -60)
        let adjusted = DFSPregameProjection.applying(to: players, signals: signals, games: games, sport: "NFL", now: now)
        return NFLDFSBotPolicy.leadBackFloors(original: players, adjusted: adjusted, games: games,
            startedGameIDs: locked ? ["game"] : [], signals: signals, now: now)
    }

    @Test func staleChartUsesOnlyPregameScratchesAndKeepsTheOriginalEstimate() {
        let first = back("first", depth: 1, salary: 7600, projection: 18.6)
        let next = back("next", depth: 2)
        let third = back("third", depth: 3)
        let scratch = DFSPregameSignal(projection: 0, out: true, starter: false, battingOrder: nil,
                                      observedAt: kickoff.addingTimeInterval(-300), gameID: "game", sources: ["board"])
        let pool = [first, next, third]
        #expect(floors(pool).isEmpty)
        #expect(floors([first, third], signals: ["first": scratch]).isEmpty)
        let result = floors(pool, signals: ["first": scratch], locked: true)
        #expect(result.count == 1 && result["next"] == 18.6 * 0.8)
        #expect(floors(pool, signals: ["first": scratch, "next": scratch])["third"] != nil)
        #expect(next.projectedPoints == 4.8 && next.salary == 4200 && next.nflDepthRank == 2)
        var inactive = first
        inactive.injuryStatus = "O"
        #expect(floors([inactive, next])["next"] != nil)
        #expect(floors([inactive, next], locked: true).isEmpty)
        let late = DFSPregameSignal(projection: 0, out: true, starter: false, battingOrder: nil,
                                    observedAt: kickoff, gameID: "game", sources: ["board"])
        #expect(floors([inactive, next], signals: ["first": late], locked: true).isEmpty)
        let cleared = DFSPregameSignal(projection: 16, out: false, starter: true, battingOrder: nil,
                                       observedAt: kickoff.addingTimeInterval(-120), gameID: "game", sources: ["board"])
        #expect(floors([inactive, next], signals: ["first": cleared]).isEmpty)
    }

    @Test func missingDepthBenchInjuriesAndOtherBackfieldsCannotManufactureValue() {
        let out = back("out", depth: 0, salary: 7600, projection: 18.6, injury: "O")
        let next = back("next", depth: 1)
        #expect(floors([out, next])["next"] != nil)
        #expect(floors([out, back("other", depth: 1, team: "NO")]).isEmpty)
        #expect(floors([out, back("other", depth: 1, game: "other")]).isEmpty)
        #expect(floors([out, back("unknown", depth: nil)]).isEmpty)
        #expect(floors([out, back("offChart", depth: 0)]).isEmpty)
        #expect(floors([out, back("hurt", depth: 1, injury: "IR")]).isEmpty)
        #expect(floors([out, back("questionable", depth: 1, injury: "Q")]).isEmpty)
        #expect(floors([out, next, back("ambiguous", depth: 1)]).isEmpty)
        #expect(floors([next, back("bench", depth: 2, salary: 7000, projection: 14, injury: "O")]).isEmpty)
        #expect(floors([next, back("reserve", depth: 0, salary: 4000, injury: "IR")]).isEmpty)
    }

    // Anonymous pregame prices, depth and estimates from the 11-game Dec 20
    // Main. TB's two scratches were already removed from the ranked chart.
    @Test func discountedLeadBackGetsRealExposureOnSundayMain() async throws {
        let url = try #require(Bundle(for: NFLClassicBundle.self).url(forResource: "nfl-main-20261220", withExtension: "csv"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").dropFirst()
        let pool: [DFSPlayer] = try rows.enumerated().map { i, row in
            let fields = row.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            let id = "player-\(i)"
            return DFSPlayer(id: id, name: id, team: fields[0], position: fields[1],
                             salary: try #require(Int(fields[2])), projectedPoints: try #require(Double(fields[3])),
                             gameID: fields[6], injuryStatus: fields[5].isEmpty ? nil : fields[5], nflDepthRank: Int(fields[4]))
        }
        let tucker = try #require(pool.first { $0.team == "TB" && $0.position == "RB" && $0.salary == 4200 })
        #expect(tucker.nflDepthRank == 1 && tucker.projectedPoints == 4.8)
        let vm = DFSViewModel(sport: "NFL")
        let start = try #require(ISO8601DateFormatter().date(from: "2026-12-20T18:00:00Z"))
        vm.slateGames = Dictionary(grouping: pool, by: { $0.gameID! }).map { id, group in
            let teams = Set(group.map(\.team)).sorted()
            return DFSSlateGame(id: id, awayTeam: teams[0], homeTeam: teams[1], startTime: start)
        }
        let slots = ["QB","RB","RB","WR","WR","WR","TE","FLEX","DST"]
        let field = await vm.generateBotLineupsOffMain(count: 2000, from: pool, salaryCap: 50000, lineupSize: 9, rosterSlots: slots)
        let picks = field.filter { $0.contains(tucker.id) }.count
        print("NFL Main lead back selected in \(picks)/\(field.count) drafts")
        #expect(field.count == 2000)
        #expect(picks > 200)
        let byID = Dictionary(uniqueKeysWithValues: pool.map { ($0.id, $0) })
        #expect(field.allSatisfy { ids in
            let players = ids.compactMap { byID[$0] }
            return players.count == slots.count && Set(ids).count == slots.count
                && players.reduce(0) { $0 + $1.salary } <= 50000
                && zip(players, slots).allSatisfy { player, slot in
                    !NFLDFSBotPolicy.isUnavailable(player.injuryStatus ?? "")
                        && DFSBotGenerator.playerMatchesSlot(player, slot: slot, sport: "NFL")
                }
        })
    }
}

private final class NFLClassicBundle: NSObject {}
