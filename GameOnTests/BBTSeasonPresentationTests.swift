import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct BBTSeasonPresentationTests {
    @Test func seasonPlayerTotalsPreserveNegativeWeeksAndMissingAppearances() {
        let totals = BBTSeasonStyle.playerTotals([1: ["qb": 12, "rb": 5], 2: ["qb": -2], 3: ["rb": 21]])
        #expect(totals["qb"] == 10)
        #expect(totals["rb"] == 26)
        #expect(totals["unplayed"] == nil)
        #expect(BBTSeasonStyle.playerTotals([:]).isEmpty)
    }

    @Test func rosterPreviewFeaturesActualContributorsWithoutChangingTheRoster() {
        let picks = [BBTPick(playerID: "expensive", name: "Star", team: "A", position: "G", price: 60),
                     BBTPick(playerID: "contributor", name: "Value", team: "B", position: "F", price: 3)]
        #expect(BBTSeasonStyle.featuredPicks(picks, totals: ["expensive": 20, "contributor": 45]).map(\.playerID) == ["contributor", "expensive"])
        #expect(BBTSeasonStyle.featuredPicks(picks, totals: [:]).map(\.playerID) == ["expensive", "contributor"])
        #expect(picks.map(\.playerID) == ["expensive", "contributor"])
    }
    @Test func stoppingLivePollingDoesNotRefreshOrClearTheVisibleStanding() async throws {
        let vm = BestBallTournamentViewModel(config: .nfl)
        let entry = BBTEntry(id: "cached", userID: "user", entryName: "Cached team", entryNumber: 1, picks: [], isBot: false, isCurrentUser: true)
        vm.userEntries = [entry]
        vm.standings = [BBTStanding(entry: entry, totalPoints: 1054.9, weeklyPoints: [1: 1054.9], rank: 84)]
        vm.startLivePolling()
        await Task.yield()
        vm.stopLivePolling()
        try await Task.sleep(for: .milliseconds(50))
        #expect(vm.standings.first?.totalPoints == 1054.9)
        #expect(vm.standings.first?.rank == 84)
    }

}
