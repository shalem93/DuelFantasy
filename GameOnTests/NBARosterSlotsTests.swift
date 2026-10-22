import Foundation
import Testing
@testable import DuelFantasy

struct NBARosterSlotsTests {
    @Test func dkComboPositionsFitTheirSlots() {
        #expect(NBARosterSlots.fits("PG/SF", slot: "PG"))
        #expect(NBARosterSlots.fits("PG/SF", slot: "SF"))
        #expect(NBARosterSlots.fits("PG/SF", slot: "G"))
        #expect(NBARosterSlots.fits("PG/SF", slot: "F"))
        #expect(!NBARosterSlots.fits("PG/SF", slot: "C"))
        #expect(NBARosterSlots.fits("PF/C", slot: "C"))
        #expect(!NBARosterSlots.fits("C", slot: "F"))
        #expect(NBARosterSlots.fits("C", slot: "UTIL"))
        // ESPN's bare G / F (live box scores) cover both halves.
        #expect(NBARosterSlots.fits("G", slot: "SG"))
        #expect(NBARosterSlots.fits("F", slot: "PF"))
        #expect(!NBARosterSlots.fits("G", slot: "SF"))
        #expect(NBARosterSlots.dkPosition(dk: nil, espn: "G") == "PG/SG")
        #expect(NBARosterSlots.dkPosition(dk: "SG/SF", espn: "G") == "SG/SF")
    }

    /// First-fit parked the PG/SF at PG, so a second pure PG had nowhere to
    /// go once G and UTIL were taken, even though SF was open.
    @Test func matcherSlidesComboPlayersAside() {
        let positions = ["PG/SF", "PG", "PG", "PG", "C"]
        let owner = DFSSlotMatcher.match(playerCount: positions.count, slots: NBARosterSlots.classic) {
            NBARosterSlots.fits(positions[$0], slot: $1)
        }
        #expect(owner.compactMap { $0 }.count == positions.count)
        let slotOf = Dictionary(uniqueKeysWithValues: owner.enumerated().compactMap { i, p in p.map { ($0, NBARosterSlots.classic[i]) } })
        #expect(slotOf[0] == "SF")
        #expect(slotOf[4] == "C")
    }

    @Test func matcherKeepsPickOrderInOpenSlots() {
        let slots = ["CPT", "FLEX", "FLEX", "FLEX", "FLEX", "FLEX"]
        let owner = DFSSlotMatcher.match(playerCount: 4, slots: slots) { _, _ in true }
        #expect(owner == [0, 1, 2, 3, nil, nil])
    }

    @Test func matcherRejectsAnImpossibleLineup() {
        let positions = ["C", "C", "C"]   // C + UTIL only
        let owner = DFSSlotMatcher.match(playerCount: 3, slots: NBARosterSlots.classic) {
            NBARosterSlots.fits(positions[$0], slot: $1)
        }
        #expect(owner.compactMap { $0 }.count == 2)
    }

    @Test func botsDraftIntoDKSlots() async {
        let shapes = ["PG", "SG", "SF", "PF", "C", "PG/SG", "SG/SF", "SF/PF", "PF/C", "PG/SF"]
        var players: [DFSPlayer] = []
        for i in 0..<120 {
            let salary = 3000 + (i * 7919 % 80) * 100
            var p = DFSPlayer(id: "nba-\(i)", name: "P\(i)", team: "T\(i % 20)", position: shapes[i % shapes.count],
                              salary: salary, projectedPoints: Double(salary) / 220, gameID: "g\(i % 10)", injuryStatus: nil)
            p.isConfirmedActive = true
            players.append(p)
        }
        let byID = Dictionary(uniqueKeysWithValues: players.map { ($0.id, $0) })
        let gen = DFSBotGenerator(sport: "NBA", activeTournamentID: "nba-20261022-2000", poolRevision: 1,
                                  slateGames: [], startedGameIDs: [], poolsCache: DFSBotGenPoolsCache())
        let lineups = await Task.detached {
            (0..<200).map { _ in gen.generateBotLineup(from: players, salaryCap: 50000, lineupSize: 8, rosterSlots: NBARosterSlots.classic) }
        }.value
        for ids in lineups {
            #expect(ids.count == 8 && Set(ids).count == 8)
            for (slot, id) in zip(NBARosterSlots.classic, ids) {
                #expect(NBARosterSlots.fits(byID[id]?.position ?? "", slot: slot), "\(id) \(byID[id]?.position ?? "?") in \(slot)")
            }
            #expect(ids.reduce(0) { $0 + (byID[$1]?.salary ?? 0) } <= 50000)
        }
    }
}
