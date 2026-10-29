import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct DFSHistoryFriendsTests {
    private let tid = "nba-20261027-sg-game-2000"
    private func entry(user: String = "friend", number: Int = 1, ids: [String] = ["nba-1", "nba-2"], contest: String? = nil) -> DFSEntryRecord {
        .init(id: "entry-\(user)-\(number)", tournamentID: contest ?? tid, userID: user, lineupPlayerIDs: ids,
            submittedAt: nil, lineupTotalPoints: 41, displayName: "OldName", lineupPlayerSalaries: ["nba-1": 10000],
            lineupPlayerNames: ["First Player", "Second Player"], lineupNumber: number)
    }
    private func result(_ id: String, user: String? = "friend", name: String = "TK", points: Double = 41,
                        ids: [String] = ["nba-1", "nba-2"], bot: Bool = false, contest: String? = nil) -> DFSTournamentResultRecord {
        .init(id: id, tournamentID: contest ?? tid, userID: user, entryName: name, lineupPlayerIDs: ids,
            lineupPlayerNames: ["First Player", "Second Player"], totalPoints: points,
            playerPoints: ["nba-1": 30, "nba-2": 11], playerSalaries: ["nba-1": 10000],
            rank: 999, rrDelta: 0, isCurrentUser: false, isBot: bot)
    }
    private var friend: DFSContestFriend { .init(id: "FRIEND", name: "TK", avatarURL: nil, entries: 1) }
    private func client(entries: [DFSEntryRecord] = [], inviter: String = "me", invitee: String = "friend") -> DFSHistoryFriendsStore.Client {
        .init(entries: { _, _ in entries }, contacts: .init(
            friendships: { _, _ in [] },
            invites: { _, _, _ in [.init(id: "challenge", tournamentID: tid, inviterID: inviter, inviteeID: invitee, status: "accepted", createdAt: nil)] },
            participants: { _, _, _ in Issue.record("History must use submitted and archived participants"); return [] },
            profiles: { ids, _ in ids.map { .init(id: $0, username: "TK", rrScore: nil, wins: nil, losses: nil, avatarUrl: nil) } }))
    }

    @Test func archivedFriendOutsideTopFiftyIsVisibleWithFinalScoreAndLineup() {
        let bots = (0..<100).map { result("bot-\($0)", user: nil, name: "Bot \($0)", points: 100, bot: true) }
        let rows = DFSHistoryFriends.rows(tournamentID: tid, friends: [friend], records: bots + [result("friend-result")], entries: [])
        #expect(rows.count == 1)
        #expect(rows.first?.rank == 101)
        #expect(rows.first?.points == 41)
        #expect(rows.first?.record?.lineupPlayerIDs == ["nba-1", "nba-2"])
    }

    @Test func challengedFriendsLoadFromArchivesInBothDirectionsWithoutLiveEntries() async {
        for (sender, recipient) in [("me", "friend"), ("friend", "me")] {
            let store = DFSHistoryFriendsStore(client: client(inviter: sender, invitee: recipient))
            await store.load(tournamentID: tid, records: [result("saved")], userID: "me", accessToken: "fixture")
            #expect(store.friends.map(\.id) == ["friend"])
            #expect(store.error == nil)
        }
    }

    @Test func legacyBotFlagAndMissingOwnerAreRecoveredUsingSavedNameAndPicks() {
        let legacy = result("legacy", user: nil, name: "OldName", bot: true)
        let rows = DFSHistoryFriends.rows(tournamentID: tid, friends: [friend], records: [legacy], entries: [entry()])
        #expect(rows.count == 1)
        #expect(rows.first?.record?.id == "legacy")
        #expect(rows.first?.points == legacy.totalPoints)
    }

    @Test func olderMultiLineupNameSuffixesRecoverTheCorrectResult() {
        for name in ["OldName #2", "OldName 2", "OldName (2)"] {
            let rows = DFSHistoryFriends.rows(tournamentID: tid, friends: [friend],
                records: [result("legacy-two", user: nil, name: name, bot: true)], entries: [entry(number: 2)])
            #expect(rows.first?.record?.id == "legacy-two")
            #expect(rows.first?.lineupNumber == 2)
        }
    }

    @Test func identicalPicksNeverClaimAnotherPersonsResultOrAnUnrelatedBot() {
        let records = [result("me", user: "me", name: "Me"), result("bot", user: nil, name: "Bot", bot: true)]
        let rows = DFSHistoryFriends.rows(tournamentID: tid, friends: [friend], records: records, entries: [entry()])
        #expect(rows.count == 1)
        #expect(rows.first?.record == nil)
        #expect(rows.first?.rank == nil)
        #expect(rows.first?.submitted?.userID == "friend")
    }

    @Test func everyLineupSurvivesEvenWhenTheirPicksAndScoresAreIdentical() {
        let records = [result("two", name: "TK #2"), result("one", name: "TK #1")]
        let rows = DFSHistoryFriends.rows(tournamentID: tid, friends: [friend], records: records, entries: [entry(number: 2), entry()])
        #expect(rows.map(\.lineupNumber) == [1, 2])
        #expect(Set(rows.compactMap { $0.record?.id }) == Set(["one", "two"]))
        #expect(rows.allSatisfy { $0.rank == 1 })
    }

    @Test func captainOrderingAndExactContestInstanceStaySeparate() {
        let records = [result("other-contest", contest: tid + "-i2"),
                       result("wrong-captain", user: nil, name: "OldName", ids: ["nba-2", "nba-1"], bot: true)]
        let rows = DFSHistoryFriends.rows(tournamentID: tid, friends: [friend], records: records, entries: [entry(), entry(contest: tid + "-i2")])
        #expect(rows.count == 1)
        #expect(rows.first?.record == nil)
    }

    @Test func missingFinalRecordShowsSavedEntryWithoutInventingAPlacement() {
        let rows = DFSHistoryFriends.rows(tournamentID: tid, friends: [friend], records: [], entries: [entry()])
        #expect(rows.first?.record == nil)
        #expect(rows.first?.points == 41)
        #expect(rows.first?.rank == nil)
    }

    @Test func failedLiveEntryReadKeepsAvailableArchivedResultsAndAllowsRetry() async {
        var reads = client()
        reads.entries = { _, _ in throw URLError(.notConnectedToInternet) }
        let store = DFSHistoryFriendsStore(client: reads)
        await store.load(tournamentID: tid, records: [result("saved")], userID: "me", accessToken: "fixture")
        #expect(store.friends.map(\.id) == ["friend"])
        #expect(store.error != nil)
        #expect(!store.isLoading)
    }

    @Test func acceptingAnInviteWithoutSubmittingDoesNotCreateAFinalResult() async {
        let store = DFSHistoryFriendsStore(client: client())
        await store.load(tournamentID: tid, records: [result("bot", user: nil, name: "Bot", bot: true)], userID: "me", accessToken: "fixture")
        #expect(store.friends.isEmpty)
    }

    @Test func signingOutCancelsPendingHistoryReadsBeforeLoadingContacts() async {
        var continuation: CheckedContinuation<[DFSEntryRecord], Never>?
        var contactReads = 0
        var reads = client()
        reads.entries = { _, _ in await withCheckedContinuation { continuation = $0 } }
        reads.contacts.friendships = { _, _ in contactReads += 1; return [] }
        let store = DFSHistoryFriendsStore(client: reads)
        let pending = Task { await store.load(tournamentID: tid, records: [result("saved")], userID: "me", accessToken: "fixture") }
        while continuation == nil { await Task.yield() }
        await store.load(tournamentID: tid, records: [], userID: nil, accessToken: nil)
        continuation?.resume(returning: [])
        await pending.value
        #expect(store.friends.isEmpty && store.entries.isEmpty)
        #expect(contactReads == 0)
        #expect(!store.isLoading)
    }

    @Test func competitionRanksRespectTiesAndTheWholeField() {
        let records = [result("top", user: nil, points: 100, bot: true), result("tie", user: nil, points: 41, bot: true), result("friend")]
        let rows = DFSHistoryFriends.rows(tournamentID: tid, friends: [friend], records: records, entries: [])
        #expect(rows.first?.rank == 2)
    }
}
