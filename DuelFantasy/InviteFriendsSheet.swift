import SwiftUI

/// Invite people to a public tournament. Friends load first and render as
/// soon as they arrive (the "who's already entered / invited" lookups run
/// in parallel and only decorate rows); the search field finds ANY player
/// by username, friend or not. Each fetch is capped so a hung request can
/// never leave the sheet on a spinner.
struct InviteFriendsSheet: View {
    var viewModel: DFSViewModel
    let tournamentID: String

    @Environment(\.dismiss) private var dismiss
    @State private var friends: [DFSProfileRecord] = []
    @State private var searchText = ""
    @State private var searchResults: [DFSProfileRecord] = []
    @State private var isSearching = false
    @State private var selected: [String: DFSProfileRecord] = [:]   // id → profile
    @State private var alreadyInvitedIDs: Set<String> = []
    @State private var alreadyEnteredIDs: Set<String> = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var isSending = false
    @FocusState private var searchFocused: Bool

    private let brandPurple = Color(red: 0.38, green: 0.15, blue: 0.80)

    private var trimmedQuery: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var friendIDs: Set<String> { Set(friends.map(\.id)) }

    /// Search hits that aren't already in the friends list (those rows
    /// filter in place) and aren't me.
    private var otherResults: [DFSProfileRecord] {
        searchResults.filter { $0.id != viewModel.userID && !friendIDs.contains($0.id) }
    }

    private var filteredFriends: [DFSProfileRecord] {
        guard !trimmedQuery.isEmpty else { return friends }
        return friends.filter { $0.username.localizedCaseInsensitiveContains(trimmedQuery) }
    }

    var body: some View {
        NavigationStack {
            List {
                if isLoading, friends.isEmpty {
                    HStack {
                        ProgressView()
                        Text("Loading friends…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if let loadError, friends.isEmpty {
                    Text(loadError)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if !filteredFriends.isEmpty {
                    Section("Friends") {
                        ForEach(filteredFriends) { row($0) }
                    }
                } else if !isLoading, friends.isEmpty, trimmedQuery.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("No friends yet")
                                .font(.subheadline.weight(.semibold))
                            Text("Search any username above to invite them.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !trimmedQuery.isEmpty {
                    Section("All players") {
                        if isSearching, otherResults.isEmpty {
                            HStack {
                                ProgressView()
                                Text("Searching…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } else if otherResults.isEmpty {
                            Text("No players named “\(trimmedQuery)”")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(otherResults) { row($0) }
                        }
                    }
                }

                // Picked from a search, then the query changed — keep them
                // visible so the Send count never hides who it covers.
                let hidden = selected.values
                    .filter { p in !filteredFriends.contains(where: { $0.id == p.id }) && !otherResults.contains(where: { $0.id == p.id }) }
                    .sorted { $0.username.lowercased() < $1.username.lowercased() }
                if !hidden.isEmpty {
                    Section("Selected") {
                        ForEach(hidden) { row($0) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            // Own field, not .searchable: an active system search hides the
            // navigation bar, taking Cancel and Send with it.
            .safeAreaInset(edge: .top, spacing: 0) { searchField }
            .navigationTitle("Invite Players")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        isSending = true
                        Task {
                            await viewModel.sendInvites(tournamentID: tournamentID, friendIDs: Array(selected.keys))
                            isSending = false
                            dismiss()
                        }
                    } label: {
                        if isSending {
                            ProgressView()
                        } else {
                            Text("Send (\(selected.count))")
                        }
                    }
                    .disabled(selected.isEmpty || isSending)
                }
            }
            .task { await loadData() }
            .task(id: trimmedQuery) { await runSearch(trimmedQuery) }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search any username", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit { searchFocused = false }
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(Capsule())
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(.systemGroupedBackground))
    }

    @ViewBuilder
    private func row(_ profile: DFSProfileRecord) -> some View {
        let isSelected = selected[profile.id] != nil
        let blocked = alreadyEnteredIDs.contains(profile.id) || alreadyInvitedIDs.contains(profile.id)
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.username)
                    .font(.subheadline.weight(.medium))
                Text("\(profile.rrScore ?? rrBaselineScore) RR")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if alreadyEnteredIDs.contains(profile.id) {
                Text("Entered")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            } else if alreadyInvitedIDs.contains(profile.id) {
                Text("Invited")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? brandPurple : .secondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !blocked else { return }
            Haptics.light()
            if isSelected {
                selected[profile.id] = nil
            } else {
                selected[profile.id] = profile
            }
        }
    }

    /// Runs `op` with a deadline so one stuck request can't pin the sheet.
    private func withDeadline<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await op() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw URLError(.timedOut)
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
    }

    private func loadData() async {
        guard let userID = viewModel.userID, let token = viewModel.accessToken else {
            isLoading = false
            loadError = "Sign in to invite players."
            return
        }
        let tid = tournamentID
        let service = SupabaseService.shared

        // Friends first — the list appears the moment they land.
        do {
            let friendships = try await withDeadline(12) { try await service.fetchFriendships(userID: userID, accessToken: token) }
            let acceptedFriendIDs = friendships
                .filter { $0.status == "accepted" }
                .map { $0.requesterID == userID ? $0.addresseeID : $0.requesterID }
            if !acceptedFriendIDs.isEmpty {
                let profiles = try await withDeadline(12) { try await service.fetchProfiles(userIDs: acceptedFriendIDs, accessToken: token) }
                friends = profiles.sorted { $0.username.lowercased() < $1.username.lowercased() }
            }
        } catch {
            print("[DFS] InviteFriendsSheet friends load failed: \(error.localizedDescription)")
            loadError = "Couldn't load friends — search a username instead."
        }
        isLoading = false

        // Decorations: who's already invited / entered. Independent of the
        // list, so their failure just leaves rows undecorated.
        async let invited: Set<String> = {
            let sent = (try? await withDeadline(12) { try await service.fetchSentInvites(tournamentID: tid, inviterID: userID, accessToken: token) }) ?? []
            return Set(sent.map(\.inviteeID))
        }()
        async let entered: Set<String> = {
            let entries = (try? await withDeadline(12) { try await service.fetchEntries(tournamentID: tid, accessToken: token) }) ?? []
            return Set(entries.map(\.userID))
        }()
        alreadyInvitedIDs = await invited
        alreadyEnteredIDs = await entered
    }

    private func runSearch(_ query: String) async {
        guard query.count >= 2, let token = viewModel.accessToken else {
            searchResults = []
            isSearching = false
            return
        }
        // Debounce keystrokes; .task(id:) cancels this on the next change.
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            let results = try await withDeadline(10) { try await SupabaseService.shared.searchProfiles(query: query, accessToken: token) }
            guard !Task.isCancelled else { return }
            searchResults = results
        } catch {
            if !Task.isCancelled { print("[DFS] username search failed: \(error.localizedDescription)") }
        }
    }
}
