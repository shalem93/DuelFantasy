import Foundation
import Testing
@testable import DuelFantasy

@MainActor private final class ProfilePreviewStub: PlayerProfilePreviewService {
    var rows: [FriendshipRecord] = []
    var sends = 0
    var accepts: [String] = []
    var failRead = false
    var failWrite = false
    var saveThenFail = false
    var failScores = false
    var sendDelay = false
    var acceptNoop = false
    func profile(userID: String, token: String) async throws -> DFSProfileRecord? {
        .init(id: userID, username: "TinyPP", rrScore: 3400, wins: 12, losses: 8, avatarUrl: nil)
    }
    func breakdown(userID: String, totalRR: Int, token: String) async throws -> PlayerRRBreakdown {
        if failScores { throw URLError(.notConnectedToInternet) }
        return .init(pickem: 100, dfs: 200, fantasy: 100)
    }
    func friendships(viewerID: String, token: String) async throws -> [FriendshipRecord] {
        if failRead { throw URLError(.notConnectedToInternet) }
        return rows
    }
    func send(viewerID: String, userID: String, token: String) async throws {
        sends += 1
        if sendDelay { try await Task.sleep(for: .milliseconds(50)) }
        if !failWrite || saveThenFail {
            rows.append(.init(id: "request", requesterID: viewerID, addresseeID: userID, status: "pending", createdAt: nil))
        }
        if failWrite { throw URLError(.networkConnectionLost) }
    }
    func accept(id: String, token: String) async throws {
        accepts.append(id)
        if failWrite { throw URLError(.networkConnectionLost) }
        if acceptNoop { return }
        rows = rows.map { $0.id == id ? .init(id: id, requesterID: $0.requesterID, addresseeID: $0.addresseeID, status: "accepted", createdAt: nil) : $0 }
    }
}

@Suite(.serialized) @MainActor
struct PlayerProfilePreviewTests {
    private func record(_ status: String = "pending", from: String = "viewer", to: String = "target") -> FriendshipRecord {
        .init(id: "real-id", requesterID: from, addresseeID: to, status: status, createdAt: nil)
    }

    @Test func relationshipMatchesBothUsersCaseInsensitively() {
        let relation = PlayerProfilePreviewModel.relationship
        #expect(relation([record()], "VIEWER", "TARGET") == .outgoing)
        #expect(relation([record(from: "TARGET", to: "VIEWER")], "viewer", "target") == .incoming("real-id"))
        #expect(relation([record("accepted")], "viewer", "target") == .friends)
        #expect(relation([record(from: "stranger", to: "target")], "viewer", "target") == .none)
        #expect(relation([], "TARGET", "target") == .yourself)
    }

    @Test func successfulRequestPersistsWhenCardReopens() async {
        let service = ProfilePreviewStub()
        let card = PlayerProfilePreviewModel(service: service)
        await card.load(userID: "target", viewerID: "viewer", token: "test")
        #expect(card.relationship == .none)
        await card.addOrAccept(userID: "target", viewerID: "viewer", token: "test")
        #expect(card.relationship == .outgoing && card.friendError == nil && service.sends == 1)
        let reopened = PlayerProfilePreviewModel(service: service)
        await reopened.load(userID: "TARGET", viewerID: "VIEWER", token: "test")
        #expect(reopened.relationship == .outgoing)
        #expect(reopened.breakdown?.fantasy == 100)
    }

    @Test func incomingRequestAcceptsTheExistingRow() async {
        let service = ProfilePreviewStub(); service.rows = [record(from: "target", to: "viewer")]
        let card = PlayerProfilePreviewModel(service: service)
        await card.load(userID: "target", viewerID: "viewer", token: "test")
        #expect(card.relationship == .incoming("real-id"))
        await card.addOrAccept(userID: "target", viewerID: "viewer", token: "test")
        #expect(card.relationship == .friends && service.accepts == ["real-id"] && service.sends == 0)
    }

    @Test func failedSendAndAcceptStayRetryableAndNeverPretendSuccess() async {
        let service = ProfilePreviewStub(); service.failWrite = true
        let card = PlayerProfilePreviewModel(service: service)
        await card.load(userID: "target", viewerID: "viewer", token: "test")
        await card.addOrAccept(userID: "target", viewerID: "viewer", token: "test")
        #expect(card.relationship == .none && card.friendError != nil)
        service.rows = [record(from: "target", to: "viewer")]
        await card.loadFriendship(userID: "target", viewerID: "viewer", token: "test")
        await card.addOrAccept(userID: "target", viewerID: "viewer", token: "test")
        #expect(card.relationship == .incoming("real-id") && card.friendError != nil)
        service.failWrite = false
        await card.addOrAccept(userID: "target", viewerID: "viewer", token: "test")
        #expect(card.relationship == .friends && card.friendError == nil)
    }

    @Test func anEmptyAcceptResponseRequiresServerConfirmation() async {
        let service = ProfilePreviewStub(); service.rows = [record(from: "target", to: "viewer")]; service.acceptNoop = true
        let card = PlayerProfilePreviewModel(service: service)
        await card.load(userID: "target", viewerID: "viewer", token: "test")
        await card.addOrAccept(userID: "target", viewerID: "viewer", token: "test")
        #expect(card.relationship == .incoming("real-id") && card.friendError != nil)
    }

    @Test func requestConflictMustBeConfirmedByARead() async {
        let service = ProfilePreviewStub(); service.failWrite = true; service.saveThenFail = true
        let card = PlayerProfilePreviewModel(service: service)
        await card.load(userID: "target", viewerID: "viewer", token: "test")
        await card.addOrAccept(userID: "target", viewerID: "viewer", token: "test")
        #expect(card.relationship == .outgoing && card.friendError == nil)
    }

    @Test func newlyArrivedRequestIsAcceptedInsteadOfDuplicated() async {
        let service = ProfilePreviewStub()
        let model = PlayerProfilePreviewModel(service: service)
        await model.load(userID: "target", viewerID: "viewer", token: "test")
        service.rows = [record(from: "target", to: "viewer")]
        await model.addOrAccept(userID: "target", viewerID: "viewer", token: "test")
        #expect(model.relationship == .friends && service.sends == 0 && service.accepts.count == 1)
    }

    @Test func repeatedTapsOnlySubmitOnce() async {
        let service = ProfilePreviewStub(); service.sendDelay = true
        let card = PlayerProfilePreviewModel(service: service)
        await card.load(userID: "target", viewerID: "viewer", token: "test")
        async let one: () = card.addOrAccept(userID: "target", viewerID: "viewer", token: "test")
        async let two: () = card.addOrAccept(userID: "target", viewerID: "viewer", token: "test")
        await one; await two
        #expect(service.sends == 1 && card.relationship == .outgoing)
    }

    @Test func missingCredentialsAndFailedReadsDoNotSend() async {
        let service = ProfilePreviewStub()
        let model = PlayerProfilePreviewModel(service: service)
        await model.load(userID: "target", viewerID: nil, token: nil)
        await model.addOrAccept(userID: "target", viewerID: nil, token: nil)
        #expect(model.relationship == .unavailable && model.friendError != nil && service.sends == 0)
        service.failRead = true
        await model.load(userID: "target", viewerID: "viewer", token: "test")
        await model.addOrAccept(userID: "target", viewerID: "viewer", token: "test")
        #expect(model.relationship == .unavailable && service.sends == 0)
        service.failRead = false
        await model.loadFriendship(userID: "target", viewerID: "viewer", token: "test")
        #expect(model.relationship == .none)
    }

    @Test func missingScoreHistoryStaysUnavailableInsteadOfShowingZeroes() async {
        let service = ProfilePreviewStub(); service.failScores = true
        let card = PlayerProfilePreviewModel(service: service)
        await card.load(userID: "target", viewerID: "viewer", token: "test")
        #expect(card.profile?.rrScore == 3400 && card.breakdown == nil && card.scoreError != nil)
        #expect(card.relationship == .none) // Friend action is independent of score fetch failures.
    }

    @Test func onlyOtherHumanMembersGetSocialCards() {
        func member(userID: String?, bot: Bool = false) -> BestBallMember {
            .init(id: "member", leagueID: "league", userID: userID, slotIndex: 0, displayName: "Player", isBot: bot)
        }
        #expect(PlayerProfileTarget.member(member(userID: "other"), viewerID: "me")?.id == "other")
        #expect(PlayerProfileTarget.member(member(userID: "ME"), viewerID: "me") == nil)
        #expect(PlayerProfileTarget.member(member(userID: nil, bot: true), viewerID: "me") == nil)
        #expect(PlayerProfileTarget.member(member(userID: ""), viewerID: "me") == nil)
    }

    @Test func threeWayRRUsesLatestLineupsAndKeepsFantasySeparate() {
        let picks = [SettledPickRecord(matchId: "p", pickedTeam: "A", matchName: "A vs B", gainRr: 10, lossRr: 10, result: "win", rrDelta: 10, settledAt: nil, createdAt: nil, winnerTeam: "A")]
        func row(_ id: String, tid: String = "nba-slate", name: String = "Player", delta: Int, time: Double) -> DFSTournamentResultRecord {
            .init(id: id, tournamentID: tid, userID: "target", entryName: name, lineupPlayerIDs: [], lineupPlayerNames: [], totalPoints: 0, playerPoints: nil, playerSalaries: nil, rank: 1, rrDelta: delta, isCurrentUser: true, isBot: false, createdAt: Date(timeIntervalSince1970: time))
        }
        let rows = [row("old", delta: 100, time: 1), row("new", delta: 20, time: 2),
                    row("second", name: "Player #2", delta: -10, time: 1),
                    row("group", tid: "nba-slate#group-private", delta: 100, time: 1),
                    row("excluded", tid: "bad-contest", delta: 100, time: 1),
                    row("fantasy", tid: "us_open-atp-2026", delta: 50, time: 1)]
        let split = PlayerRRBreakdown.calculate(totalRR: 3100, picks: picks, results: rows, excluded: ["bad-contest"])
        #expect(split == .init(pickem: 10, dfs: 10, fantasy: 80))
        #expect(PlayerRRBreakdown.calculate(totalRR: 3000, picks: [], results: []) == .init(pickem: 0, dfs: 0, fantasy: 0))
    }
}
