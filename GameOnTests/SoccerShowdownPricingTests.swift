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
}
