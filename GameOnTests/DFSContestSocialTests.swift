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

    @Test func openingCancellingAndInvalidSubmissionKeepTheInvite() {
        let vm = model()
        vm.slateGames = [.init(id: "match", awayTeam: "WSH", homeTeam: "CHA", startTime: Date().addingTimeInterval(86400))]
        vm.tournaments = [.init(id: tournamentID, title: "Main Slate", league: "NBA", entryCount: 2000,
                                lineupSize: 8, salaryCap: 50000)]
        vm.pendingInvites = [invite()]
        vm.selectTournament(tournamentID)
        vm.editingLineupNumber = nil
        vm.showLineupBuilder = true
        #expect(vm.pendingInvites.count == 1)
        vm.selectedPlayerIDs = ["draft-player"]
        #expect(vm.submitLineup() == nil) // An incomplete/failed submission isn't entry.
        #expect(vm.pendingInvites.count == 1)
        vm.showLineupBuilder = false
        vm.pendingInvites = [invite()] // Refresh after backing out of the builder.
        #expect(vm.pendingInvites.count == 1)
    }

    @Test func explicitDismissalSurvivesAStaleRefreshWithoutAServerAcknowledgement() async {
        let vm = model() // No token: response cannot be sent, so it stays queued.
        vm.pendingInvites = [invite()]
        await vm.declineInvite(invite())
        vm.pendingInvites = [invite()]
        #expect(vm.pendingInvites.isEmpty)
        vm.userID = "new-account"
        vm.pendingInvites = [.init(id: "invite", tournamentID: tournamentID, inviterID: "friend",
                                   inviteeID: "new-account", status: "pending", createdAt: Date())]
        #expect(vm.pendingInvites.count == 1) // Local response state was reset.
    }

    @Test func legacyAcceptanceWithoutAnEntryIsRestoredAndCanBeDismissed() async {
        let legacy = invite(status: "accepted")
        let vm = model()
        vm.pendingInvites = SupabaseService.inboxInvites([legacy], submittedTournamentIDs: [])
        #expect(vm.pendingInvites.count == 1)
        await vm.declineInvite(legacy)
        vm.pendingInvites = [legacy]
        #expect(vm.pendingInvites.isEmpty)
    }

    @Test func legacyAcceptanceClearsOnlyAfterASavedLineup() {
        let vm = model()
        vm.pendingInvites = [invite(status: "accepted")]
        #expect(vm.pendingInvites.count == 1)
        vm.userEntryRecords[tournamentID] = [entry()]
        #expect(vm.pendingInvites.isEmpty)
        vm.pendingInvites = [invite(status: "accepted")]
        #expect(vm.pendingInvites.isEmpty)
    }

    @Test func recoveryDoesNotRestoreDeclinedOrCompletedInvites() {
        let other = tournamentID + "-i2"
        let candidates = [invite("completed", status: "accepted"),
                          invite("dismissed", status: "declined"),
                          invite("opened", tournament: other, status: "accepted"),
                          invite("untouched", tournament: other)]
        let restored = SupabaseService.inboxInvites(candidates, submittedTournamentIDs: [tournamentID])
        #expect(restored.map(\.id) == ["opened", "untouched"])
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
