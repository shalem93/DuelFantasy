import Testing
@testable import DuelFantasy

struct BestBallRosterStatsTests {
    @Test func basketballKeepsDefenseWithTheCoreBoxScore() {
        for sport in ["NBA", "NCAAB"] {
            let pages = BestBallRosterStats.pages(sport: sport)
            #expect(pages[0] == ["PTS", "REB", "AST", "STL", "BLK"])
            #expect(pages[1] == ["3PM", "TO", "DD", "TD"])
        }
    }

    @Test func everyStatRemainsReachableWithoutOverlappingPages() {
        for sport in ["NBA", "NCAAB", "NFL", "CFB", "MLB", "NHL", "EPL"] {
            for position in ["QB", "RB", "WR", "TE"] {
                for pitcher in [false, true] {
                    let pages = BestBallRosterStats.pages(sport: sport, position: position, isPitcher: pitcher)
                    let labels = pages.flatMap { $0 }
                    #expect(Set(labels) == Set(BestBallLineupConfig.statLabels(for: sport, isPitcher: pitcher)))
                    #expect(Set(labels).count == labels.count)
                    #expect(pages.allSatisfy { !$0.isEmpty && $0.count <= 5 })
                }
            }
        }
    }

    @Test func footballPrioritizesEachPositionsUsefulStats() {
        for sport in ["NFL", "CFB"] {
            #expect(BestBallRosterStats.pages(sport: sport, position: "QB")[0] == ["PYDS", "PTD", "INT", "CAR", "RYDS"])
            #expect(BestBallRosterStats.pages(sport: sport, position: "RB")[0] == ["CAR", "RYDS", "RTD", "REC", "RECYDS"])
            #expect(BestBallRosterStats.pages(sport: sport, position: "WR")[0] == ["REC", "RECYDS", "RECTD", "RYDS", "RTD"])
        }
    }
}
