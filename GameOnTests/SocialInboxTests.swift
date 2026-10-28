import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct SocialInboxTests {
    @MainActor final class Server {
        var friendships: [FriendshipRecord] = []
        var invites: [DFSTournamentInviteRecord] = []
        var failReads = false
        var failSends = false
        var sends = 0
        var reads = 0
        var tokens: [String] = []
        var delaySend: (() async -> Void)?
        var delayFriendRead: (() async -> Void)?
        var delayInviteRead: (() async -> Void)?

        var client: SocialInboxStore.Client {
            .init(friendships: { _, token in
                self.reads += 1; self.tokens.append(token)
                if self.failReads { throw URLError(.notConnectedToInternet) }
                let snapshot = self.friendships
                await self.delayFriendRead?()
                return snapshot
            }, invites: { _, _ in
                if self.failReads { throw URLError(.notConnectedToInternet) }
                let snapshot = self.invites
                await self.delayInviteRead?()
                return snapshot
            }, profiles: { ids, _ in
                ids.map { .init(id: $0, username: $0, rrScore: 3000, wins: 0, losses: 0, avatarUrl: nil) }
            }, send: { from, to, _ in
                self.sends += 1
                await self.delaySend?()
                if self.failSends { throw URLError(.cannotConnectToHost) }
                self.friendships.append(.init(id: "request", requesterID: from, addresseeID: to, status: "pending", createdAt: nil))
            }, accept: { id, _ in
                self.friendships = self.friendships.map {
                    $0.id == id ? .init(id: $0.id, requesterID: $0.requesterID, addresseeID: $0.addresseeID, status: "accepted", createdAt: $0.createdAt) : $0
                }
            }, decline: { id, _ in self.friendships.removeAll { $0.id == id } })
        }
    }

    private func request(_ status: String = "pending") -> FriendshipRecord {
        .init(id: "request", requesterID: "sender", addresseeID: "recipient", status: status, createdAt: nil)
    }
    private func invite() -> DFSTournamentInviteRecord {
        .init(id: "invite", tournamentID: "mlb-2026-10-28-sg-401999999-2000", inviterID: "sender", inviteeID: "recipient", status: "pending", createdAt: nil)
    }
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Timed out waiting for social update")
    }

    @Test func firstSessionReceivesRequestAcceptanceAndInviteWithoutRestart() async throws {
        let server = Server()
        let sender = SocialInboxStore(client: server.client), recipient = SocialInboxStore(client: server.client)
        let first = Task { await sender.run(userID: "sender", token: { "token" }, sleep: { try await Task.sleep(for: .milliseconds(10)) }) }
        let second = Task { await recipient.run(userID: "recipient", token: { "token" }, sleep: { try await Task.sleep(for: .milliseconds(10)) }) }
        defer { first.cancel(); second.cancel() }
        try await waitUntil { server.reads >= 2 }
        #expect(recipient.invites.isEmpty)
        await sender.addOrAccept(otherID: "recipient", token: "token")
        #expect(sender.relationship(with: "recipient") == .outgoing)
        try await waitUntil { recipient.relationship(with: "sender") == .incoming("request") }
        await recipient.addOrAccept(otherID: "sender", token: "token")
        #expect(recipient.relationship(with: "sender") == .friends)
        try await waitUntil { sender.relationship(with: "recipient") == .friends }
        server.invites = [invite()]
        try await waitUntil { recipient.invites.count == 1 }
        #expect(recipient.invites.first?.id == "invite")
        #expect(recipient.profiles["sender"]?.username == "sender")
    }

    @Test func sendingIsVisibleDuplicateTapsAreIgnoredAndSuccessNeedsNoLeaderboard() async throws {
        let server = Server()
        let model = SocialInboxStore(client: server.client)
        model.prepare(userID: "sender")
        var finish: CheckedContinuation<Void, Never>?
        server.delaySend = { await withCheckedContinuation { finish = $0 } }
        let send = Task { await model.addOrAccept(otherID: "recipient", token: "token") }
        try await waitUntil { finish != nil }
        #expect(model.workingIDs.contains("recipient"))
        await model.addOrAccept(otherID: "recipient", token: "token")
        #expect(server.sends == 1)
        finish?.resume(); await send.value
        #expect(!model.workingIDs.contains("recipient"))
        #expect(model.relationship(with: "recipient") == .outgoing)
        #expect(model.errors["recipient"] == nil)
    }

    @Test func failedSendShowsRetryAndNeverClaimsSuccess() async {
        let server = Server(); server.failSends = true
        let store = SocialInboxStore(client: server.client); store.prepare(userID: "sender")
        await store.addOrAccept(otherID: "recipient", token: "token")
        #expect(store.relationship(with: "recipient") == .none)
        #expect(store.errors["recipient"] != nil)
        #expect(store.workingIDs.isEmpty)
        server.failSends = false
        await store.addOrAccept(otherID: "recipient", token: "token")
        #expect(store.relationship(with: "recipient") == .outgoing)
        #expect(store.errors["recipient"] == nil)
    }

    @Test func incomingSearchResultAcceptsInsteadOfCreatingAnotherRequest() async {
        let server = Server(); server.friendships = [request()]
        let store = SocialInboxStore(client: server.client); store.prepare(userID: "recipient")
        await store.addOrAccept(otherID: "sender", token: "token")
        #expect(server.sends == 0)
        #expect(store.relationship(with: "sender") == .friends)
    }

    @Test func preSendReadCannotEraseNewlyConfirmedRequest() async throws {
        let server = Server()
        let model = SocialInboxStore(client: server.client); model.prepare(userID: "sender")
        var finish: CheckedContinuation<Void, Never>?
        server.delayFriendRead = { await withCheckedContinuation { finish = $0 } }
        let stale = Task { await model.refreshFriends(userID: "sender", token: "token") }
        try await waitUntil { finish != nil }
        server.delayFriendRead = nil
        await model.addOrAccept(otherID: "recipient", token: "token")
        finish?.resume(); await stale.value
        #expect(model.relationship(with: "recipient") == .outgoing)
    }

    @Test func slowInviteReadDoesNotHoldUpFriendAcceptance() async throws {
        let server = Server()
        let store = SocialInboxStore(client: server.client)
        var finish: CheckedContinuation<Void, Never>?
        server.delayInviteRead = { await withCheckedContinuation { finish = $0 } }
        let loop = Task { await store.run(userID: "sender", token: { "token" }, sleep: { try await Task.sleep(for: .milliseconds(10)) }) }
        try await waitUntil { finish != nil && server.reads > 0 }
        server.friendships = [request("accepted")]
        try await waitUntil { store.relationship(with: "recipient") == .friends }
        loop.cancel(); finish?.resume(); await loop.value
    }

    @Test func failedReadKeepsPendingInvitesAndNextReadRecovers() async {
        let server = Server(); server.invites = [invite()]
        let store = SocialInboxStore(client: server.client); store.prepare(userID: "recipient")
        await store.refreshInvites(userID: "recipient", token: "token")
        server.failReads = true
        await store.refreshInvites(userID: "recipient", token: "token")
        #expect(store.invites.count == 1)
        server.failReads = false; server.invites = []
        await store.refreshInvites(userID: "recipient", token: "token")
        #expect(store.invites.isEmpty)
    }

    @Test func accountSwitchDiscardsOldInFlightInvitesAndRequests() async throws {
        let server = Server(); server.invites = [invite()]
        let store = SocialInboxStore(client: server.client); store.prepare(userID: "recipient")
        var finish: CheckedContinuation<Void, Never>?
        server.delayInviteRead = { await withCheckedContinuation { finish = $0 } }
        let stale = Task { await store.refreshInvites(userID: "recipient", token: "token") }
        try await waitUntil { finish != nil }
        store.prepare(userID: "different-user")
        finish?.resume(); await stale.value
        #expect(store.invites.isEmpty)
        #expect(store.friendships.isEmpty)
    }

    @Test func pushRefreshWinsOverOlderEmptyPoll() async throws {
        let server = Server()
        let model = SocialInboxStore(client: server.client); model.prepare(userID: "recipient")
        var finish: CheckedContinuation<Void, Never>?
        server.delayInviteRead = { await withCheckedContinuation { finish = $0 } }
        let stale = Task { await model.refreshInvites(userID: "recipient", token: "token") }
        try await waitUntil { finish != nil }
        server.delayInviteRead = nil; server.invites = [invite()]
        await model.refreshInvites(userID: "recipient", token: "token")
        finish?.resume(); await stale.value
        #expect(model.invites.count == 1)
    }

    @Test func sessionStartsWhenAuthBecomesReadyAndUsesRotatedToken() async throws {
        let noToken = SocialInboxSession(userID: "sender", hasToken: false, isActive: true)
        let ready = SocialInboxSession(userID: "sender", hasToken: true, isActive: true)
        #expect(!noToken.canRefresh); #expect(ready.canRefresh); #expect(noToken != ready)
        #expect(!SocialInboxSession(userID: "sender", hasToken: true, isActive: false).canRefresh)
        let server = Server()
        let model = SocialInboxStore(client: server.client)
        var token = "first"
        let loop = Task { await model.run(userID: "sender", token: { token }, sleep: { try await Task.sleep(for: .milliseconds(10)) }) }
        defer { loop.cancel() }
        try await waitUntil { server.tokens.contains("first") }
        token = "rotated"
        try await waitUntil { server.tokens.contains("rotated") }
    }
    @Test func repeatedInviteReadsStillRefreshContestMetadata() async {
        let server = Server(); server.invites = [invite()]
        let store = SocialInboxStore(client: server.client); store.prepare(userID: "recipient")
        var applications = 0
        for _ in 0..<2 {
            await store.refreshInvites(userID: "recipient", token: "token") { rows in
                applications += 1
                #expect(rows.count == 1)
            }
        }
        #expect(applications == 2)
    }

    @Test func returningToForegroundStartsWithAnImmediateRead() async throws {
        let server = Server()
        let model = SocialInboxStore(client: server.client)
        let first = Task { await model.run(userID: "recipient", token: { "token" }) }
        try await waitUntil { server.reads > 0 }
        first.cancel(); await first.value
        let stoppedAt = server.reads
        server.friendships = [request()]; server.invites = [invite()]
        try await Task.sleep(for: .milliseconds(30))
        #expect(server.reads == stoppedAt)
        let resumed = Task { await model.run(userID: "recipient", token: { "token" }) }
        defer { resumed.cancel() }
        try await waitUntil { model.invites.count == 1 && model.relationship(with: "sender") == .incoming("request") }
    }

}
