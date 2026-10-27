import Foundation
import Testing
@testable import DuelFantasy

@MainActor struct DFSFinalStatChipsTests {
    private func stats(minutes: String = "", points: Int = 0, rebounds: Int = 0, assists: Int = 0,
                       steals: Int = 0, blocks: Int = 0, turnovers: Int = 0, fgm: Int = 0, fga: Int = 0,
                       threePM: Int = 0, threePA: Int = 0, ftm: Int = 0) -> DFSPlayerLiveStats {
        .init(name: "Player", points: points, rebounds: rebounds, assists: assists, steals: steals,
              blocks: blocks, turnovers: turnovers, minutes: minutes, fgm: fgm, fga: fga,
              threePM: threePM, threePA: threePA, ftm: ftm, fta: 0, fantasyPoints: 0, gameStatus: "Final", gameFinal: true)
    }
    private func values(_ chips: [DFSStatChip]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: chips.map { ($0.label, $0.value) })
    }
    @Test func baseballKeepsPitchingAndHittingFieldsDistinct() {
        let batter = values(DFSStatChipBuilder.baseball(stats(minutes: "4 AB", points: 2, rebounds: 1, assists: 3, steals: 2, turnovers: 1), isPitcher: false))
        #expect(batter == ["H/AB": "2/4", "HR": "1", "RBI": "3", "R": "2", "SB": "1"])
        let pitcher = values(DFSStatChipBuilder.baseball(stats(minutes: "5.2 IP", points: 8, rebounds: 2, assists: 1), isPitcher: true))
        #expect(pitcher == ["IP": "5.2", "K": "8", "ER": "2", "W": "1"])
        #expect(values(DFSStatChipBuilder.baseball(stats(points: 2), isPitcher: false))["H"] == "2")
    }
    @Test func golfKeepsMissingRoundsAndFinishingBonus() {
        let full = values(DFSStatChipBuilder.golf(stats(minutes: "T1", points: -12, fgm: 68, fga: 70, threePM: 67, threePA: 71, ftm: 1)))
        #expect(full["PAR"] == "-12" && full["R4"] == "71" && full["POSITION"] == "+30")
        let cut = values(DFSStatChipBuilder.golf(stats(minutes: "CUT", points: 3, fgm: 72, fga: 75)))
        #expect(cut["R3"] == "—" && cut["R4"] == "—" && cut["FINISH"] == "CUT" && cut["POSITION"] == nil)
    }
    @Test func racingDoesNotInventPositionsGainedWithoutAGridPosition() {
        let known = values(DFSStatChipBuilder.racing(stats(points: 3, rebounds: 12, ftm: 10)))
        #expect(known["+/−"] == "+7" && known["LAPS LED"] == "12")
        let unknown = values(DFSStatChipBuilder.racing(stats(points: 3)))
        #expect(unknown["START"] == "—" && unknown["+/−"] == "—")
        #expect(values(DFSStatChipBuilder.racing(stats()))["FINISH"] == "DNS")
    }
    @Test func mmaPreservesControlTimeInMinutesAndSeconds() {
        #expect(values(DFSStatChipBuilder.mma(stats(points: 51, rebounds: 3, assists: 1, steals: 2, blocks: 245)))
                == ["SIG": "51", "TD": "3", "KD": "1", "SUB": "2", "CTRL": "4:05"])
    }
}
