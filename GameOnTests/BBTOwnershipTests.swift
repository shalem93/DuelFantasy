import Foundation
import Testing
@testable import DuelFantasy

@Suite(.serialized)
@MainActor
struct BBTOwnershipTests {
    private func entry(_ id: String, players: [String], bot: Bool = false, user: String = "same-user") -> BBTEntry {
        BBTEntry(id: id, userID: bot ? nil : user, entryName: id, entryNumber: 1,
                 picks: players.map { BBTPick(playerID: $0, name: $0, team: "NE", position: "QB", price: 2) },
                 isBot: bot, isCurrentUser: !bot)
    }

    @Test func usesAllRostersAndCountsEachEntryFromTheSameUser() {
        let ownership = BBTFieldOwnership(entries: [
            entry("human-1", players: ["maye", "young"]),
            entry("human-2", players: ["young"]),
            entry("bot-1", players: ["maye"], bot: true),
            entry("bot-2", players: ["other"], bot: true)
        ])
        #expect(ownership.entryCount == 4)
        #expect(ownership.percentage(for: "maye") == 50)
        #expect(ownership.percentage(for: "young") == 50)
        #expect(ownership.percentage(for: "other") == 25)
        #expect(ownership.percentage(for: "missing") == 0)
    }

    @Test func duplicateRowsAndDuplicatePicksCannotInflateOwnership() {
        let repeated = entry("one", players: ["maye", "maye"])
        let ownership = BBTFieldOwnership(entries: [repeated, repeated, entry("two", players: ["other"], bot: true)])
        #expect(ownership.entryCount == 2)
        #expect(ownership.percentage(for: "maye") == 50)
    }

    @Test func rareAndAlmostUniversalPicksDoNotRoundToZeroOrOneHundred() {
        var entries = (0..<5000).map { entry("bot-\($0)", players: ["common", "universal"], bot: true) }
        entries.append(entry("human", players: ["rare", "universal"]))
        let ownership = BBTFieldOwnership(entries: entries)
        #expect(ownership.label(for: "rare") == "<0.1%")
        #expect(ownership.label(for: "common") == "99.9%")
        #expect(ownership.label(for: "universal") == "100%")
        #expect(BBTFieldOwnership(entries: []).percentage(for: "unknown") == nil)
    }

    @Test func crossingLockRequiresRefreshingTheHumanEntrySnapshot() {
        let vm = BestBallTournamentViewModel()
        vm.tournament = BBTTournamentRecord(id: BBTConfig.nfl.tournamentID, title: "Test", season: 2026, status: "open", lockTime: .distantFuture)
        vm.userEntries = [entry("human", players: ["maye"])]
        vm.tournament = BBTTournamentRecord(id: BBTConfig.nfl.tournamentID, title: "Test", season: 2026, status: "live", lockTime: .distantPast)
        vm.bots = [entry("bot", players: ["other"], bot: true)]
        #expect(!vm.ownershipAvailable)
        vm.userEntries.append(entry("late-entry", players: ["maye"]))
        #expect(vm.ownershipLabel(for: "maye") == "66.7%")
    }

    @Test func viewModelHidesPartialFieldThenUpdatesWhenEitherRosterSourceChanges() {
        let vm = BestBallTournamentViewModel()
        vm.tournament = BBTTournamentRecord(id: BBTConfig.nfl.tournamentID, title: "Test", season: 2026, status: "live", lockTime: .distantPast)
        vm.userEntries = [entry("human", players: ["maye"])]
        #expect(vm.ownershipLabel(for: "maye") == nil)
        vm.bots = [entry("bot", players: ["other"], bot: true)]
        #expect(vm.ownershipLabel(for: "maye") == "50.0%")
        vm.bots = [entry("bot", players: ["maye"], bot: true)]
        #expect(vm.ownershipLabel(for: "maye") == "100%")
        vm.userEntries.append(entry("human-2", players: ["other"]))
        #expect(vm.ownershipLabel(for: "maye") == "66.7%")
        // Scoring / leaderboard pagination never changes ownership.
        vm.standings = []
        vm.weekPoints = [1: ["maye": 999]]
        #expect(vm.ownershipLabel(for: "maye") == "66.7%")
        vm.tournament = BBTTournamentRecord(id: BBTConfig.nfl.tournamentID, title: "Test", season: 2026, status: "open", lockTime: .distantFuture)
        #expect(vm.ownershipLabel(for: "maye") == nil)
    }
}
