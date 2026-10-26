import SwiftUI

/// A separate action from adding a lineup, available even at the entry limit.
/// Owns its sheet so it also works from the cross-sport My Contests screen.
struct DFSChallengeFriendsButton: View {
    let viewModel: DFSViewModel
    let tournamentID: String
    var includeInstances = true
    var onDark = false

    private struct InviteTarget: Identifiable { let id: String }
    @State private var inviteTarget: InviteTarget?

    private var targets: [DFSTournament] {
        viewModel.challengeablePublicTournaments(matching: tournamentID, includeInstances: includeInstances)
    }

    var body: some View {
        Group {
            if let only = targets.first, targets.count == 1 {
                Button { challenge(only) } label: { actionLabel }
                    .buttonStyle(.plain)
            } else if targets.count > 1 {
                Menu {
                    ForEach(targets, id: \.id) { tournament in
                        let instance = tournament.id == viewModel.baseTournamentID(tournament.id)
                            ? "1" : String(tournament.id.split(separator: "-").last!.dropFirst())
                        Button("Contest #\(instance)") { challenge(tournament) }
                    }
                } label: { actionLabel }
            }
        }
        .accessibilityHint("Invite players to the public contest you entered before it locks")
        .sheet(item: $inviteTarget) { target in
            InviteFriendsSheet(viewModel: viewModel, tournamentID: target.id)
        }
    }

    private var actionLabel: some View {
        HStack(spacing: 8) {
            Image(systemName: "person.2.fill")
            Text("Challenge friends")
            Spacer(minLength: 0)
            Image(systemName: targets.count > 1 ? "chevron.down" : "arrow.up.right")
                .font(.caption.weight(.bold))
        }
        .font(.subheadline.weight(.bold))
        .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 48)
        .foregroundStyle(onDark ? .white : DuelStyle.purple)
        .background(onDark ? .white.opacity(0.14) : DuelStyle.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private func challenge(_ tournament: DFSTournament) {
        // Recheck when tapped in case the contest locked or was withdrawn
        // while this card remained on screen. Never alter the lineup builder.
        guard targets.contains(where: { $0.id == tournament.id }) else { return }
        Haptics.light()
        inviteTarget = InviteTarget(id: tournament.id)
    }
}
