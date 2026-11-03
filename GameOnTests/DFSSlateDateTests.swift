import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct DFSSlateDateTests {
    private func instant(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    private var day: Date { instant("2099-01-07T17:00:00Z") }

    @Test func fantasyDayKeepsLateStartsAndHandlesDaylightSaving() {
        DFSSlateDateScope.$selectedDate.withValue(day) {
            #expect(DFSSlateDateScope.scoreboardKeys == ["20990107", "20990108"])
            #expect(DFSSlateDateScope.contains(instant("2099-01-08T08:59:00Z"))) // 3:59 AM ET
            #expect(!DFSSlateDateScope.contains(instant("2099-01-08T09:00:00Z")))
            #expect(!DFSSlateDateScope.contains(instant("2099-01-07T08:59:00Z")))
            #expect(DFSSlateDateScope.key(RotoGrindersSalaryProvider.slateDayDate()) == "20990107")
        }
        // Calendar day offsets must survive the 25-hour fall-back day.
        DFSSlateDateScope.$selectedDate.withValue(instant("2026-11-01T17:00:00Z")) {
            #expect(DFSSlateDateScope.scoreboardKeys == ["20261101", "20261102"])
            #expect(!DFSSlateDateScope.contains(instant("2026-11-01T08:59:00Z")))
            #expect(DFSSlateDateScope.contains(instant("2026-11-01T09:00:00Z")))
            #expect(DFSSlateDateScope.contains(instant("2026-11-02T08:59:00Z")))
            #expect(!DFSSlateDateScope.contains(instant("2026-11-02T09:00:00Z")))
        }
    }

    @Test func dateScopeIsInheritedByChildrenAndDoesNotLeak() async throws {
        let dates = [day, day.addingTimeInterval(86400)]
        let slates = try await withThrowingTaskGroup(of: String.self) { group in
            for date in dates {
                group.addTask {
                    let slate = try await DFSDateScopedSlateProvider(provider: ScopeProbe(), date: date).fetchSlate()
                    return slate.tournament.id
                }
            }
            var ids = Set<String>()
            for try await id in group { ids.insert(id) }
            return ids
        }
        #expect(slates == ["nba-20990107", "nba-20990108"])
        #expect(DFSSlateDateScope.selectedDate == nil)
    }

    @Test func wrongDayFallbackIsRejectedRatherThanShownUnderSelectedDate() async throws {
        let old = DFSSlate(tournament: .init(id: "old", title: "Wrong day", league: "NBA", entryCount: 2000, lineupSize: 8, salaryCap: 50000),
            includedGames: [.init(id: "old", awayTeam: "A", homeTeam: "B", startTime: day.addingTimeInterval(-86400))], players: [])
        do {
            _ = try await DFSDateScopedSlateProvider(provider: PreloadedDFSSlateProvider(slate: old), date: day).fetchSlate()
            Issue.record("A different day's slate was accepted")
        } catch { #expect((error as NSError).code == 404) }
        #expect(DFSSlateDateScope.selectedDate == nil)
    }

    @Test func datedModelPreservesActiveContestAndAccountContext() {
        let source = DFSViewModel(sport: "NFL")
        source.userID = "viewer"; source.accessToken = "token"; source.profileName = "Sam"
        source.rrScore = 1350; source.activeTournamentID = "nfl-live"
        source.selectedPlayerIDs = ["live-player"]
        let dated = source.modelForSlateDate(day)
        #expect(dated !== source)
        #expect(dated.sport == "NFL" && dated.userID == source.userID)
        #expect(dated.rrScore == 1350 && dated.profileName == "Sam" && dated.accessToken == "token")
        #expect(dated.browsedSlateDate == DFSSlateDateScope.day(day))
        dated.activeTournamentID = "nfl-tomorrow"; dated.selectedPlayerIDs = ["tomorrow-player"]
        #expect(source.activeTournamentID == "nfl-live" && source.selectedPlayerIDs == ["live-player"])
    }

    @Test func publishedSoccerPricesAreNotRaisedByTheGenericSalaryFloor() async {
        let player = DFSPlayer(id: "ucl-keeper", name: "Published keeper", team: "AEK", position: "GK", salary: 2500, projectedPoints: 4, gameID: "early")
        let game = DFSSlateGame(id: "early", awayTeam: "RMA", homeTeam: "AEK", startTime: day)
        let tournament = DFSTournament(id: "ucl-20990107-dk-early-2000", title: "Early", league: "UCL", entryCount: 2000, lineupSize: 8, salaryCap: 50000)
        let model = DFSViewModel(sport: "UCL").modelForSlateDate(day,
            preparedSlate: DFSSlate(tournament: tournament, includedGames: [game], players: [player]))
        await model.loadSlate(force: true)
        #expect(model.players.first?.salary == 2500)
    }

    @Test func publicationFilesMustMatchTheSelectedSlatesActualLockDay() {
        DFSSlateDateScope.$selectedDate.withValue(day) {
            #expect(DFSSlateDateScope.matchesListing(start: "2099-01-07T19:00:00", gameStarts: []))
            #expect(!DFSSlateDateScope.matchesListing(start: "2099-01-08T19:00:00", gameStarts: ["2099-01-07 23:00:00"]))
            #expect(DFSSlateDateScope.matchesListing(start: nil, gameStarts: ["2099-01-08 07:00:00"]))
            #expect(!DFSSlateDateScope.matchesListing(start: nil, gameStarts: []))
        }
    }

    @Test func historicalGamesFilterBothScoreboardsAndDeduplicateWithoutBuildingFields() async throws {
        let games = try await DFSDatedGame.fetch(sport: .nba, date: day, session: fixtureSession())
        #expect(games.map(\.id) == ["evening", "late"])
        #expect(games.allSatisfy { $0.state == "post" })
        #expect(games.first?.title == "A at B")
        #expect(DFSSlateDateScope.selectedDate == nil)
    }

    @Test func historicalNetworkFailureDoesNotMasqueradeAsAnEmptyDate() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FailingDateProtocol.self]
        do {
            _ = try await DFSDatedGame.fetch(sport: .nfl, date: day, session: URLSession(configuration: config))
            Issue.record("Failed scoreboard request should surface an error")
        } catch { #expect(error is URLError) }
    }

    @Test func golfEventsCoverEachTournamentDayButNotNextWeek() {
        DFSSlateDateScope.$selectedDate.withValue(day) {
            #expect(DFSSlateDateScope.containsEvent(start: day.addingTimeInterval(-86400), end: day.addingTimeInterval(2 * 86400)))
            #expect(!DFSSlateDateScope.containsEvent(start: day.addingTimeInterval(86400), end: nil))
            #expect(!DFSSlateDateScope.containsEvent(start: day.addingTimeInterval(-7 * 86400), end: day.addingTimeInterval(-4 * 86400)))
        }
    }

    @Test func datedClassicCatalogExcludesOtherDatesAndReadsOnlyMatchingPrices() async {
        let slates = await DFSSlateDateScope.$selectedDate.withValue(day) {
            await RotoGrindersSalaryProvider.shared.fetchClassicSlates(sport: "nba", date: day, session: fixtureSession())
        }
        #expect(slates.count == 1)
        #expect(slates.first?.id == "selected")
        #expect(slates.first?.salaries["test player"] == 4400)
    }

    @Test func scoreboardTimesAcceptESPNMinuteAndFractionalFormats() {
        #expect(DFSSlateDateScope.parseInstant("2099-01-08T00:00Z") == instant("2099-01-08T00:00:00Z"))
        #expect(DFSSlateDateScope.parseInstant("2099-01-08T00:00:00.000Z") == instant("2099-01-08T00:00:00Z"))
        #expect(DFSSlateDateScope.parseInstant("unknown") == nil)
    }

    @Test func aPinnedSlateDoesNotAutoRollToToday() async {
        let source = DFSViewModel()
        let dated = source.modelForSlateDate(day.addingTimeInterval(-86400 * 100000))
        let tournament = DFSTournament(id: "nba-19900101", title: "Pinned", league: "NBA", entryCount: 2000, lineupSize: 8, salaryCap: 50000)
        dated.tournaments = [tournament]; dated.activeTournamentID = tournament.id
        dated.players = [.init(id: "p", name: "Pinned player", team: "A", position: "PG", salary: 4400, projectedPoints: 20)]
        await dated.loadSlateIfNeeded()
        #expect(dated.activeTournamentID == tournament.id && !dated.hasAttemptedLoad)
    }

    @Test func datedMLBDoesNotBorrowTodaysDateLessSalaryFallback() async {
        let salaries = await DFSSlateDateScope.$selectedDate.withValue(day) {
            await RotoGrindersSalaryProvider.shared.fetchDKMLBSalaries()
        }
        #expect(salaries.isEmpty)
    }

    private func fixtureSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SlateDateFixtureProtocol.self]
        return URLSession(configuration: config)
    }
}

private nonisolated struct ScopeProbe: DFSSlateProvider {
    @concurrent func fetchSlate() async throws -> DFSSlate {
        async let inherited = Task { DFSSlateDateScope.selectedDate }.value
        let date = try #require(await inherited)
        try await Task.sleep(for: .milliseconds(10))
        #expect(date == DFSSlateDateScope.selectedDate)
        return DFSSlate(tournament: .init(id: "nba-\(DFSSlateDateScope.key(date))", title: "Selected day", league: "NBA", entryCount: 2000, lineupSize: 8, salaryCap: 50000),
                        includedGames: [.init(id: "game", awayTeam: "A", homeTeam: "B", startTime: DFSSlateDateScope.pricingDate!)], players: [])
    }
}

private final class SlateDateFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let body: String
        if url.path.hasSuffix("-master.json") {
            body = #"{"draftkings":{"selected":{"name":"Main","type":"classic","start":"2099-01-07T19:00:00","salaryCap":50000,"slate_path":"https://fixture.test/selected.json","games":[{"teamAwayHashtag":"A","teamHomeHashtag":"B","date":"2099-01-08 00:00:00"}]},"other":{"name":"Tomorrow","type":"classic","start":"2099-01-08T19:00:00","salaryCap":50000,"slate_path":"https://fixture.test/other.json","games":[{"teamAwayHashtag":"C","teamHomeHashtag":"D","date":"2099-01-09 00:00:00"}]}}}"#
        } else if url.path.hasSuffix("selected.json") {
            body = #"[{"player":{"first_name":"Test","last_name":"Player"},"schedule":{"salaries":[{"salary":4400}]}}]"#
        } else {
            body = #"{"events":[{"id":"evening","name":"A at B","date":"2099-01-08T00:00:00Z","status":{"type":{"state":"post"}}},{"id":"late","name":"C at D","date":"2099-01-08T07:00:00Z","status":{"type":{"state":"post"}}},{"id":"next","name":"E at F","date":"2099-01-09T00:00:00Z","status":{"type":{"state":"post"}}}]}"#
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class FailingDateProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
