import Foundation
import Testing
@testable import DuelFantasy

@MainActor struct DFSProfileActivityTests {
    private let now = ISO8601DateFormatter().date(from: "2026-11-04T13:00:00Z")!
    private func tournament(_ id: String = "nba-20261103-2000", start: Date? = nil, settled: Bool = false) -> DFSTournamentRecord {
        .init(id: id, title: "NBA Grand Tournament", league: "NBA", lockTime: start ?? now.addingTimeInterval(-3600),
            isSettled: settled, totalEntries: 2000, isSingleGame: false)
    }
    private func entry(_ id: String, tournament: DFSTournamentRecord? = nil, user: String = "target", number: Int = 1, submitted: Date? = nil) -> DFSProfileParticipationRecord {
        let t = tournament ?? self.tournament()
        return .init(id: id, tournamentID: t.id, userID: user, submittedAt: submitted ?? now,
                     lineupTotalPoints: 120, lineupNumber: number, tournament: t)
    }
    private func result(_ id: String, tid: String = "nba-20261103-2000", user: String? = "target", number: Int = 1,
                        current: Bool = false, bot: Bool = false, created: Date? = nil) -> DFSTournamentResultRecord {
        .init(id: id, tournamentID: tid, userID: user, entryName: number == 1 ? "TK" : "TK #\(number)",
            lineupPlayerIDs: [], lineupPlayerNames: [], totalPoints: 120, playerPoints: nil, playerSalaries: nil,
            rank: 60, rrDelta: 20, isCurrentUser: current, isBot: bot, createdAt: created ?? now)
    }
    private func visible(_ entries: [DFSProfileParticipationRecord], results: [DFSTournamentResultRecord] = [], excluded: Set<String> = []) -> [DFSProfileParticipationRecord] {
        DFSProfileActivity.participation(entries, results: results, userID: "target", now: now, excluded: excluded)
    }
    private func query(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
    }

    @Test func historyQueryUsesTheOwnerAndDoesNotRequireTheSettlingClientsFlag() throws {
        let url = try SupabaseService.userDFSHistoryURL(userID: "target", limit: 200, offset: 400)
        let q = query(url)
        #expect(url.path.hasSuffix("dfs_tournament_results"))
        #expect(q["user_id"] == "eq.target")
        #expect(q["is_current_user"] == nil)
        #expect(q["limit"] == "200" && q["offset"] == "400")
    }

    @Test func publicParticipationQueryUsesContestDatesAndRequestsNoPicksOrBotField() throws {
        let q = query(try SupabaseService.profileDFSParticipationURL(userID: "target", now: now, limit: 200, offset: 200))
        #expect(q["user_id"] == "eq.target")
        #expect(q["tournament.lock_time"] == "gte.2026-10-28T13:00:00Z")
        #expect(q["submitted_at"] == nil && q["tournament.is_settled"] == nil)
        #expect(q["offset"] == "200" && q["order"] == "submitted_at.desc.nullslast,id.asc")
        let fields = try #require(q["select"])
        #expect(fields.contains("tournament:dfs_tournaments!inner") && fields.contains("lineup_total_points"))
        #expect(!fields.contains("lineup_player") && !fields.contains("player_salaries") && !fields.contains("bot_field"))
    }

    @Test func sharedSettlementResultsBelongToTheirOwnerEvenWhenTheFlagIsFalse() {
        let rows = [result("november", current: false), result("viewer", user: "viewer", current: true),
                    result("bot", bot: true), result("legacy-without-owner", user: nil, current: true)]
        #expect(DFSProfileActivity.results(rows, userID: "TARGET").map(\.id) == ["november"])
    }

    @Test func partialUploadDoesNotDisplayAFinalOnAnotherProfile() {
        let contest = tournament()
        let rows = [result("partial")]
        #expect(DFSProfileActivity.results(rows, userID: "target", tournaments: [contest.id: contest]).isEmpty)
        #expect(visible([entry("entered", tournament: contest)]).map(\.id) == ["entered"])
        let final = tournament(settled: true)
        #expect(DFSProfileActivity.results(rows, userID: "target", tournaments: [final.id: final]).map(\.id) == ["partial"])
    }

    @Test func regradedResultsKeepTheLatestVersionOfEveryLineup() {
        let rows = [result("old", created: now.addingTimeInterval(-1)), result("new"), result("second", number: 2)]
        #expect(Set(DFSProfileActivity.results(rows, userID: "target").map(\.id)) == ["new", "second"])
    }

    @Test func activeEntriesLeadAndUpcomingEntriesAreSoonestFirstAcrossSports() {
        let near = tournament("ucl-20261104-2000", start: now.addingTimeInterval(3600))
        let far = tournament("nfl-20261105-2000", start: now.addingTimeInterval(86400))
        let rows = visible([entry("far", tournament: far), entry("near-2", tournament: near, number: 2),
                            entry("active"), entry("near-1", tournament: near)])
        #expect(rows.map(\.id) == ["active", "near-1", "near-2", "far"])
    }

    @Test func aFinalResultReplacesOnlyTheSameOwnersExactSubmittedLineup() {
        let entries = [entry("one"), entry("two", number: 2)]
        #expect(visible(entries, results: [result("finished", current: false)]).map(\.id) == ["two"])
        #expect(visible(entries, results: [result("someone-else", user: "viewer", current: true)]).count == 2)
    }

    @Test func settledContestWithoutAnOwnersPublishedResultStaysVisibleAsPending() {
        let row = entry("pending", tournament: tournament(settled: true))
        #expect(visible([row]).first?.status(at: now) == .pending)
        #expect(visible([row], results: [result("published")]).isEmpty)
    }

    @Test func anAdvanceEntryRemainsUpcomingRegardlessOfWhenItWasSubmitted() {
        let row = entry("advance", tournament: tournament(start: now.addingTimeInterval(86400)), submitted: now.addingTimeInterval(-30 * 86400))
        #expect(visible([row]).count == 1)
        #expect(row.status(at: now) == .upcoming)
        #expect(row.status(at: now.addingTimeInterval(86401)) == .active)
    }

    @Test func fantasyPrivateExcludedAndOtherOwnersEntriesDoNotAppearInPublicDFS() {
        let rows = [entry("valid"), entry("other", user: "viewer"),
                    entry("fantasy", tournament: tournament("us_open-atp-2026")),
                    entry("private", tournament: tournament("nba-20261103-2000#group-private")),
                    entry("excluded", tournament: tournament("nba-bad-2000"))]
        #expect(visible(rows, excluded: ["nba-bad-2000"]).map(\.id) == ["valid"])
    }

    @Test func joinedMetadataDecodesWithoutLineupIdentities() throws {
        let json = """
        [{"id":"entry","tournament_id":"nfl-20261105-2000","user_id":"target","submitted_at":null,
          "lineup_number":2,"lineup_total_points":null,
          "tournament":{"id":"nfl-20261105-2000","title":"JAX @ BAL","league":"NFL",
                        "lock_time":"2026-11-06T01:15:00Z","is_settled":false,"total_entries":2000,"is_single_game":true}}]
        """
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let rows = try decoder.decode([DFSProfileParticipationRecord].self, from: Data(json.utf8))
        #expect(rows.count == 1 && rows[0].tournament.title == "JAX @ BAL")
        #expect(rows[0].lineupNumber == 2 && rows[0].lineupTotalPoints == nil)
        #expect(rows[0].status(at: now) == .upcoming)
    }
}
