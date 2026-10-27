import Foundation
import SwiftUI
import UIKit
import Testing
@testable import DuelFantasy

@MainActor
struct DFSContestPresenceTests {
    private let contest = "mlb-2026-10-28-sg-401999999-2000"

    private func invite(_ status: String = "accepted", tournament: String? = nil,
                        from: String = "sender", to: String = "recipient") -> DFSTournamentInviteRecord {
        .init(id: UUID().uuidString, tournamentID: tournament ?? contest,
              inviterID: from, inviteeID: to, status: status, createdAt: nil)
    }
    private func entry(_ user: String, tournament: String? = nil, number: Int = 1) -> DFSContestParticipant {
        .init(tournamentID: tournament ?? contest, userID: user, lineupNumber: number)
    }
    private func roster(_ viewer: String, entries: [DFSContestParticipant], invites: [DFSTournamentInviteRecord],
                        tournaments: Set<String>? = nil) -> [DFSContestFriend] {
        DFSContestFriendsStore.roster(participants: entries, profiles: [], friendIDs: [],
            currentUserID: viewer, tournamentIDs: tournaments ?? [contest], invites: invites)
    }

    @Test func submittedChallengeAppearsOnBothSidesWithoutASeparateFriendRequest() {
        let entries = [entry("sender"), entry("recipient"), entry("recipient", number: 2)]
        let sent = roster("SENDER", entries: entries, invites: [invite()])
        let received = roster("RECIPIENT", entries: entries, invites: [invite()])
        #expect(sent.map(\.id) == ["recipient"])
        #expect(sent.first?.entries == 2)
        #expect(received.map(\.id) == ["sender"])
    }

    @Test func openingTheInviteDoesNotTellTheSenderThatTheRecipientEntered() {
        // Legacy clients can say accepted before a lineup is actually saved.
        for status in ["pending", "accepted"] {
            #expect(roster("sender", entries: [entry("sender")], invites: [invite(status)]).isEmpty)
        }
    }

    @Test func savedLineupCountsWhileTheInviteAcknowledgementIsStillPending() {
        #expect(roster("sender", entries: [entry("recipient")], invites: [invite("pending")]).count == 1)
    }

    @Test func declinedUnrelatedAndDifferentContestInvitesDoNotLeakIntoTheRoster() {
        let other = contest + "-i2"
        let invites = [invite("declined"), invite(tournament: other), invite(from: "outsider", to: "recipient")]
        #expect(roster("sender", entries: [entry("recipient")], invites: invites,
                       tournaments: [contest, other]).isEmpty)
        #expect(roster("sender", entries: [entry("recipient", tournament: other)], invites: [invite()],
                       tournaments: [contest, other]).isEmpty)
    }

    @Test func nextDayAndDifferentFormatsStaySeparate() {
        let tomorrow = "mlb-2026-10-29-sg-401999999-2000"
        let smallField = "mlb-2026-10-28-sg-401999999-3"
        for other in [tomorrow, smallField] {
            #expect(roster("sender", entries: [entry("recipient", tournament: other)], invites: [invite()],
                           tournaments: [contest, other]).isEmpty)
        }
    }

    @Test func loadFetchesChallengeContactsAndRefreshRemovesWithdrawnLineups() async throws {
        var entries = [entry("recipient"), entry("recipient", number: 2)]
        var reads = 0
        let record = invite()
        let store = DFSContestFriendsStore(client: .init(
            friendships: { _, _ in [] },
            invites: { ids, viewer, _ in
                #expect(ids == [contest]); #expect(viewer == "sender")
                return [record]
            },
            participants: { ids, users, _ in
                reads += 1
                #expect(ids == [contest]); #expect(users == ["recipient"])
                return entries
            },
            profiles: { ids, _ in
                #expect(ids == ["recipient"])
                return [.init(id: "recipient", username: "Sam.i.am", rrScore: nil, wins: nil, losses: nil, avatarUrl: nil)]
            }))
        #expect(store.friends(in: [contest]).isEmpty)
        try await store.load(tournamentIDs: [contest], userID: "sender", accessToken: "fixture")
        #expect(store.friends(in: [contest]).first?.name == "Sam.i.am")
        #expect(store.friends(in: [contest]).first?.entries == 2)
        try await store.load(tournamentIDs: [contest], userID: "sender", accessToken: "fixture")
        #expect(reads == 1) // Repeated cards share the cache.
        entries = []
        try await store.load(tournamentIDs: [contest], userID: "sender", accessToken: "fixture", force: true)
        #expect(store.friends(in: [contest]).isEmpty)
        #expect(reads == 2)
    }

    @Test func failureCanRetryAndAccountSwitchDoesNotKeepPreviousFriends() async throws {
        var fail = true
        let record = invite()
        let store = DFSContestFriendsStore(client: .init(
            friendships: { _, _ in [] },
            invites: { _, _, _ in
                if fail { throw URLError(.notConnectedToInternet) }
                return [record]
            },
            participants: { _, users, _ in users.map { entry($0) } },
            profiles: { _, _ in [] }))
        do {
            try await store.load(tournamentIDs: [contest], userID: "sender", accessToken: "fixture")
            Issue.record("Expected the first read to fail")
        } catch {}
        fail = false
        try await store.load(tournamentIDs: [contest], userID: "sender", accessToken: "fixture")
        #expect(store.friends(in: [contest]).map(\.id) == ["recipient"])
        try await store.load(tournamentIDs: [contest], userID: "recipient", accessToken: "fixture")
        #expect(store.friends(in: [contest]).map(\.id) == ["sender"])
        store.reset()
        #expect(store.friends(in: [contest]).isEmpty)
    }

    @Test func initiallyEmptyBadgeMountsItsLoader() async throws {
        let record = invite()
        let store = DFSContestFriendsStore(client: .init(
            friendships: { _, _ in [] }, invites: { _, _, _ in [record] },
            participants: { _, users, _ in users.map { entry($0) } }, profiles: { _, _ in [] }))
        let vm = DFSViewModel(sport: "MLB", contestFriends: store)
        vm.userID = "sender"
        vm.accessToken = "fixture"
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: DFSContestFriendsButton(viewModel: vm, tournamentIDs: [contest]))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
        }
        for _ in 0..<50 {
            if !store.friends(in: [contest]).isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(store.friends(in: [contest]).map(\.id) == ["recipient"])
    }

}
