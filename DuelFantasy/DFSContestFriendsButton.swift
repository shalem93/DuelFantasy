import SwiftUI

/// Compact social proof, backed by submitted entries rather than invite status.
struct DFSContestFriendsButton: View {
    let viewModel: DFSViewModel
    let tournamentIDs: [String]
    var onDark = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var showFriends = false
    @State private var refreshError: String?

    private var friends: [DFSContestFriend] { viewModel.contestFriends.friends(in: tournamentIDs) }
    private var loadKey: String {
        (viewModel.userID ?? "") + ":" + String(viewModel.accessToken != nil) + ":" + tournamentIDs.sorted().joined(separator: ",")
    }
    private var title: String {
        friends.count == 1 ? "\(friends[0].name) is entered" : "\(friends.count) friends entered"
    }

    private var subtitle: String {
        tournamentIDs.count == 1 ? "In this tournament with you" : "In your entered contests"
    }

    var body: some View {
        // Keep a real container mounted while empty so the first load runs.
        // A task on a Group containing no view never starts on the empty state.
        VStack(spacing: 0) {
            if !friends.isEmpty {
                Button {
                    Haptics.light()
                    showFriends = true
                } label: {
                    HStack(spacing: 10) {
                        HStack(spacing: -8) {
                            ForEach(friends.prefix(3)) { friend in
                                DuelAvatar(name: friend.name, size: 30, url: friend.avatarURL)
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(onDark ? DuelStyle.ink : Color.card, lineWidth: 2))
                            }
                        }.accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.caption.weight(.bold)).lineLimit(2)
                            Text(subtitle)
                                .font(.caption2).foregroundStyle(onDark ? .white.opacity(0.75) : Color.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(onDark ? DuelStyle.lime : DuelStyle.purple)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background(onDark ? .white.opacity(0.12) : DuelStyle.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(title). \(subtitle). View friends.")
                .accessibilityIdentifier("dfs-contest-friends")
            }
        }
        .task(id: loadKey) {
            guard !tournamentIDs.isEmpty, viewModel.accessToken != nil else { return }
            await refresh(force: true)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                if scenePhase == .active { await refresh() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh(force: true) } }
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
