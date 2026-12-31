import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct CFBRosterTests {
    private let name = "Demond Williams Jr."
    private let gameID = "401874411"
    private var provider: ESPNNCAAFBDFSSlateProvider {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CFBRosterFixture.self]
        return ESPNNCAAFBDFSSlateProvider(session: URLSession(configuration: config))
    }

    @Test func rosterIncludesPricedStartersBeyondTheDefaultPage() async throws {
        let roster = await provider.fetchNCAAFBRoster(
            teamID: "264", teamAbbreviation: "WASH", gameID: gameID, ratings: [:])
        let qb = try #require(roster.first { $0.id == "cfb-5079653" })
        #expect(qb.name == name && qb.position == "QB")
        #expect(qb.team == "WASH" && qb.gameID == gameID)
        #expect(roster.count == 2)
    }

    @Test func partialRosterUsesTheCorrectSchoolGameAndSlatePrice() async throws {
        // A namesake at another school must neither hide nor replace the missing QB.
        let namesake = DFSPlayer(id: "cfb-other", name: name, team: "ASU", position: "WR",
                                 salary: 3400, projectedPoints: 0, gameID: gameID)
        let key = RotoGrindersSalaryProvider.normalizeName(name)
        let priced = RotoGrindersSalaryProvider.DKPricedEntry(
            name: name, normalizedName: key, team: "UW", position: "QB", salary: 11000)
        let players = await provider.supplementMissingDKContributors(
            into: [namesake], priced: [priced],
            teamRefs: [("9", "ASU"), ("264", "WASH")],
            teamToGameID: ["ASU": gameID, "WASH": gameID], slateSalaries: [key: 8200])
        #expect(players.count == 2)
        let vm = DFSViewModel(sport: "CFB")
        vm.players = players
        vm.selectedGameFilter = gameID
        vm.selectedPositionFilter = "QB"
        vm.searchText = "Demond"
        #expect(vm.filteredPlayers.map(\.id) == ["cfb-5079653"])
        let qb = try #require(vm.filteredPlayers.first)
        #expect(qb.team == "WASH" && qb.salary == 8200 && qb.isConfirmedActive)
    }
}

// Reduced ASU–Washington responses. ESPN's 100-player page omitted Williams.
private final class CFBRosterFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let body: String
        if url.path.hasSuffix("/teams/264/roster") {
            let limit = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "limit" }?.value
            let extra = (Int(limit ?? "") ?? 100) >= 104
                ? #",{"id":"5079653","displayName":"Demond Williams Jr.","position":{"abbreviation":"QB"}}"# : ""
            body = #"{"athletes":[{"items":[{"id":"5148598","displayName":"Dash Beierly","position":{"abbreviation":"QB"}}\#(extra)]}]}"#
        } else if url.path.hasSuffix("/search") {
            body = """
            {"items":[
              {"league":"college-football","id":"other","displayName":"Demond Williams Jr.","teamRelationships":[{"core":{"id":"9"}}]},
              {"league":"college-football","id":"5079653","displayName":"Demond Williams Jr.","teamRelationships":[{"core":{"id":"264"}}]}
            ]}
            """
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
struct CFBLiveLineupTests {
    private let slots = ["QB", "RB", "RB", "WR", "WR", "WR", "FLEX", "SFLEX"]
    private let tid = "cfb-20261230-2000"

    private func contest(_ positions: [String], template: [String]? = nil) -> DFSViewModel {
        let vm = DFSViewModel(sport: "CFB")
        vm.tournaments = [.init(id: tid, title: "CFB", league: "CFB", entryCount: 2000,
            lineupSize: 8, salaryCap: 50000, rosterSlots: template)]
        vm.activeTournamentID = tid
        vm.players = positions.enumerated().map { i, position in
            DFSPlayer(id: "p\(i)", name: "Player \(i)", team: "AUB",
                      position: position, salary: 7000 - 300 * i, projectedPoints: 12, gameID: "game")
        }
        vm.selectedPlayerIDs = Set(vm.players.map(\.id))
        return vm
    }

    @Test func reopenedSalaryOrderedRosterMatchesDraftIncludingSuperflex() {
        let positions = ["QB", "QB", "WR", "WR", "RB", "RB", "WR", "WR"]
        let draft = contest(positions, template: slots)
        let live = contest(positions)
        let original = live.selectedPlayers.map(\.id)
        #expect(live.tournament?.rosterSlots == slots)
        let rows = live.liveSelectedLineup
        #expect(rows.map(\.slot) == slots)
        #expect(rows.map(\.player.id) == draft.slotStatus.compactMap { $0.player?.id })
        #expect(rows.first?.player.id == "p0")
        #expect(rows.last?.player.id == "p1")
        #expect(rows.last?.player.position == "QB")
        #expect(live.selectedPlayers.map(\.id) == original)
    }

    @Test func leaderboardMatchesOneQBAndFiveReceiversBeforeHidingUnstartedPlayers() {
        let vm = contest(["WR", "WR", "WR", "RB", "WR", "WR", "QB", "RB"], template: [])
        let pool = Dictionary(uniqueKeysWithValues: vm.players.map { ($0.id, $0) })
        let ids = vm.players.map(\.id)
        let rows = vm.arrangedLineupForDisplay(ids, pool: pool)
        #expect(rows.map(\.slot) == slots)
        #expect(rows.map(\.playerID) == ["p6", "p3", "p7", "p0", "p1", "p2", "p4", "p5"])
        #expect(Set(rows.map(\.playerID)) == Set(ids))
    }

    @Test func savedOrderSurvivesPartialPoolButCannotRestoreASwappedOutPlayer() {
        let vm = contest(["QB", "QB", "WR", "WR", "RB", "RB", "WR", "TE"], template: slots)
        let saved = ["p1", "p5", "p4", "p2", "p3", "p6", "p7", "p0"]
        vm.userID = "me"
        vm.userEntryRecords[tid] = [.init(id: "entry", tournamentID: tid, userID: "me",
            lineupPlayerIDs: saved, submittedAt: nil, lineupTotalPoints: nil, displayName: nil,
            lineupPlayerSalaries: nil, lineupPlayerNames: nil, lineupNumber: 1)]
        #expect(vm.liveSelectedLineup.map(\.player.id) == saved)
        let partial = Dictionary(uniqueKeysWithValues: vm.players.filter { $0.id != "p1" }.map { ($0.id, $0) })
        #expect(vm.arrangedLineupForDisplay(saved, pool: partial).map(\.playerID) == saved)
        vm.players.append(DFSPlayer(id: "new", name: "New player", team: "UTAH", position: "RB", salary: 4500, projectedPoints: 1))
        vm.selectedPlayerIDs.remove("p1")
        vm.selectedPlayerIDs.insert("new")
        #expect(Set(vm.liveSelectedLineup.map(\.player.id)) == vm.selectedPlayerIDs)
        #expect(vm.liveSelectedLineup.map(\.slot) == slots)
    }

    @Test func earlyOnlyCourtVision32DoesNotUseBrownToFillTheMissingRB() {
        // Dec 30 saved order. Only Keyjuan Brown is a running back.
        let positions = ["WR", "WR", "WR", "QB", "RB", "WR", "TE", "QB"]
        let vm = contest(positions)
        let pool = Dictionary(uniqueKeysWithValues: vm.players.map { ($0.id, $0) })
        let rows = vm.arrangedLineupForDisplay(vm.players.map(\.id), pool: pool)
        #expect(rows.map(\.playerID) == ["p3", "p4", "p0", "p1", "p2", "p5", "p7", "p6"])
        #expect(rows.map(\.slot) == ["QB", "RB", "WR", "WR", "WR", "FLEX", "SFLEX", "TE"])
        let layout = vm.cfbLineupLayout(vm.players.map(\.id), pool: pool)
        #expect(layout.slots.map(\.slot) == slots)
        #expect(layout.slots.map(\.index) == [3, 4, nil, 0, 1, 2, 5, 7])
        #expect(layout.additional.map(\.index) == [6])
        #expect(!CFBRosterSlots.isDraftOrder(rows.map { pool[$0.playerID]!.position }))
        // A late receiver can be absent from the active early window but
        // still present in the full slate. It must not be marked Reserved RB.
        let partial = pool.filter { $0.key != "p1" }
        let masked = vm.arrangedLineupForDisplay(vm.players.map(\.id), pool: partial)
        #expect(masked.map(\.slot) == rows.map(\.slot))
        #expect(masked.map(\.playerID) == rows.map(\.playerID))
        let archive = CFBRosterSlots.layout(positions).picks
        #expect(archive.first { $0.index == 7 }?.slot == "SFLEX")
        #expect(archive.first { $0.index == 3 }?.slot == "QB")
        #expect(archive.map(\.slot) == rows.map(\.slot))
    }

    @Test func halfCourtHero1504KeepsBothMissingRBSlotsAndSeparatesExtraPicks() {
        // Three QBs, four WRs and one TE. Picks 4 and 7 had not kicked off.
        let positions = ["WR", "QB", "WR", "WR", "QB", "QB", "TE", "WR"]
        let vm = contest(positions)
        let ids = vm.players.map(\.id)
        let visible = vm.players.filter { !["p4", "p7"].contains($0.id) }
        let pool = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
        let live = vm.cfbLineupLayout(ids, pool: pool)
        #expect(live.slots.map(\.slot) == slots)
        #expect(live.slots.map(\.index) == [1, nil, nil, 0, 2, 3, 6, 5])
        #expect(live.additional.map(\.index) == [4, 7])
        #expect(live.additional.map(\.slot) == ["QB", "WR"])
        let scores = [14.2, 16.5, 13.9, 20.9, 0.0, 54.6, 27.9, 0.0]
        let revealed = vm.cfbLineupLayout(ids, pool: Dictionary(uniqueKeysWithValues: vm.players.map { ($0.id, $0) }))
        for layout in [live, revealed, CFBRosterSlots.layout(positions)] {
            #expect(layout.slots.map(\.index) == live.slots.map(\.index))
            #expect(layout.slots.map(\.slot) == slots)
            #expect(layout.picks.map(\.index).sorted() == Array(ids.indices))
            #expect(layout.slots[1].index == nil && layout.slots[2].index == nil)
            #expect(layout.additional.count == 2)
            let total = layout.picks.reduce(0.0) { $0 + scores[$1.index] }
            #expect(abs(total - 148.0) < 0.001)
        }
    }

    @Test func legalClassicLineupsDoNotMoveAsReservedPlayersStart() {
        for positions in [["QB", "RB", "RB", "WR", "WR", "WR", "TE", "QB"],
                          ["WR", "QB", "WR", "RB", "WR", "QB", "WR", "RB"]] {
            let original = CFBRosterSlots.layout(positions)
            let vm = contest(positions)
            let visible = vm.players.enumerated().filter { ![0, 1, 5].contains($0.offset) }.map(\.element)
            let pool = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
            let masked = vm.cfbLineupLayout(vm.players.map(\.id), pool: pool)
            #expect(masked.slots.map(\.slot) == slots)
            #expect(masked.slots.map(\.index) == original.slots.map(\.index))
            #expect(masked.additional.isEmpty)
        }
    }

    @Test func missingPositionsAndExcessQBsNeverTurnKnownQBsIntoSkillPlayers() {
        for positions in [["WR", "QB", "TE", "QB", "RB", "QB", "WR", "WR"],
                          ["WR", "UTIL", "QB", "WR", "WR", "RB", "TE", "QB"],
                          ["RB", "RB", "RB", "TE", "WR", "WR", "WR", "WR"]] {
            let rows = CFBRosterSlots.layout(positions).picks
            #expect(rows.map(\.index).sorted() == Array(positions.indices))
            for row in rows where positions[row.index] != "UTIL" {
                #expect(CFBRosterSlots.fits(positions[row.index], slot: row.slot))
            }
        }
    }

    @Test func templateFreeCFBBotDraftsRequireAllEightSlots() async {
        let vm = contest(["WR", "WR", "WR", "QB", "RB", "WR", "TE", "QB", "RB", "RB", "WR", "WR"])
        let gen = vm.makeBotGenerator()
        let pool = vm.players
        let byID = Dictionary(uniqueKeysWithValues: pool.map { ($0.id, $0.position) })
        let drafts = await Task.detached {
            (0..<32).map { _ in gen.generateBotLineup(from: pool, salaryCap: 50000, lineupSize: 8) }
        }.value
        for ids in drafts {
            #expect(Set(ids).count == 8)
            #expect(CFBRosterSlots.isDraftOrder(ids.map { byID[$0] ?? "" }))
        }
        let shortRB = Array(pool.prefix(8))
        let rejected = await Task.detached {
            gen.generateBotLineup(from: shortRB, salaryCap: 50000, lineupSize: 8, rosterSlots: [])
        }.value
        #expect(rejected.isEmpty)
    }

    @Test func classicEligibilityChecksTheActualEightPicksInAnyOrder() {
        let positions = ["q1":"QB", "q2":"QB", "q3":"QB", "r1":"RB", "r2":"RB",
                         "w1":"WR", "w2":"WR", "w3":"WR", "w4":"WR", "t":"TE", "k":"K"]
        let valid = ["w1","q1","w2","w3","q2","r1","t","r2"]
        #expect(CFBRosterSlots.canFillClassic(valid, positions: positions))
        #expect(CFBRosterSlots.canFillClassic(["t","q1","w2","w4","r2","w3","r1","w1"], positions: positions))
        for invalid in [["w1","q1","w2","w3","q2","q3","t","w4"],
                        ["w1","q1","w2","w3","q2","r1","t","w4"],
                        ["q1","r1","r2","w1","w2","w3","t","q3","q2"],
                        ["q1","r1","r1","w1","w2","w3","t","q2"],
                        ["q1","r1","r2","w1","w2","w3","k","q2"],
                        ["q1","r1","r2","w1","w2","w3","missing","q2"]] {
            #expect(!CFBRosterSlots.canFillClassic(invalid, positions: positions))
        }
    }

    @Test func aCorrectedBotFieldReplacesAnInvalidLockedCacheWithoutChangingHumans() throws {
        let id = "cfb-20261230-early-test-\(UUID().uuidString)"
        defer { LockedTournamentDiskCache.remove(id) }
        let vm = DFSViewModel(sport: "CFB")
        let t = DFSTournament(id: id, title: "Early Only", league: "CFB", entryCount: 2, lineupSize: 8, salaryCap: 50000)
        vm.tournaments = [t]
        vm.activeTournamentID = id
        let positions = ["q1":"QB", "q2":"QB", "q3":"QB", "r1":"RB", "r2":"RB",
                         "w1":"WR", "w2":"WR", "w3":"WR", "w4":"WR", "t":"TE"]
        let incorrect = ["w1","q1","w2","w3","q2","q3","t","w4"]
        let corrected = ["q1","r1","r2","w1","w2","w3","t","q2"]
        let bot = DFSFieldEntry(id: UUID(), name: "HalfCourtHero #1504", playerIDs: incorrect, isCurrentUser: false)
        let own = DFSFieldEntry(id: UUID(), name: "You", playerIDs: Array(corrected.reversed()), isCurrentUser: true)
        vm.fieldEntries = [own, bot]
        func record(_ ids: [String]) -> DFSTournamentRecord {
            .init(id: id, title: t.title, league: t.league, lockTime: .distantPast,
                  botField: [.init(name: bot.name, playerIDs: ids)], isSingleGame: false, playerPositions: positions)
        }
        LockedTournamentDiskCache.save(record(incorrect))
        #expect(LockedTournamentDiskCache.load(id) == nil)
        #expect(!vm.adoptPregameField(record(incorrect), for: t, revision: 7))
        #expect(vm.adoptPregameField(record(corrected), for: t, revision: 8))
        #expect(vm.fieldEntries.contains(own))
        #expect(vm.fieldEntries.first { $0.id == bot.id }?.playerIDs == corrected)
        #expect(!vm.adoptPregameField(record(incorrect), for: t, revision: 7))
        LockedTournamentDiskCache.save(record(corrected))
        #expect(LockedTournamentDiskCache.load(id)?.botField?.first?.playerIDs == corrected)
    }

    @Test func singleGameKeepsCaptainAndNativePositions() {
        let vm = contest(["QB", "QB", "RB", "RB", "WR", "K"])
        vm.tournaments = [.init(id: tid, title: "Showdown", league: "CFB", entryCount: 2000,
            lineupSize: 6, salaryCap: 50000, rosterSlots: ["MVP", "FLEX", "FLEX", "FLEX", "FLEX", "FLEX"],
            isSingleGame: true, tournamentType: .singleGame, gameID: "game")]
        vm.singleGamePlayers["game"] = vm.players
        vm.mvpPlayerID = "p2"
        let ids = vm.selectedPlayers.map(\.id)
        #expect(ids.first == "p2")
        #expect(vm.liveSelectedLineup.map(\.player.id) == ids)
        #expect(vm.liveSelectedLineup.map(\.slot) == vm.selectedPlayers.map(\.position))
        let pool = Dictionary(uniqueKeysWithValues: vm.players.map { ($0.id, $0) })
        #expect(vm.arrangedLineupForDisplay(ids, pool: pool).map(\.playerID) == ids)
    }
}
