import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized) struct DFSUpcomingScheduleTests {
    private let kickoff = DFSSlateDateScope.parseInstant("2099-01-11T18:00:00Z")!
    private let thursday = DFSSlateDateScope.parseInstant("2099-01-09T01:15:00Z")!
    private func tournament() -> DFSTournament {
        .init(id: "nfl-20990111-sg-401873041-2000", title: "DEN @ CAR", league: "NFL", entryCount: 2000,
              lineupSize: 6, salaryCap: 50000, isSingleGame: true, tournamentType: .singleGame, gameID: "401873041")
    }
    private func source(provider: DFSSlateProvider? = nil) -> DFSViewModel {
        let vm = DFSViewModel(sport: "NFL", slateProvider: provider)
        let t = tournament()
        vm.tournaments = [t]; vm.activeTournamentID = t.id; vm.enteredTournamentIDs = [t.id]
        vm.slateGames = [.init(id: "thursday", awayTeam: "JAX", homeTeam: "BAL", startTime: thursday)]
        return vm
    }

    @Test func aFutureGameNeverInheritsTheLoadedSlatesKickoff() {
        let vm = source(), t = tournament()
        #expect(vm.lockTimeForTournament(t) == .distantFuture)
        vm.serverLockTimes[t.id] = thursday // Wrong date, as in the reported card.
        #expect(vm.lockTimeForTournament(t) == .distantFuture)
        vm.serverLockTimes[t.id] = kickoff
        #expect(vm.lockTimeForTournament(t) == kickoff)
        #expect(vm.availableTournaments.isEmpty) // No Sunday pool in Thursday's lobby.
    }

    @Test func exactFutureScheduleCorrectsStaleMetadataWithoutChangingTheLiveSlate() async {
        let vm = source(), t = tournament()
        vm.serverLockTimes[t.id] = thursday
        let original = vm.slateGames
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [UpcomingNFLFixtureProtocol.self]
        await vm.refreshUpcomingContestSchedules(force: true, session: URLSession(configuration: config))
        #expect(vm.lockTimeForTournament(t) == kickoff)
        #expect(vm.slateGames == original && vm.activeTournamentID == t.id)
        #expect(vm.upcomingContestGames["401873041"]?.awayTeam == "DEN")
        #expect(vm.availableTournaments.isEmpty)
        #expect(vm.upcomingStartLabel(for: t) != kickoff.formatted(date: .omitted, time: .shortened))
        #expect(DFSSlateDateScope.selectedDate == nil)
    }

    @Test func openingSundayEditKeepsThursdayPlayersAndSelectionIntact() async throws {
        let t = tournament()
        let sundayPlayers = (0..<6).map { i in DFSPlayer(id: "nfl-sun-\(i)", name: "Sunday Player \(i)", team: "DEN", position: "TE", salary: 200, projectedPoints: 1, gameID: "401873041") }
        let sunday = DFSSlate(tournaments: [t], includedGames: [.init(id: "401873041", awayTeam: "DEN", homeTeam: "CAR", startTime: kickoff)],
            players: [], singleGamePlayers: ["401873041": sundayPlayers])
        let vm = source(provider: PreloadedDFSSlateProvider(slate: sunday))
        vm.userID = "me"; vm.activeTournamentID = "thursday-active"; vm.selectedPlayerIDs = ["thursday-player"]
        vm.players = [.init(id: "thursday-player", name: "Thursday Player", team: "BAL", position: "TE", salary: 200, projectedPoints: 1, gameID: "thursday")]
        let entry = DFSEntryRecord(id: "entry", tournamentID: t.id, userID: "me", lineupPlayerIDs: sundayPlayers.map(\.id), submittedAt: nil,
            lineupTotalPoints: nil, displayName: nil, lineupPlayerSalaries: Dictionary(uniqueKeysWithValues: sundayPlayers.map { ($0.id, 200) }),
            lineupPlayerNames: sundayPlayers.map(\.name), lineupNumber: 2)
        let editor = try await vm.editorForUpcomingEntry(entry)
        #expect(editor !== vm)
        #expect(editor.lockTimeForTournament(t) == kickoff)
        #expect(editor.selectedPlayerIDs == Set(sundayPlayers.map(\.id)) && editor.editingLineupNumber == 2)
        #expect(editor.mvpPlayerID == sundayPlayers.first?.id)
        #expect(vm.activeTournamentID == "thursday-active" && vm.selectedPlayerIDs == ["thursday-player"])
        #expect(vm.players.map(\.id) == ["thursday-player"])
    }
}

private final class UpcomingNFLFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body: [String: Any] = ["events": [["id": "401873041", "name": "Denver Broncos at Carolina Panthers", "date": "2099-01-11T18:00:00Z",
            "status": ["type": ["state": "pre"]], "competitions": [["competitors": [
                ["homeAway": "away", "team": ["abbreviation": "DEN"]], ["homeAway": "home", "team": ["abbreviation": "CAR"]]]]]]]]
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
