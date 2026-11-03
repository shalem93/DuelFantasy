import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct DFSContestStatusTests {
    private func fixture(sport: String = "NBA", single: Bool = false, restored: Bool = false,
                         window: [String]? = nil, evening: Bool = false) -> (DFSViewModel, DFSTournament) {
        let vm = DFSViewModel(sport: sport)
        vm.userID = "me"
        let prefix = "\(sport.lowercased())-20261027"
        let id = single ? "\(prefix)-sg-early-2000-i2" : "\(prefix)-\(evening ? "eve" : "main")-2000"
        let t = DFSTournament(id: id, title: "Contest", league: sport, entryCount: 2000, lineupSize: 1,
            salaryCap: 50000, isSingleGame: single, tournamentType: single ? .singleGame : evening ? .evening : .main,
            gameID: single && !restored ? "early" : nil, windowGameIDs: window)
        let start = Date(timeIntervalSince1970: 1793142000) // Oct 27, 2026, 7 PM ET.
        let gameIDs: [String] = ["early", "late"]
        vm.slateGames = gameIDs.enumerated().map { index, id in
            DFSSlateGame(id: id, awayTeam: "A", homeTeam: "H", startTime: start.addingTimeInterval(Double(index) * 3600), state: "post")
        }
        vm.players = gameIDs.map {
            DFSPlayer(id: "p-\($0)", name: "Player \($0)", team: "H", position: "G", salary: 5000, projectedPoints: 20, gameID: $0)
        }
        vm.eveningPlayers = [vm.players[1]]
        vm.tournaments = [t]
        vm.activeTournamentID = t.id
        vm.userEntryRecords[t.id] = [DFSEntryRecord(id: UUID().uuidString, tournamentID: t.id, userID: "me",
            lineupPlayerIDs: [evening ? "p-late" : "p-early"], submittedAt: nil, lineupTotalPoints: 30, displayName: nil,
            lineupPlayerSalaries: nil, lineupPlayerNames: ["Player early"], lineupNumber: 1)]
        return (vm, t)
    }

    @Test(arguments: ["NBA", "WNBA", "NCAAM", "NFL", "CFB", "NHL", "MLB", "EPL", "UCL", "WC", "PGA", "UFC", "NASCAR"])
    func completedLineupStaysLiveWhileAnUnrosteredSlateGameIsLive(sport: String) {
        let (vm, t) = fixture(sport: sport)
        vm.slateGames[1].state = "in"
        let card = vm.activeContestSnapshot(tournament: t, lineupNumber: 1)
        #expect(card.finalCount == 1 && card.liveCount == 0)
        #expect(card.status == "LIVE" && card.isLive)
        if DFSTimeRemaining.rules(sport: sport) != nil { #expect(card.timeRemaining?.value == 0) }
        #expect(card.score == 30)
    }

    @Test func pendingSlateGamePreventsFinalizingEvenWhenTheLineupHasFinished() {
        let (vm, t) = fixture()
        vm.slateGames[1].state = "pre"
        #expect(vm.activeContestSnapshot(tournament: t, lineupNumber: 1).status == "IN PROGRESS")
    }

    @Test func everyLineupCanFinalizeOnceEverySlateGameIsFinal() {
        let (vm, t) = fixture()
        for number in [1, 2] {
            let card = vm.activeContestSnapshot(tournament: t, lineupNumber: number)
            #expect(card.status == "FINALIZING" && !card.isLive)
        }
    }

    @Test func singleGamesIncludingRestoredCardsIgnoreUnrelatedLiveGames() {
        for restored in [false, true] {
            let (vm, t) = fixture(single: true, restored: restored)
            vm.slateGames[1].state = "in"
            #expect(vm.activeContestSnapshot(tournament: t, lineupNumber: 1).status == "FINALIZING")
        }
    }

    @Test func explicitWindowsIncludeEveryExpectedGameAndExcludeOtherSlates() {
        let (vm, t) = fixture(window: ["early"])
        vm.slateGames[1].state = "in"
        #expect(vm.activeContestSnapshot(tournament: t, lineupNumber: 1).status == "FINALIZING")
        let (partial, missing) = fixture(window: ["early", "missing"])
        #expect(partial.activeContestSnapshot(tournament: missing, lineupNumber: 1).status == "IN PROGRESS")
        let (empty, unknown) = fixture(window: [])
        #expect(empty.activeContestSnapshot(tournament: unknown, lineupNumber: 1).status == "IN PROGRESS")
    }

    @Test func legacyEveningScopeUsesTheEveningGamePool() {
        let (vm, t) = fixture(evening: true)
        vm.slateGames[0].state = "in"
        #expect(vm.activeContestSnapshot(tournament: t, lineupNumber: 1).status == "FINALIZING")
        vm.slateGames[0].state = "post"
        vm.slateGames.append(.init(id: "outside", awayTeam: "X", homeTeam: "Y", startTime: vm.slateGames[0].startTime, state: "in"))
        #expect(vm.activeContestSnapshot(tournament: t, lineupNumber: 1).status == "FINALIZING")
        vm.slateGames[1].state = "in"
        #expect(vm.activeContestSnapshot(tournament: t, lineupNumber: 1).status == "LIVE")
    }

    @Test func unknownOrUnloadedSlatesNeverFinalizeFromTheLineupAlone() {
        let (vm, t) = fixture()
        vm.liveGameInfo["early"] = .init(id: "early", awayTeam: "A", homeTeam: "H", awayScore: 100, homeScore: 99,
            clock: "Final", period: 4, state: "post")
        vm.slateGames = []
        let card = vm.activeContestSnapshot(tournament: t, lineupNumber: 1)
        #expect(card.finalCount == 1 && card.status == "IN PROGRESS")
        vm.slateGames = [.init(id: "other-day", awayTeam: "A", homeTeam: "H",
            startTime: Date(timeIntervalSince1970: 1793228400), state: "post")]
        #expect(vm.activeContestSnapshot(tournament: t, lineupNumber: 1).status == "IN PROGRESS")
    }

    @Test func liveGameFeedOverridesTheScheduleAndUnknownStatesBlockFinalizing() {
        let (vm, t) = fixture()
        vm.liveGameInfo["late"] = .init(id: "late", awayTeam: "A", homeTeam: "H", awayScore: 90, homeScore: 85,
            clock: "3:00", period: 4, state: "in")
        #expect(vm.activeContestSnapshot(tournament: t, lineupNumber: 1).status == "LIVE")
        vm.liveGameInfo = [:]
        vm.slateGames[1].state = "unknown"
        #expect(vm.activeContestSnapshot(tournament: t, lineupNumber: 1).status == "IN PROGRESS")
    }
}
