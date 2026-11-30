import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct PickemGameLinesTests {
    private let gameID = "espn-basketball_nba-401910046"

    private func match(_ suffix: String = "", state: String = "pre", options: [PickOption] = []) -> Match {
        Match(id: gameID + suffix, league: "NBA", awayTeam: "Minnesota Timberwolves", homeTeam: "Sacramento Kings",
              startsAt: .distantFuture, state: state, statusDetail: "", awayScore: nil, homeScore: nil, options: options)
    }

    private func total(_ line: String, overGain: Int = 10) -> Match {
        match("|tot|\(line)", options: [
            PickOption(team: "Over \(line)", gainRR: overGain, lossRR: 10),
            PickOption(team: "Under \(line)", gainRR: 10, lossRR: 10)
        ])
    }

    @Test func freshOffersReplaceEarlierNumbersAndSurvivePartialRefresh() throws {
        let game = match()
        let oldTotal = total("217.5")
        let newTotal = total("220.5")
        let oldMargin = match("|sprd|9.5")
        let newMargin = match("|sprd|8.5")
        let halfTotal = match("|h1tot|109.5")
        let teamTotal = match("|ttot|23|111.5")
        let prop = match("|prop|123|points|20.5")
        let otherGameTotal = Match(id: "espn-basketball_nba-456|tot|217.5", league: game.league,
                                   awayTeam: game.awayTeam, homeTeam: game.homeTeam, startsAt: game.startsAt,
                                   state: "pre", statusDetail: "", awayScore: nil, homeScore: nil, options: [])
        let merged = PickemGameLine.merge(existing: [game, oldTotal, oldMargin, halfTotal, teamTotal, prop, otherGameTotal],
                                         fetched: [game, newTotal, newMargin])
        #expect(Set(merged.keys) == Set([game, newTotal, newMargin, halfTotal, teamTotal, prop, otherGameTotal].map(\.id)))

        let partial = PickemGameLine.merge(existing: Array(merged.values), fetched: [game])
        let rows = PickemGameLine.rows(for: game, current: Array(partial.values), saved: [:])
        #expect(Set(rows.map(\.id)) == Set([newMargin, newTotal, halfTotal, teamTotal].map(\.id)))
    }

    @Test func aSavedTotalKeepsItsExactNumberAndRRWhenTheOfferMoves() throws {
        let game = match(state: "in")
        let oldTotal = total("217.5")
        let newTotal = total("220.5")
        let accepted = PickOption(team: "Over 217.5", gainRR: 12, lossRR: 11)

        let rows = PickemGameLine.rows(for: game, current: [newTotal], saved: [oldTotal.id: accepted])
        let row = try #require(rows.first)
        #expect(rows.count == 1)
        #expect(row.id == oldTotal.id)
        #expect(row.isLocked)
        #expect(row.options.map(\.team) == [accepted.team])
        #expect(row.options.first?.gainRR == 12)
        #expect(row.options.first?.lossRR == 11)

        let afterRemoval = PickemGameLine.rows(for: match(), current: [newTotal], saved: [:])
        #expect(afterRemoval.map(\.id) == [newTotal.id])
        #expect(afterRemoval.first?.options.map(\.team) == ["Over 220.5", "Under 220.5"])
    }

    @Test func aRefreshUpdatesSameNumberPricingWhilePreservingTheAcceptedPrice() throws {
        let game = match()
        let oldOffer = total("220.5", overGain: 12)
        let newOffer = total("220.5", overGain: 9)
        let merged = PickemGameLine.merge(existing: [oldOffer], fetched: [newOffer])
        let accepted = try #require(oldOffer.options.first)
        #expect(merged[newOffer.id]?.options.first?.gainRR == 9)

        let rows = PickemGameLine.rows(for: game, current: Array(merged.values), saved: [oldOffer.id: accepted])
        #expect(rows.map(\.id) == [newOffer.id])
        #expect(rows.first?.options.map(\.gainRR) == [12, 10])
    }
}
