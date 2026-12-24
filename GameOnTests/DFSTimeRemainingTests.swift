import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct DFSTimeRemainingTests {
    private func live(_ period: Int, _ clock: String, half: String? = nil, type: String? = nil) -> DFSGameLiveInfo {
        DFSGameLiveInfo(id: "g", awayTeam: "A", homeTeam: "H", awayScore: 0, homeScore: 0,
                        clock: clock, period: period, state: "in", inningHalf: half, sportType: type)
    }

    private func minutes(_ sport: String, _ info: DFSGameLiveInfo?, state: String = "in") -> Double? {
        DFSTimeRemaining.rules(sport: sport).flatMap { DFSTimeRemaining.remaining(rules: $0, state: state, info: info) }
    }

    @Test func basketballCountsRegulationLeftAndOnlyTheOvertimeClock() throws {
        #expect(minutes("NBA", nil, state: "pre") == 48)
        #expect(minutes("NBA", nil, state: "post") == 0)
        let thirdQuarter = try #require(minutes("NBA", live(3, "4:22")))
        #expect(abs(thirdQuarter - 16.366_667) < 0.001)
        // ESPN's last minute is seconds only.
        let lastMinute = try #require(minutes("NBA", live(4, "34.5")))
        #expect(abs(lastMinute - 0.575) < 0.001)
        #expect(minutes("NBA", live(5, "2:30")) == 2.5)
        #expect(minutes("WNBA", nil, state: "pre") == 40)
    }

    @Test func collegeBasketballPlaysTwoTwentyMinuteHalves() {
        #expect(minutes("NCAAM", nil, state: "pre") == 40)
        #expect(minutes("NCAAM", live(1, "12:00", type: "ncaam")) == 32)
        #expect(minutes("NCAAM", live(1, "0:00", type: "ncaam")) == 20)
        #expect(minutes("NCAAM", live(2, "6:30", type: "ncaam")) == 6.5)
        #expect(minutes("NCAAM", live(3, "5:00", type: "ncaam")) == 5)
        #expect(live(1, "12:00", type: "ncaam").displayStatus == "1H 12:00")
        #expect(live(1, "0:00", type: "ncaam").displayStatus == "Half")
        #expect(live(3, "1:10", type: "ncaam").displayStatus == "OT 1:10")
    }

    @Test func footballAndHockeyUseTheirOwnPeriods() {
        #expect(minutes("NFL", live(1, "15:00")) == 60)
        #expect(minutes("NFL", live(5, "8:00")) == 8)
        #expect(minutes("CFB", live(2, "0:00")) == 30)
        #expect(minutes("CFB", live(5, "")) == 0)
        #expect(minutes("NHL", live(2, "10:00", type: "nhl")) == 30)
        #expect(minutes("NHL", live(5, "0:00", type: "nhl")) == 0)
    }

    @Test func soccerClocksCountUp() {
        #expect(minutes("EPL", nil, state: "pre") == 90)
        #expect(minutes("UCL", live(2, "67'", type: "soccer")) == 23)
        #expect(minutes("WC", live(1, "45'+2'", type: "soccer")) == 45)
        #expect(minutes("EPL", live(3, "105'", type: "soccer")) == 0)
    }

    @Test func baseballCountsInningsByHalf() {
        let rules = DFSTimeRemaining.rules(sport: "MLB")
        #expect(rules?.unit == "PIR")
        #expect(minutes("MLB", nil, state: "pre") == 9)
        #expect(minutes("MLB", live(3, "", half: "Top")) == 7)
        #expect(minutes("MLB", live(3, "", half: "Bot")) == 6.5)
        #expect(minutes("MLB", live(9, "", half: "End")) == 0)
        #expect(minutes("MLB", live(10, "", half: "Top")) == 0)
    }

    @Test func lineupTotalNeedsEveryPlayersGameAndASupportedSport() throws {
        let games: [(state: String?, info: DFSGameLiveInfo?)] =
            Array(repeating: ("pre", nil), count: 3) + Array(repeating: ("in", live(3, "4:00")), count: 4) + [("post", nil)]
        let total = try #require(DFSTimeRemaining.total(sport: "NBA", games: games))
        #expect(total.label == "208 PMR")
        #expect(total.accessibilityLabel == "208 player minutes remaining")
        #expect(DFSTimeRemaining.total(sport: "NBA", games: games + [(nil, nil)]) == nil)
        #expect(DFSTimeRemaining.total(sport: "PGA", games: games) == nil)
        #expect(DFSTimeRemaining.total(sport: "MLB", games: [("pre", nil)])?.label == "9 PIR")
        let postponed = DFSGameLiveInfo(id: "g", awayTeam: "A", homeTeam: "H", awayScore: 0, homeScore: 0,
                                        clock: "", period: 1, state: "pre", isPostponed: true)
        #expect(DFSTimeRemaining.total(sport: "MLB", games: [("pre", postponed)])?.value == 0)
    }

    @Test func activeCardShowsTimeRemainingInsteadOfTheLiveCount() {
        let players = (0..<8).map { i in
            DFSContestPlayerPreview(id: "p\(i)", name: "P\(i)", team: "T", position: "G", points: 10,
                                    isMVP: false, state: i < 2 ? .live : .upcoming)
        }
        var snapshot = DFSActiveContestSnapshot(title: "NBA Grand Tournament", format: "2K · Main slate", lineupNumber: 1,
                                                entryCount: 2000, score: 80, rank: 10, players: players, payout: nil)
        #expect(snapshot.progress == "2 live · 6 to start")
        snapshot.timeRemaining = DFSTimeRemaining.Total(value: 341.6, unit: "PMR")
        #expect(snapshot.progress == "342 PMR")
        #expect(snapshot.progressAccessibilityLabel == "342 player minutes remaining")
    }

    @Test func progressUsesAllRosterSlotsWithoutMVPWeighting() throws {
        let nba = try #require(DFSTimeRemaining.total(sport: "NBA", games: Array(repeating: ("pre", nil), count: 8)))
        #expect(nba.value == 384 && nba.capacity == 384 && nba.fractionRemaining == 1)
        let showdown = try #require(DFSTimeRemaining.total(sport: "NBA", games: Array(repeating: ("pre", nil), count: 6)))
        #expect(showdown.capacity == 288) // Captain adds points, never extra minutes.
        let mlb = try #require(DFSTimeRemaining.total(sport: "MLB", games: Array(repeating: ("pre", nil), count: 6)))
        #expect(mlb.unit == "PIR" && mlb.capacity == 54 && mlb.fractionRemaining == 1)
        let done = try #require(DFSTimeRemaining.total(sport: "NBA", games: [("post", nil)]))
        #expect(done.fractionRemaining == 0)
    }

    @Test func progressFractionIsBoundedAndNeedsAKnownBaseline() {
        #expect(DFSTimeRemaining.Total(value: 231, unit: "PMR", capacity: 384).fractionRemaining == 231.0 / 384)
        #expect(DFSTimeRemaining.Total(value: -5, unit: "PMR", capacity: 100).fractionRemaining == 0)
        #expect(DFSTimeRemaining.Total(value: 110, unit: "PMR", capacity: 100).fractionRemaining == 1)
        #expect(DFSTimeRemaining.Total(value: 10, unit: "PMR").fractionRemaining == nil)
        #expect(DFSTimeRemaining.Total(value: 10, unit: "PMR", capacity: 0).fractionRemaining == nil)
        #expect(DFSTimeRemaining.Total(value: .nan, unit: "PMR", capacity: 100).fractionRemaining == nil)
    }

    @Test func eachLineupsClockUsesItsOwnPlayersAndUnknownPlayersHideTheBar() throws {
        let vm = DFSViewModel(sport: "NBA")
        let t = DFSTournament(id: "nba-20990105-2000", title: "NBA", league: "NBA", entryCount: 2000,
                             lineupSize: 2, salaryCap: 50000, isSingleGame: false, tournamentType: .main)
        vm.tournaments = [t]; vm.activeTournamentID = t.id
        vm.players = [
            DFSPlayer(id: "nba-done", name: "Done", team: "A", position: "G", salary: 5000, projectedPoints: 20, gameID: "done"),
            DFSPlayer(id: "nba-next", name: "Next", team: "B", position: "F", salary: 5000, projectedPoints: 20, gameID: "next")]
        // NBA player eligibility requires both games to belong to the tournament day.
        let tip = try #require(DFSSlateDateScope.parseInstant("2099-01-05T18:00:00Z"))
        vm.slateGames = [
            .init(id: "done", awayTeam: "A", homeTeam: "C", startTime: tip, state: "post"),
            .init(id: "next", awayTeam: "B", homeTeam: "D", startTime: tip.addingTimeInterval(4 * 3600), state: "pre")]
        #expect(vm.timeRemainingSummary(playerIDs: ["nba-done"]).remaining?.fractionRemaining == 0)
        #expect(vm.timeRemainingSummary(playerIDs: ["nba-next"]).remaining?.value == 48)
        let mixed = vm.timeRemainingSummary(playerIDs: ["nba-done", "nba-next"])
        #expect(mixed.remaining?.value == 48 && mixed.remaining?.capacity == 96 && mixed.remaining?.fractionRemaining == 0.5)
        let unknown = vm.timeRemainingSummary(playerIDs: ["nba-next", "nba-missing"])
        #expect(unknown.remaining == nil && unknown.text == "1 pre")
        #expect(vm.timeRemainingSummary(playerIDs: ["nba-done", "nba-missing"]).text != "Final")
    }


    @Test func unavailableClocksNeverPretendThePlayerHasFinished() {
        #expect(minutes("NBA", live(4, "")) == nil)
        #expect(minutes("NBA", live(4, "TBD")) == nil)
        #expect(minutes("NBA", live(4, "1:60")) == nil)
        #expect(minutes("EPL", live(2, "", type: "soccer")) == nil)
        #expect(DFSTimeRemaining.total(sport: "NBA", games: [("in", live(4, ""))]) == nil)
        #expect(minutes("CFB", live(5, "")) == 0) // Overtime possessions have no clock.
    }

}
