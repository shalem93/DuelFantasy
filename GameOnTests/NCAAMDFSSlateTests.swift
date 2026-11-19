import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct NCAAMDFSSlateTests {
    typealias Provider = ESPNNCAAMDFSSlateProvider
    typealias DK = RotoGrindersSalaryProvider.CBBSlate

    private let tip = ISO8601DateFormatter().date(from: "2026-11-02T23:00:00Z")!

    private func event(_ id: String, _ away: (String, String), _ home: (String, String),
                       at date: Date? = nil, state: String = "pre") -> Provider.Event {
        Provider.Event(id: id, date: date ?? tip, state: state,
                       away: .init(id: id + "a", abbreviation: away.0, nickname: away.1),
                       home: .init(id: id + "h", abbreviation: home.0, nickname: home.1))
    }

    private func game(_ away: (String, String), _ home: (String, String), at date: Date? = nil) -> DK.Game {
        DK.Game(away: .init(code: away.0, nickname: away.1), home: .init(code: home.0, nickname: home.1), start: date ?? tip)
    }

    @Test func neutralSiteGamesMatchWithTheSidesFlipped() throws {
        // DK UF @ MIA; ESPN lists the neutral-site game as MIA vs FLA.
        let events = [event("1", ("NDMD", "Gators"), ("DEL", "Blue Hens")),
                      event("2", ("MIA", "Hurricanes"), ("FLA", "Gators"))]
        let match = try #require(Provider.match(game(("UF", "Gators"), ("MIA", "Hurricanes")), in: events))
        #expect(match.event.id == "2")
        #expect(match.swapped)
    }

    @Test func aSharedNicknameAtTheSameTipIsNotEnough() throws {
        // Three "Tigers" and two "Cougars" tipped at the same minute.
        let events = [event("1", ("JKST", "Tigers"), ("TTU", "Red Raiders")),
                      event("2", ("MEM", "Tigers"), ("ISU", "Cyclones")),
                      event("3", ("LAS", "Explorers"), ("HOU", "Cougars"))]
        #expect(Provider.match(game(("MEM", "Tigers"), ("ISU", "Cyclones")), in: events)?.event.id == "2")
        #expect(Provider.match(game(("OSU", "Buckeyes"), ("BYU", "Cougars")), in: events) == nil)
        // Codes differ (ILLST/ILST, STMRY/SMC) but both nicknames agree.
        let gaels = [event("4", ("ILST", "Redbirds"), ("SMC", "Gaels"))]
        #expect(Provider.match(game(("ILLST", "Redbirds"), ("STMRY", "Gaels")), in: gaels)?.event.id == "4")
        // Same teams on another day.
        #expect(Provider.match(game(("MEM", "Tigers"), ("ISU", "Cyclones"), at: tip.addingTimeInterval(86_400)), in: events) == nil)
    }

    @Test func liveDayStaysUpThenTheNextDayToEnter() {
        let tonight = event("1", ("A", "a"), ("B", "b"), state: "in")
        let tomorrow = event("2", ("C", "c"), ("D", "d"), at: tip.addingTimeInterval(86_400))
        let evening = tip.addingTimeInterval(2 * 3600)
        #expect(Provider.slateDay([tonight, tomorrow], now: evening) == "20261102")
        let done = event("1", ("A", "a"), ("B", "b"), state: "post")
        #expect(Provider.slateDay([done, tomorrow], now: evening.addingTimeInterval(4 * 3600)) == "20261103")
        #expect(Provider.slateDay([done], now: evening) == "20261102")
        #expect(Provider.slateDay([], now: evening) == nil)
    }

    @Test func rosterNamesIgnoreSuffixesHyphensAndPunctuation() {
        #expect(Provider.nameKey("Preston Murphy Jr.") == Provider.nameKey("Preston Murphy"))
        #expect(Provider.nameKey("Jahmari Hamilton-Brown") == Provider.nameKey("Jahmari Hamilton Brown"))
        #expect(Provider.nameKey("TJ St. Louis") == Provider.nameKey("T.J. St Louis"))
        #expect(Provider.nameKey("Bruce Branch III") == "brucebranch")
    }

    @Test func projectionsComeFromPriceUntilThereAreAverages() {
        #expect(Provider.projection(classicSalary: 3000) == 2.5)
        #expect(Provider.projection(classicSalary: 10300) == 39)
        #expect(Provider.projection(classicSalary: 2000) == 0)
    }

    @Test func scoreboardDatesWithoutSecondsParse() throws {
        let payload: [String: Any] = ["events": [[
            "id": "401909784", "date": "2026-11-03T01:00Z",
            "competitions": [[
                "status": ["type": ["state": "in"]],
                "competitors": [
                    ["homeAway": "home", "team": ["id": "2305", "abbreviation": "KU", "name": "Jayhawks"]],
                    ["homeAway": "away", "team": ["id": "2230", "abbreviation": "FOR", "name": "Rams"]],
                ],
            ]],
        ]]]
        let parsed = try #require(Provider.parseEvents(payload).first)
        #expect(parsed.date == ISO8601DateFormatter().date(from: "2026-11-03T01:00:00Z"))
        #expect(parsed.away.abbreviation == "FOR")
        #expect(parsed.home.nickname == "Jayhawks")
        #expect(parsed.state == "in")
    }

    @Test func collegeClassicSlotsTakeGuardsForwardsAndSwingmen() {
        func fits(_ positions: [String]) -> Bool {
            DFSSlotMatcher.match(playerCount: positions.count, slots: NBARosterSlots.collegeClassic) { i, slot in
                DFSBotGenerator.playerMatchesSlot(
                    DFSPlayer(id: "\(i)", name: "P\(i)", team: "T", position: positions[i], salary: 3000, projectedPoints: 1),
                    slot: slot, sport: "NCAAM")
            }.compactMap { $0 }.count == positions.count
        }
        #expect(fits(["G", "G", "G", "F", "F", "F", "G/F", "G/F"]))
        #expect(fits(["G", "G", "G", "G", "F", "F", "F", "F"]))
        #expect(fits(["F", "F", "F", "F", "F", "G", "G", "G"]))
        #expect(!fits(["G", "G", "G", "G", "G", "G", "F", "F"]))
    }

    @Test func botsDraftValidCollegeLineups() async {
        let shapes = ["G", "G", "F", "F", "G/F"]
        var players: [DFSPlayer] = []
        for i in 0..<240 {
            let salary = 3000 + (i * 7919 % 74) * 100
            var p = DFSPlayer(id: "ncaam-\(i)", name: "P\(i)", team: "T\(i % 20)", position: shapes[i % shapes.count],
                              salary: salary, projectedPoints: Provider.projection(classicSalary: salary), gameID: "g\(i % 10)")
            p.isConfirmedActive = true
            players.append(p)
        }
        let byID = Dictionary(uniqueKeysWithValues: players.map { ($0.id, $0) })
        let gen = DFSBotGenerator(sport: "NCAAM", activeTournamentID: "ncaam-20261103-2000", poolRevision: 1,
                                  slateGames: [], startedGameIDs: [], poolsCache: DFSBotGenPoolsCache())
        let lineups = await Task.detached {
            (0..<200).map { _ in gen.generateBotLineup(from: players, salaryCap: 50000, lineupSize: 8, rosterSlots: NBARosterSlots.collegeClassic) }
        }.value
        for ids in lineups {
            #expect(ids.count == 8 && Set(ids).count == 8)
            for (slot, id) in zip(NBARosterSlots.collegeClassic, ids) {
                #expect(NBARosterSlots.fits(byID[id]?.position ?? "", slot: slot), "\(id) \(byID[id]?.position ?? "?") in \(slot)")
            }
            #expect(ids.reduce(0) { $0 + (byID[$1]?.salary ?? 0) } <= 50000)
        }
        #expect(Set(lineups.map { $0.sorted() }).count > 150)
    }

    @Test func singleGamesUseDKShowdownPricesOrTheCollegeCurve() throws {
        let games = [DFSSlateGame(id: "sd", awayTeam: "SHSU", homeTeam: "ALA", startTime: tip, state: "pre"),
                     DFSSlateGame(id: "est", awayTeam: "WOF", homeTeam: "TENN", startTime: tip, state: "pre")]
        func roster(_ game: String, _ salaries: [Int]) -> [DFSPlayer] {
            salaries.enumerated().map { i, salary in
                DFSPlayer(id: "ncaam-\(game)\(i)", name: "\(game) Player\(i)", team: game, position: i % 2 == 0 ? "G" : "F",
                          salary: salary, projectedPoints: 10, gameID: game)
            }
        }
        let main = roster("sd", [10300, 9100, 7100, 5200, 4500, 3500, 3000]) + roster("est", [9800, 8000, 6000, 4800, 3800, 3000])
        // DK's showdown skips the $3,000 player.
        var showdown: [String: Int] = [:]
        for (player, price) in zip(main.prefix(6), [13400, 12000, 9800, 7400, 5800, 3400]) {
            showdown[RotoGrindersSalaryProvider.normalizeName(player.name)] = price
        }
        let (tournaments, pools) = buildMultiTournamentSlate(
            baseID: "ncaam-20261102", league: "NCAAM", mainSalaryCap: 50000, mainLineupSize: 8,
            mainRosterSlots: NBARosterSlots.collegeClassic, isSingleGameSlate: false, includedGames: games,
            mainPlayers: main, perGameShowdownSalaries: ["sd": showdown])
        let grand = try #require(tournaments.first { $0.id == "ncaam-20261102-2000" })
        #expect(grand.rosterSlots == NBARosterSlots.collegeClassic)
        #expect(grand.lineupSize == 8)
        #expect(tournaments.contains { $0.id == "ncaam-20261102-sg-sd-2000" })
        #expect(tournaments.contains { $0.id == "ncaam-20261102-sg-est-2000" })
        #expect(pools["sd"]?.map(\.salary) == [13400, 12000, 9800, 7400, 5800, 3400])
        #expect(pools["est"]?.map(\.salary) == [12800, 11200, 8800, 6600, 4400, 1000])
    }
}
