import Foundation
import Testing
@testable import DuelFantasy

/// A DK-style window slate ("Early Only" / "Afternoon Only" / "Night Only")
/// is a multi-game slate. One game belongs in its showdown, not in a
/// 10-man classic drawn from two teams.
struct DFSWindowSlateTests {
    private func game(_ id: String, hourET: Int) -> DFSSlateGame {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        let start = cal.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: hourET, minute: 5))!
        return DFSSlateGame(id: id, awayTeam: "A\(id)", homeTeam: "H\(id)", startTime: start)
    }

    private func players(forGames ids: [String], per: Int = 14) -> [DFSPlayer] {
        ids.flatMap { gid in
            (0..<per).map { i in
                DFSPlayer(id: "\(gid)-p\(i)", name: "P\(gid)\(i)", team: "A\(gid)",
                          position: ["P", "C", "1B", "2B", "3B", "SS", "OF"][i % 7],
                          salary: 4000, projectedPoints: 8, gameID: gid)
            }
        }
    }

    private func windowTournaments(windowGameIDs: [String], allGameIDs: [String]) -> [DFSTournament] {
        let games = allGameIDs.map { game($0, hourET: 13) }
        let (tournaments, _) = buildMultiTournamentSlate(
            baseID: "mlb-20260922",
            league: "MLB",
            mainSalaryCap: 50000,
            mainLineupSize: 10,
            mainRosterSlots: ["P", "P", "C", "1B", "2B", "3B", "SS", "OF", "OF", "OF"],
            isSingleGameSlate: false,
            includedGames: games,
            mainPlayers: players(forGames: allGameIDs),
            windowSlates: [DFSWindowSlate(token: "early", title: "Early Only", gameIDs: windowGameIDs)]
        )
        return tournaments.filter { $0.id.contains("-early-") }
    }

    @Test func aSingleGameWindowProducesNoWindowSlate() {
        // One 12:35 became a full "Early Only" board: a lone game prices
        // ~18 players, so the old player-count check passed it.
        #expect(windowTournaments(windowGameIDs: ["g1"], allGameIDs: ["g1", "g2", "g3"]).isEmpty)
    }

    @Test func twoGamesStillMakeAWindowSlate() {
        let built = windowTournaments(windowGameIDs: ["g1", "g2"], allGameIDs: ["g1", "g2", "g3"])
        #expect(!built.isEmpty)
        #expect(built.allSatisfy { $0.windowGameIDs.map(Set.init) == Set(["g1", "g2"]) })
        #expect(built.allSatisfy { $0.title.hasPrefix("Early Only") })
    }
}
