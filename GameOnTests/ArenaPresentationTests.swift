import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct ArenaPresentationTests {
    private func game(_ id: String, _ state: String = "pre") -> Match {
        Match(id: id, league: "NBA", awayTeam: "Miami Heat", homeTeam: "Boston Celtics", startsAt: .distantFuture,
              state: state, statusDetail: "", awayScore: nil, homeScore: nil, options: [],
              awayIdentity: .init(abbreviation: "MIA", logo: nil, color: nil),
              homeIdentity: .init(abbreviation: "BOS", logo: nil, color: nil))
    }

    @Test func filtersCountGamesAcrossAllMarkets() {
        let matches = [game("1", "in"), game("1|tot|217.5", "in"), game("2", "post"),
                       game("3"), game("4", "in"), game("5", "post"), game("6")]
        let picks = ["1|prop|123": "Over", "1|tot|217.5": "Under", "2|sprd|4.5": "Boston Celtics", "6": "Miami Heat"]
        let board = PickemBoard(matches: matches, pickIDs: picks.keys)
        #expect(board.games(for: nil).map(\.id) == ["1", "2", "3", "6"])
        #expect(board.games(for: "My picks").map(\.id) == ["1", "2", "6"])
        #expect(board.games(for: "Live").map(\.id) == ["1"])
        #expect(board.games(for: "Final").map(\.id) == ["2"])
        #expect(board.games(for: "NFL").isEmpty)
    }

    @Test func labelsKeepLinesAndRespectMissingOrAmbiguousCodes() {
        var match = game("1")
        #expect(PickemMarketRow.title("Miami Heat +3.5", game: match) == "MIA +3.5")
        #expect(PickemMarketRow.title("Under 214.5", game: match) == "Less 214.5")
        #expect(PickemMarketRow.title("Draw", game: match) == "Draw")
        match.awayIdentity = match.homeIdentity
        #expect(PickemMarketRow.title("Miami Heat +3.5", game: match) == "Miami Heat +3.5")
        match.homeIdentity = nil
        #expect(PickemMarketRow.title("Boston Celtics", game: match) == "Boston Celtics")
    }

    @Test func lobbyFiltersReflectWhatCanBeEntered() {
        #expect(DFSLobbyFormat.available(classic: false, singles: true) == [.all, .single, .friends])
        #expect(DFSLobbyFormat.available(classic: true, singles: false) == [.all, .classic, .friends])
        #expect(DFSLobbyFormat.available(classic: true, singles: true) == DFSLobbyFormat.allCases)
    }

    @Test func scheduleKeepsOvernightGamesButExcludesTomorrow() throws {
        let slate = DFSTournament(id: "nba-20990105-2000", title: "Main", league: "NBA", entryCount: 2000,
                                  lineupSize: 8, salaryCap: 50000)
        let midnight = try #require(DFSSlateDateScope.parseInstant("2099-01-06T05:00:00Z"))
        let games = [DFSSlateGame(id: "next", awayTeam: "A", homeTeam: "B", startTime: midnight.addingTimeInterval(4 * 3600)),
                     DFSSlateGame(id: "late", awayTeam: "C", homeTeam: "D", startTime: midnight)]
        #expect(DFSTournamentCard.games(for: slate, on: games).map(\.id) == ["late"])
    }

    @Test func contestDetailsUseTheSelectedSlateOnly() {
        let games = [DFSSlateGame(id: "2", awayTeam: "MIA", homeTeam: "BOS", startTime: .distantFuture),
                     DFSSlateGame(id: "1", awayTeam: "BKN", homeTeam: "TOR", startTime: .distantPast)]
        let window = DFSTournament(id: "night", title: "Night", league: "NBA", entryCount: 2000,
                                   lineupSize: 8, salaryCap: 50000, windowGameIDs: ["2"])
        let single = DFSTournament(id: "sg", title: "BKN @ TOR", league: "NBA", entryCount: 2,
                                   lineupSize: 6, salaryCap: 50000, isSingleGame: true, gameID: "1")
        #expect(DFSTournamentCard.games(for: window, on: games).map(\.id) == ["2"])
        #expect(DFSTournamentCard.games(for: single, on: games).map(\.id) == ["1"])
    }
}
