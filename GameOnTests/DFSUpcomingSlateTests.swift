import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct DFSUpcomingSlateTests {
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    private var now: Date { date("2099-01-07T17:00:00Z") }
    private var tomorrow: Date { date("2099-01-09T00:00:00Z") }
    private func posted(_ id: String = "posted", sport: String = "NBA", start: Date? = nil,
                        single: Bool = false, games: [DFSUpcomingSlate.Game]? = nil) -> DFSUpcomingSlate {
        .init(id: id, sport: sport, name: "Main", isSingleGame: single, start: start ?? tomorrow,
              games: games ?? [.init(away: "A", home: "B", start: start ?? tomorrow), .init(away: "C", home: "D", start: start ?? tomorrow)], playerCount: 12)
    }
    private func game(_ id: String, away: String, home: String, start: Date? = nil) -> DFSSlateGame {
        .init(id: id, awayTeam: away, homeTeam: home, startTime: start ?? tomorrow)
    }

    @Test func entryPointNeedsAnUnshownFuturePricedSlateForTheSelectedSport() {
        let data = [posted(), posted("other-sport", sport: "NFL"), posted("today", start: now.addingTimeInterval(3600)), posted("past", start: now.addingTimeInterval(-86400))]
        #expect(DFSUpcomingSlate.visible([], sport: "NBA", loadedGames: [], now: now).isEmpty)
        #expect(DFSUpcomingSlate.visible(data, sport: "NBA", loadedGames: [], now: now).map(\.id) == ["posted"])
        #expect(DFSUpcomingSlate.visible(data, sport: "NBA", loadedGames: [game("already-offered", away: "A", home: "B")], now: now).map(\.id) == ["posted"])
        #expect(DFSUpcomingSlate.visible(data, sport: "NBA", loadedGames: [game("one", away: "A", home: "B"), game("two", away: "C", home: "D")], now: now).isEmpty)
        #expect(DFSUpcomingSlate.visible(data, sport: "NHL", loadedGames: [], now: now).isEmpty)
        #expect(DFSUpcomingSlate.visible(data, sport: "NBA", loadedGames: [], now: tomorrow).isEmpty)
    }

    @Test func fantasyDayBoundaryDoesNotExposeAnotherPastOrTodayDate() {
        let start = date("2099-01-08T08:59:00Z") // 3:59 AM ET, still Jan 7's slate.
        #expect(!posted(start: start).isUpcoming(at: now))
        #expect(posted(start: start.addingTimeInterval(60)).isUpcoming(at: now))
    }

    @Test func metadataWithoutPlayerPricesNeverAdvertisesAnUpcomingContest() async {
        let slates = await RotoGrindersSalaryProvider.shared.fetchUpcomingSlates(sport: "NBA", now: now, session: fixtureSession(empty: true))
        #expect(slates.isEmpty)
    }

    @Test func discoveryOnlyKeepsFutureSupportedBoardsWithActualPrices() async throws {
        let slates = await RotoGrindersSalaryProvider.shared.fetchUpcomingSlates(sport: "NBA", now: now, session: fixtureSession())
        #expect(Set(slates.map(\.id)) == ["NBA-future-classic", "NBA-future-showdown"])
        #expect(slates.allSatisfy { $0.isUpcoming(at: now) && $0.playerCount == 12 })
        #expect(try #require(slates.first { $0.isSingleGame }).games.count == 1)
        #expect(DFSSlateDateScope.selectedDate == nil)
    }

    @Test func sharedSoccerListingDoesNotAdvertiseAnotherCompetition() async {
        let slates = await RotoGrindersSalaryProvider.shared.fetchUpcomingSlates(sport: "EPL", now: now, session: fixtureSession())
        #expect(Set(slates.map(\.id)) == ["EPL-epl", "EPL-epl-single"])
    }

    @Test func publishedGameSetsControlWhichFormatsCanBeEntered() {
        let games = [game("one", away: "A", home: "B"), game("two", away: "C", home: "D"), game("unpriced", away: "E", home: "F")]
        func t(_ id: String, scope: [String]? = nil, single: String? = nil) -> DFSTournament {
            .init(id: id, title: id, league: "NBA", entryCount: 2000, lineupSize: single == nil ? 8 : 6, salaryCap: 50000,
                  isSingleGame: single != nil, tournamentType: single == nil ? .main : .singleGame, gameID: single, windowGameIDs: scope)
        }
        let tournaments = [t("main", scope: ["one", "two"]), t("wrong-main"), t("one", single: "one"), t("two", single: "two"), t("unpriced", single: "unpriced")]
        let slate = DFSSlate(tournaments: tournaments, includedGames: games, players: [])
        let single = posted("single", single: true, games: [.init(away: "A", home: "B", start: tomorrow)])
        #expect(DFSUpcomingSlate.supportedTournaments(in: slate, published: [posted(), single]).map(\.id) == ["main", "one", "two"])
        #expect(DFSUpcomingSlate.supportedTournaments(in: slate, published: []).isEmpty)
        #expect(DFSUpcomingSlate.supportedTournaments(in: slate, published: [posted(sport: "NFL")]).isEmpty)
    }

    @Test func exactGameMatchingHandlesNeutralSitesButRejectsDifferentOrAmbiguousGames() {
        let published = posted(games: [.init(away: "NU", home: "ALA", start: tomorrow)])
        #expect(published.gameIDs(in: [game("neutral", away: "BAMA", home: "NW")]) == ["neutral"])
        #expect(published.gameIDs(in: [game("wrong-opponent", away: "NU", home: "C")]) == nil)
        #expect(published.gameIDs(in: [game("other-date", away: "NU", home: "ALA", start: tomorrow.addingTimeInterval(86400))]) == nil)
        #expect(published.gameIDs(in: [game("a", away: "NU", home: "ALA"), game("b", away: "NU", home: "ALA")]) == nil)
    }

    @Test func advanceBoardCanBeReadFromTodaysListingWithoutBorrowingAnotherDatesPrices() async {
        let future = date("2099-01-12T17:00:00Z")
        let slates = await DFSSlateDateScope.$selectedDate.withValue(future) {
            await RotoGrindersSalaryProvider.shared.fetchClassicSlates(sport: "nba", date: future, session: fixtureSession(advance: true))
        }
        #expect(slates.map(\.id) == ["advance"])
        #expect(slates.first?.salaries.count == 12)
    }

    @Test func failedOrEmptyProviderNeverPublishesAnUpcomingLink() async {
        let board = posted()
        let catalog = DFSUpcomingCatalog { _ in [board] }
        await catalog.refresh(sport: "NBA", now: now) { _ in throw URLError(.cannotConnectToHost) }
        #expect(catalog.slates["NBA"]?.isEmpty == true)
        #expect(catalog.slate(sport: "NBA", day: board.day, now: now) == nil)
        await catalog.refresh(sport: "NBA", force: true, now: now) { _ in
            DFSSlate(tournaments: [], includedGames: [], players: [])
        }
        #expect(catalog.slates["NBA"]?.isEmpty == true)
    }

    @Test func catalogPublishesOnlyPlayableFormatsAndReusesTheirSnapshot() async throws {
        let board = posted()
        let unsupported = posted("unsupported", single: true, games: [.init(away: "E", home: "F", start: tomorrow)])
        let catalog = DFSUpcomingCatalog { _ in [board, unsupported] }
        let slate = playableSlate()
        var loads = 0
        await catalog.refresh(sport: "NBA", now: now) { _ in loads += 1; return slate }
        #expect(catalog.slates["NBA"]?.map(\.id) == [board.id])
        let ready = try #require(catalog.slate(sport: "NBA", day: board.day, now: now))
        #expect(ready.tournaments.map(\.id) == ["main"])
        #expect(ready.players.map(\.id) == slate.players.map(\.id))
        await catalog.refresh(sport: "NBA", now: now) { _ in Issue.record("Cached navigation reloaded provider"); return slate }
        #expect(loads == 1)
        #expect(catalog.slate(sport: "NBA", day: board.day, now: tomorrow) == nil)
        #expect(DFSSlateDateScope.selectedDate == nil)
    }

    @Test func nearestValidatedDateAppearsBeforeLaterDatesFinishLoading() async {
        let first = posted("nearest")
        let later = posted("later", start: tomorrow.addingTimeInterval(86400))
        let catalog = DFSUpcomingCatalog { _ in [later, first] }
        await catalog.refresh(sport: "NBA", now: now) { day in
            if day == later.day {
                // This later provider has only just started. Navigation to the
                // nearer date must already have a complete, playable snapshot.
                #expect(catalog.slates["NBA"]?.map(\.id) == [first.id])
                #expect(catalog.slate(sport: "NBA", day: first.day, now: now)?.players.count == 8)
                #expect(catalog.slate(sport: "NBA", day: later.day, now: now) == nil)
            }
            return playableSlate(start: day == first.day ? first.start : later.start)
        }
        #expect(Set(catalog.slates["NBA"]?.map(\.id) ?? []) == [first.id, later.id])
    }

    @Test func interruptedDiscoveryKeepsReadyDatesAndRetriesWithoutTheFiveMinuteWait() async {
        let first = posted("nearest")
        let later = posted("later", start: tomorrow.addingTimeInterval(86400))
        let catalog = DFSUpcomingCatalog { _ in [first, later] }
        let interrupted = Task { @MainActor in
            await catalog.refresh(sport: "NBA", now: now) { day in
                if day == later.day {
                    withUnsafeCurrentTask { $0?.cancel() }
                    throw CancellationError()
                }
                return playableSlate()
            }
        }
        await interrupted.value
        #expect(catalog.slates["NBA"]?.map(\.id) == [first.id])
        var retried = false
        await catalog.refresh(sport: "NBA", now: now.addingTimeInterval(1)) { day in
            retried = true
            return playableSlate(start: day == first.day ? first.start : later.start)
        }
        #expect(retried)
        #expect(Set(catalog.slates["NBA"]?.map(\.id) ?? []) == [first.id, later.id])
    }

    @Test func independentSalaryBoardsLoadConcurrentlyWithoutAnUnboundedBurst() async {
        UpcomingDiscoveryConcurrencyProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpcomingDiscoveryConcurrencyProtocol.self]
        let slates = await RotoGrindersSalaryProvider.shared.fetchUpcomingSlates(sport: "NBA", now: now, session: URLSession(configuration: config))
        #expect(slates.count == 8)
        let counts = UpcomingDiscoveryConcurrencyProtocol.counts()
        #expect(counts.requests == 8)
        #expect(counts.peak > 1 && counts.peak <= 4)
    }

    @Test func withdrawnOrUnbuildableBoardIsRemovedOnRefresh() async {
        let board = posted()
        let catalog = DFSUpcomingCatalog { _ in [board] }
        await catalog.refresh(sport: "NBA", now: now) { _ in playableSlate() }
        #expect(catalog.slates["NBA"]?.count == 1)
        await catalog.refresh(sport: "NBA", force: true, now: now) { _ in throw URLError(.badServerResponse) }
        #expect(catalog.slates["NBA"]?.isEmpty == true)
        #expect(catalog.slate(sport: "NBA", day: board.day, now: now) == nil)
        await catalog.refresh(sport: "NBA", force: true, now: now) { _ in
            let slate = playableSlate()
            return DFSSlate(tournaments: slate.tournaments, includedGames: slate.includedGames, players: Array(slate.players.prefix(7)))
        }
        #expect(catalog.slates["NBA"]?.isEmpty == true)
    }

    @Test func wednesdayUCLEarlyBoardDoesNotRequireSevenUnpricedLaterMatches() throws {
        let start = date("2026-11-04T17:45:00Z")
        let later = date("2026-11-04T20:00:00Z")
        let games = [game("401915383", away: "RMA", home: "AEK", start: start), game("401915382", away: "LIV", home: "FEN", start: start)]
            + (1...7).map { game("late-\($0)", away: "A\($0)", home: "H\($0)", start: later) }
        let board = RotoGrindersSalaryProvider.DKClassicSlate(id: "155764", name: "2026-11-04 12:45pm (UCL Early)", start: start,
            games: [("RMA", "AEK", start), ("LIV", "FEN", start)], salaries: ["mohamed salah": 10400])
        let scope = try #require(SoccerPublishedClassicScope(boards: [board], games: games, sport: "UCL"))
        #expect(Set(scope.mainGameIDs) == ["401915383", "401915382"])
        #expect(scope.gameIDs.count == 2 && scope.windows.isEmpty)
        #expect(scope.mainLabel == "Early Only Main Slate")
        let published = posted("UCL-155764", sport: "UCL", start: start,
            games: [.init(away: "RMA", home: "AEK", start: start), .init(away: "LIV", home: "FEN", start: start)])
        let built = buildMultiTournamentSlate(baseID: "ucl-20261104", league: "UCL", mainSalaryCap: 50000,
            mainLineupSize: 8, mainRosterSlots: nil, isSingleGameSlate: false, includedGames: games.filter { scope.gameIDs.contains($0.id) },
            mainPlayers: [], mainWindowGameIDs: scope.mainGameIDs)
        let slate = DFSSlate(tournaments: built.tournaments, includedGames: games, players: [])
        #expect(DFSUpcomingSlate.supportedTournaments(in: slate, published: [published]).count == 5)
        #expect(SoccerPublishedClassicScope(boards: [board], games: Array(games.dropFirst()), sport: "UCL") == nil)
        #expect(SoccerPublishedClassicScope(boards: [board], games: games.map { .init(id: $0.id, awayTeam: $0.awayTeam, homeTeam: $0.homeTeam, startTime: $0.startTime.addingTimeInterval(86400)) }, sport: "UCL") == nil)
    }

    @Test func publishedSoccerMainAndEarlyWindowsRetainSeparateGameScopes() throws {
        let games = [game("early1", away: "A", home: "B"), game("early2", away: "C", home: "D"),
                     game("late1", away: "E", home: "F"), game("late2", away: "G", home: "H"), game("late3", away: "I", home: "J")]
        func board(_ id: String, _ games: [DFSSlateGame]) -> RotoGrindersSalaryProvider.DKClassicSlate {
            .init(id: id, name: id, start: tomorrow, games: games.map { ($0.awayTeam, $0.homeTeam, $0.startTime) }, salaries: ["player": 4000])
        }
        let scope = try #require(SoccerPublishedClassicScope(boards: [board("early", Array(games.prefix(2))), board("main", Array(games.suffix(3)))], games: games, sport: "UCL"))
        #expect(Set(scope.mainGameIDs) == ["late1", "late2", "late3"])
        #expect(scope.windows.count == 1 && Set(scope.windows[0].gameIDs) == ["early1", "early2"])
        #expect(scope.gameIDs.count == 5)
    }

    @Test func eachPricedClassicGameKeepsItsSingleGamesWithoutAShowdownListing() async throws {
        let board = posted()
        let catalog = DFSUpcomingCatalog { _ in [board] }
        let games = [game("one", away: "A", home: "B"), game("two", away: "C", home: "D"), game("unpriced", away: "E", home: "F")]
        let players: [DFSPlayer] = games.enumerated().flatMap { index, game in
            (1...8).map { n in .init(id: "p\(index)-\(n)", name: "Player \(index) \(n)", team: game.awayTeam,
                                  position: "PG", salary: 4000, projectedPoints: 20, gameID: game.id) }
        }
        let built = buildMultiTournamentSlate(baseID: "nba-20990108", league: "NBA", mainSalaryCap: 50000,
            mainLineupSize: 8, mainRosterSlots: nil, isSingleGameSlate: false, includedGames: games,
            mainPlayers: players, mainWindowGameIDs: ["one", "two"])
        await catalog.refresh(sport: "NBA", now: now) { _ in
            DFSSlate(tournaments: built.tournaments, includedGames: games, players: players, singleGamePlayers: built.singleGamePlayers)
        }
        let ready = try #require(catalog.slate(sport: "NBA", day: board.day, now: now))
        #expect(ready.tournaments.filter { !$0.isSingleGame }.count == 5)
        #expect(ready.tournaments.filter(\.isSingleGame).count == 10)
        #expect(Set(ready.tournaments.filter(\.isSingleGame).compactMap(\.gameID)) == ["one", "two"])
    }

    @Test func soccerClubAliasesKeepBayernAndManchesterUnitedDistinct() {
        let games = [game("bayern", away: "MUN", home: "ATM"), game("united", away: "ROMA", home: "MAN"), game("slovan", away: "SLB", home: "LAS")]
        let board = posted(sport: "UCL", games: [.init(away: "BAY", home: "ATL", start: tomorrow),
            .init(away: "ROM", home: "MU", start: tomorrow), .init(away: "SLO", home: "ASK", start: tomorrow)])
        #expect(board.gameIDs(in: games) == ["bayern", "united", "slovan"])
        let wrong = posted(sport: "UCL", games: [.init(away: "MU", home: "ATL", start: tomorrow)])
        #expect(wrong.gameIDs(in: games) == nil)
    }

    private func playableSlate(start: Date? = nil) -> DFSSlate {
        let games = [game("one", away: "A", home: "B", start: start), game("two", away: "C", home: "D", start: start)]
        return DFSSlate(tournament: .init(id: "main", title: "Main", league: "NBA", entryCount: 2000, lineupSize: 8, salaryCap: 50000), includedGames: games,
            players: (1...8).map { .init(id: "p\($0)", name: "Player \($0)", team: "A", position: "PG", salary: 4000, projectedPoints: 20, gameID: "one") })
    }

    private func fixtureSession(empty: Bool = false, advance: Bool = false) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpcomingSlateFixtureProtocol.self]
        config.httpAdditionalHeaders = ["X-Empty-Prices": String(empty), "X-Advance-Listing": String(advance)]
        return URLSession(configuration: config)
    }
}

private final class UpcomingSlateFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let empty = request.value(forHTTPHeaderField: "X-Empty-Prices") == "true"
        let advance = request.value(forHTTPHeaderField: "X-Advance-Listing") == "true"
        var master: [String: Any] = [:]
        func game(_ a: String, _ h: String, _ date: String = "2099-01-09 00:00:00") -> [String: Any] {
            ["teamAwayHashtag": a, "teamHomeHashtag": h, "date": date]
        }
        func entry(_ id: String, _ type: String = "classic", _ start: String = "2099-01-08T19:00:00", games: [[String: Any]]? = nil, name: String = "Main") -> [String: Any] {
            ["name": name, "type": type, "start": start, "salaryCap": 50000, "slate_path": "https://fixture.test/\(id).json", "games": games ?? [game("A", "B"), game("C", "D")]]
        }
        let object: Any
        if url.path.hasSuffix("/scoreboard") {
            let teams = url.path.contains("eng.1") ? [("A", "B"), ("C", "D")] : [("E", "F"), ("G", "H")]
            object = ["events": teams.enumerated().map { index, pair in
                ["id": "game-\(index)", "name": "\(pair.0) at \(pair.1)", "date": "2099-01-09T00:00:00Z", "status": ["type": ["state": "pre"]],
                 "competitions": [["competitors": [["homeAway": "away", "team": ["abbreviation": pair.0]], ["homeAway": "home", "team": ["abbreviation": pair.1]]]]]] as [String: Any]
            }]
        } else if url.path.hasSuffix("-master.json") {
            if advance {
                if !url.path.contains("/2099/") {
                    master["advance"] = entry("advance", "classic", "2099-01-12T19:00:00", games: [game("A", "B", "2099-01-13 00:00:00"), game("C", "D", "2099-01-13 00:00:00")])
                    master["wrong-date"] = entry("wrong-date")
                }
            } else {
                master = ["past": entry("past", "classic", "2099-01-06T19:00:00"), "today": entry("today", "classic", "2099-01-07T19:00:00"),
                          "future-classic": entry("future-classic"), "future-showdown": entry("future-showdown", "showdown", games: [game("A", "B")]),
                          "unpriced": entry("unpriced"), "pickem": entry("pickem", "pickem"),
                          "mixed-days": entry("mixed-days", games: [game("A", "B"), game("C", "D", "2099-01-10 00:00:00")]),
                          "one-game-classic": entry("one-game-classic", games: [game("A", "B")]),
                          "epl": entry("epl", games: [game("A", "B"), game("C", "D")], name: "Future (EPL)"),
                          "ucl": entry("ucl", games: [game("A", "B"), game("C", "D")], name: "Future (UCL)")]
                if url.path.hasSuffix("soc-master.json") {
                    master = ["epl": entry("epl", name: "Future (EPL)"),
                              "epl-single": entry("epl-single", "showdown", games: [game("A", "B")], name: "A vs B"),
                              "ucl": entry("ucl", games: [game("E", "F"), game("G", "H")], name: "Future (UCL)"),
                              "mixed": entry("mixed", games: [game("A", "B"), game("E", "F")], name: "Interleague")]
                } else { master.removeValue(forKey: "epl"); master.removeValue(forKey: "ucl") }
            }
            object = ["draftkings": master]
        } else if empty || url.lastPathComponent == "unpriced.json" {
            object = []
        } else {
            object = (1...12).map { i in ["player": ["first_name": "Test", "last_name": "Player \(i)"], "schedule": ["salaries": [["salary": 3000 + i * 100]]]] as [String: Any] }
        }
        let data = try! JSONSerialization.data(withJSONObject: object)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Delay only board details to expose actual simultaneous URL requests, without
/// relying on an elapsed-time threshold or hitting external services.
private final class UpcomingDiscoveryConcurrencyProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var active = 0
    nonisolated(unsafe) private static var peak = 0
    nonisolated(unsafe) private static var requests = 0

    static func reset() { lock.withLock { active = 0; peak = 0; requests = 0 } }
    static func counts() -> (requests: Int, peak: Int) { lock.withLock { (requests, peak) } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let object: Any
        let detail = request.url!.pathExtension == "json" && !request.url!.path.hasSuffix("-master.json")
        if detail {
            Self.lock.withLock { Self.active += 1; Self.requests += 1; Self.peak = max(Self.peak, Self.active) }
            object = (1...12).map { ["player": ["first_name": "Player", "last_name": "\($0)"],
                                     "schedule": ["salaries": [["salary": 4000]]]] as [String: Any] }
        } else {
            let boards = Dictionary(uniqueKeysWithValues: (1...8).map { index in
                ("board-\(index)", ["name": "Main", "type": "classic", "salaryCap": 50000,
                    "start": "2099-01-08T19:00:00", "slate_path": "https://fixture.test/board-\(index).json",
                    "games": [["teamAwayHashtag": "A", "teamHomeHashtag": "B", "date": "2099-01-09 00:00:00"],
                              ["teamAwayHashtag": "C", "teamHomeHashtag": "D", "date": "2099-01-09 00:00:00"]]] as [String: Any])
            })
            object = ["draftkings": boards]
        }
        let data = try! JSONSerialization.data(withJSONObject: object)
        let respond: @Sendable () -> Void = { [self] in
            if detail { Self.lock.withLock { Self.active -= 1 } }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        if detail { DispatchQueue.global().asyncAfter(deadline: .now() + 0.05, execute: respond) }
        else { respond() }
    }
    override func stopLoading() {}
}
