import Testing
@testable import DuelFantasy

@MainActor struct DFSOwnershipTests {
    @Test func captainOwnershipUsesWholeFieldRatherThanOnlyPlayersOwners() throws {
        var field = DFSOwnershipCounter(hasMVP: true)
        for lineup in [["henry", "washington", "strange"], ["henry", "washington", "strange"],
                       ["washington", "henry", "strange"], ["strange", "washington", "thomas"]] {
            field.record(lineup: lineup)
        }
        let henry = try #require(field.ownership(for: "henry"))
        #expect(henry.total == 75 && henry.mvp == 50) // 2/4 entries, not 2/3 owners
        #expect(field.ownership(for: "washington") == .init(total: 100, mvp: 25))
        #expect(field.ownership(for: "strange") == .init(total: 100, mvp: 25))
        #expect(field.ownership(for: "thomas") == .init(total: 25, mvp: 0))
        #expect(field.ownership(for: "unowned") == .init(total: 0, mvp: 0))
    }

    @Test func captainSlotCountsOnceAndCanonicalAliasesDoNotInflateOwnership() {
        var field = DFSOwnershipCounter(hasMVP: true)
        let first = dfsOwnershipNameKey("Derrick Henry")
        let alias = dfsOwnershipNameKey("Derrick A. Henry Jr.")
        #expect(first == alias)
        field.record(lineup: [first, alias, "parker"])
        field.record(lineup: ["parker", alias])
        #expect(field.ownership(for: first) == .init(total: 100, mvp: 50))
        #expect(field.ownership(for: "parker") == .init(total: 100, mvp: 50))
    }

    @Test func mainSlatesNeverTreatFirstPositionAsAnMVP() throws {
        var field = DFSOwnershipCounter(hasMVP: false)
        field.record(lineup: ["quarterback", "running-back"])
        let own = try #require(field.ownership(for: "quarterback"))
        #expect(own.total == 100 && own.mvp == nil)
        #expect(own.text == "100%")
        #expect(own.accessibilityLabel == "100 percent total ownership")
    }

    @Test func emptyFieldsStayUnknownAndBlankEntriesCannotInflatePercentages() {
        var field = DFSOwnershipCounter(hasMVP: true)
        #expect(field.ownership(for: "henry") == nil)
        field.record(lineup: ["henry", "parker"])
        field.record(lineup: [])
        #expect(field.ownership(for: "henry") == .init(total: 50, mvp: 50))
    }

    @Test func oneEntryInTwoThousandNeverDisplaysAsUnowned() throws {
        var field = DFSOwnershipCounter(hasMVP: true)
        field.record(lineup: ["starter", "other"])
        for _ in 1..<2_000 { field.record(lineup: ["other", "teammate"]) }
        let starter = try #require(field.ownership(for: "starter"))
        #expect(starter.text == "0.05% · 0.05% MVP")
        #expect(starter.accessibilityLabel == "0.05 percent total ownership, 0.05 percent MVP ownership")
        #expect(DFSPlayerOwnership(total: starter.total, mvp: nil).text == "0.05%")
        #expect(field.ownership(for: "teammate")?.text == "100% · 0% MVP")
        #expect(field.ownership(for: "absent")?.text == "0% · 0% MVP")
        #expect(DFSPlayerOwnership(total: 0.4, mvp: 0.001).text == "0.4% · <0.01% MVP")
    }

    @Test func bothPercentagesAreLabeledClearlyForSightAndVoiceOver() {
        let own = DFSPlayerOwnership(total: 46.1, mvp: 11.8)
        #expect(own.text == "46% · 12% MVP")
        #expect(own.accessibilityLabel == "46 percent total ownership, 12 percent MVP ownership")
        #expect(DFSPlayerOwnership(total: 99.9, mvp: 0).text == "100% · 0% MVP")
    }

    @Test func optimalLineupMatchesFieldIDsAndAliasesAndShowsTrueZero() {
        let player = DFSPlayer(id: "nfl-1", name: "Derrick Henry", team: "BAL", position: "RB",
                               salary: 10200, projectedPoints: 22)
        let undrafted = DFSPlayer(id: "nfl-2", name: "Sean Tucker", team: "TB", position: "RB",
                                  salary: 5900, projectedPoints: 12)
        let alias = dfsOwnershipNameKey("Derrick A. Henry Jr.")
        var counts = DFSOwnershipCounter(hasMVP: true)
        counts.record(lineup: [alias, "other"])
        counts.record(lineup: ["other", alias])
        for _ in 0..<1998 { counts.record(lineup: ["other", "third"]) }
        let ownership = DFSFieldOwnership(tournamentID: "showdown", counter: counts,
                                          nameKeyByID: ["nfl-dk-henry": alias])
        #expect(ownership.ownership(for: player, in: "showdown") == ownership["nfl-dk-henry"])
        #expect(ownership.ownership(for: player, in: "showdown")?.text == "0.1% · 0.05% MVP")
        #expect(ownership.ownership(for: undrafted, in: "showdown")?.text == "0% · 0% MVP")
        #expect(ownership.ownership(for: player, in: "other-contest") == nil)
    }

    @Test func optimalLineupUsesSavedIdentityAndWaitsForFieldData() {
        let player = DFSPlayer(id: "nfl-3", name: "Carolina Panthers", team: "CAR", position: "DST",
                               salary: 2600, projectedPoints: 6)
        var counts = DFSOwnershipCounter(hasMVP: false)
        let loading = DFSFieldOwnership(tournamentID: "main", counter: counts, nameKeyByID: [:])
        #expect(loading.ownership(for: player, in: "main") == nil)
        counts.record(lineup: ["carolina dst"])
        counts.record(lineup: ["other"])
        let field = DFSFieldOwnership(tournamentID: "main", counter: counts, nameKeyByID: [player.id: "carolina dst"])
        #expect(field.ownership(for: player, in: "main")?.text == "50%")
    }
}
