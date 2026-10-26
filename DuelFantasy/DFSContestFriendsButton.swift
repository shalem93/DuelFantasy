import SwiftUI

/// Compact social proof, backed by submitted entries rather than invite status.
struct DFSContestFriendsButton: View {
    let viewModel: DFSViewModel
    let tournamentIDs: [String]
    var onDark = false
    @State private var showFriends = false
    @State private var refreshError: String?

    private var friends: [DFSContestFriend] { viewModel.contestFriends.friends(in: tournamentIDs) }
    private var loadKey: String { (viewModel.userID ?? "") + ":" + tournamentIDs.sorted().joined(separator: ",") }

    var body: some View {
        Group {
            if !friends.isEmpty {
                Button {
                    Haptics.light()
                    showFriends = true
                } label: {
                    Label("\(friends.count)", systemImage: "person.2.fill")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(onDark ? DuelStyle.lime : DuelStyle.purple)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(onDark ? .white.opacity(0.12) : DuelStyle.purple.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(friends.count) \(friends.count == 1 ? "friend" : "friends") entered. View friends.")
            }
        }
        .task(id: loadKey) {
            guard !tournamentIDs.isEmpty else { return }
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .sheet(isPresented: $showFriends) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(tournamentIDs.count == 1 ? viewModel.inviteTitle(forTournamentID: tournamentIDs[0]) : "Friends in your entered contests")
                            .font(.subheadline).foregroundStyle(.secondary)
                        if let refreshError {
                            Text(refreshError).font(.caption).foregroundStyle(.secondary)
                            Button("Try again") { Task { await refresh(force: true) } }
                        }
                        if friends.isEmpty {
                            ContentUnavailableView("No friends entered", systemImage: "person.2",
                                description: Text("Friends appear here once they've saved a lineup."))
                        }
                        ForEach(friends) { friend in
                            HStack(spacing: 12) {
                                DuelAvatar(name: friend.name, url: friend.avatarURL)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(friend.name).font(.subheadline.weight(.bold))
                                    Text("\(friend.entries) \(friend.entries == 1 ? "lineup" : "lineups") entered")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(DuelStyle.purple)
                            }
                            .padding(14)
                            .background(Color.card, in: RoundedRectangle(cornerRadius: 16))
                        }
                    }.padding(16)
                }
                .background(DuelStyle.page)
                .navigationTitle("Friends playing")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showFriends = false } } }
                .task { await refresh(force: true) }
                .refreshable { await refresh(force: true) }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func refresh(force: Bool = false) async {
        do {
            try await viewModel.contestFriends.load(tournamentIDs: tournamentIDs, userID: viewModel.userID,
                                                   accessToken: viewModel.accessToken, force: force)
            refreshError = nil
        } catch {
            if !Task.isCancelled { refreshError = "Couldn't refresh who's playing. Pull down to try again." }
        }
    }
}
