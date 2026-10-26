import Foundation
import Testing
@testable import DuelFantasy

@MainActor
struct DFSContestSocialTests {
    private let tournamentID = "nba-future-main-2000"

    private func model() -> DFSViewModel {
        let vm = DFSViewModel(sport: "NBA")
        vm.userID = "me"
        return vm
    }

    private func invite(_ id: String = "invite", tournament: String? = nil, status: String = "pending") -> DFSTournamentInviteRecord {
        .init(id: id, tournamentID: tournament ?? tournamentID, inviterID: "friend", inviteeID: "me", status: status, createdAt: Date())
    }

    private func entry(_ tournament: String? = nil, user: String = "me", players: [String] = ["nba-player"]) -> DFSEntryRecord {
        .init(id: "entry", tournamentID: tournament ?? tournamentID, userID: user, lineupPlayerIDs: players,
              submittedAt: Date(), lineupTotalPoints: nil, displayName: nil,
              lineupPlayerSalaries: nil, lineupPlayerNames: nil, lineupNumber: 1)
    }

    @Test func savedLineupClearsEveryInviteForThatExactContest() {
        let vm = model()
        let other = "nba-future-main-3"
        vm.pendingInvites = [invite("one"), invite("two"), invite("other", tournament: other)]
        vm.userEntryRecords[tournamentID] = [entry()]
        #expect(vm.pendingInvites.map(\.id) == ["other"])
        // An inbox fetch that started before submission cannot restore it.
        vm.pendingInvites = [invite("one"), invite("two"), invite("other", tournament: other)]
        #expect(vm.pendingInvites.map(\.id) == ["other"])
    }

    @Test func entriesLoadedBeforeInvitesAlsoReconcileAfterRelaunch() {
        let vm = model()
        vm.userEntryRecords[tournamentID] = [entry(user: "ME")]
        vm.pendingInvites = [invite()]
        #expect(vm.pendingInvites.isEmpty)
    }

    @Test func privateMarkersDraftsAndOtherUsersDoNotConsumeInvites() {
        let vm = model()
        vm.pendingInvites = [invite()]
        vm.enteredTournamentIDs.insert(tournamentID)
        #expect(vm.pendingInvites.count == 1)
        vm.userEntryRecords[tournamentID] = [entry(players: [])]
        #expect(vm.pendingInvites.count == 1)
        vm.userEntryRecords[tournamentID] = [entry(user: "someone-else")]
        #expect(vm.pendingInvites.count == 1)
    }

    @Test func acceptanceSurvivesAStaleRefreshWithoutAServerAcknowledgement() async {
        let vm = model() // No token: response cannot be sent, so it stays queued.
        vm.pendingInvites = [invite()]
        await vm.acceptInvite(invite())
        vm.pendingInvites = [invite()]
        #expect(vm.pendingInvites.isEmpty)
        vm.userID = "new-account"
        vm.pendingInvites = [invite()]
        #expect(vm.pendingInvites.count == 1) // Local response state was reset.
    }

    @Test func oneSmallContestDoesNotClearAnotherInstance() {
        let vm = model()
        let base = "nba-future-main-2"
        vm.pendingInvites = [invite("first", tournament: base), invite("second", tournament: base + "-i2")]
        vm.userEntryRecords[base] = [entry(base)]
        #expect(vm.pendingInvites.map(\.id) == ["second"])
        #expect(vm.enteredPublicTournamentIDs(matching: base + "-i2") == [base])
        vm.userEntryRecords[base + "-i2"] = [entry(base + "-i2")]
        #expect(vm.pendingInvites.isEmpty)
    }

    @Test func onlySubmittedFriendsCountAndMultipleLineupsCountAsOnePerson() {
        let other = tournamentID + "-i2"
        let entries: [DFSContestParticipant] = [
            .init(tournamentID: tournamentID, userID: "FRIEND", lineupNumber: 1),
            .init(tournamentID: tournamentID, userID: "friend", lineupNumber: 1),
            .init(tournamentID: tournamentID, userID: "friend", lineupNumber: 2),
            .init(tournamentID: tournamentID, userID: "me", lineupNumber: 1),
            .init(tournamentID: tournamentID, userID: "stranger", lineupNumber: 1),
            .init(tournamentID: other, userID: "another-friend", lineupNumber: 1)
        ]
        let profile = DFSProfileRecord(id: "friend", username: "Sam.i.am", rrScore: nil, wins: nil, losses: nil, avatarUrl: nil)
        let friends = DFSContestFriendsStore.roster(participants: entries, profiles: [profile],
            friendIDs: ["FRIEND", "another-friend", "invite-only", "me"], currentUserID: "ME", tournamentIDs: [tournamentID])
        #expect(friends.count == 1)
        #expect(friends.first?.name == "Sam.i.am")
        #expect(friends.first?.entries == 2)
    }

    @Test func friendWithdrawalRemovesThemFromTheRoster() {
        let before = DFSContestFriendsStore.roster(participants: [.init(tournamentID: tournamentID, userID: "friend", lineupNumber: 1)],
            profiles: [], friendIDs: ["friend"], currentUserID: "me", tournamentIDs: [tournamentID])
        let after = DFSContestFriendsStore.roster(participants: [], profiles: [], friendIDs: ["friend"], currentUserID: "me", tournamentIDs: [tournamentID])
        #expect(before.count == 1)
        #expect(after.isEmpty)
    }
}
