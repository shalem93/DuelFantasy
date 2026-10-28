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
    @Environment(\.scenePhase) private var scenePhase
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

    @State private var sendError: String?

    private var tournamentTitle: String {
        viewModel.inviteTitle(forTournamentID: tournamentID)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 12) {
                        DuelEyebrow(text: "Better with rivals", color: DuelStyle.lime)
                        Text("Bring your people.").font(.title.weight(.black)).foregroundStyle(.white)
                        Text(tournamentTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
                        Text("Same contest. Your own bragging rights.").font(.caption).foregroundStyle(.white.opacity(0.65))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                    .background(DuelHeroBackground()).clipShape(RoundedRectangle(cornerRadius: 22))

                    searchField
                    if !selected.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(selected.values.sorted { $0.username < $1.username }) { profile in
                                    Button { selected[profile.id] = nil } label: {
                                        HStack(spacing: 6) {
                                            Text(profile.username).lineLimit(1)
                                            Image(systemName: "xmark.circle.fill")
                                        }
                                        .font(.caption.weight(.semibold)).padding(10)
                                        .foregroundStyle(DuelStyle.purple)
                                        .background(DuelStyle.purple.opacity(0.10), in: Capsule())
                                    }
                                    .disabled(isSending)
                                    .accessibilityLabel("Remove \(profile.username) from invitations")
                                }
                            }
                        }
                    }
                    if isLoading, friends.isEmpty {
                        HStack(spacing: 10) { ProgressView(); Text("Finding your friends…").font(.subheadline) }.padding(.vertical)
                    } else if let loadError, friends.isEmpty {
                        Text(loadError).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if !filteredFriends.isEmpty {
                        DuelSectionHeading(title: "Your friends", subtitle: "Select the players you want to challenge")
                        LazyVStack(spacing: 8) { ForEach(filteredFriends) { row($0) } }
                    } else if !isLoading, friends.isEmpty, trimmedQuery.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Start your rivalry", systemImage: "person.2.fill").font(.headline)
                            Text("Search a username to invite any player. They don't have to be on your friends list.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.card, in: RoundedRectangle(cornerRadius: 18))
                    }
                    if !trimmedQuery.isEmpty {
                        DuelSectionHeading(title: "Find a rival")
                        if trimmedQuery.count < 2 {
                            Text("Enter at least two characters to search.").font(.subheadline).foregroundStyle(.secondary)
                        } else if isSearching {
                            ProgressView("Searching players…")
                        } else if otherResults.isEmpty {
                            Text("No other players found for “\(trimmedQuery)”.").font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            LazyVStack(spacing: 8) { ForEach(otherResults) { row($0) } }
                        }
                    }
                }.padding(20)
            }
            .background(DuelStyle.page).scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if let sendError { Text(sendError).font(.caption).foregroundStyle(.red) }
                    Button {
                        searchFocused = false
                        isSending = true
                        sendError = nil
                        let ids = Array(selected.keys)
                        Task {
                            let sent = await viewModel.sendInvites(tournamentID: tournamentID, friendIDs: ids)
                            alreadyInvitedIDs.formUnion(sent)
                            for id in sent { selected[id] = nil }
                            isSending = false
                            if sent.count == ids.count { dismiss() }
                            else { sendError = "Some invitations couldn't be sent. Try the remaining players again." }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if isSending { ProgressView().tint(.white) }
                            else { Image(systemName: "paperplane.fill") }
                            Text(isSending ? "Sending invitations…" : selected.isEmpty ? "Select players to invite" : "Send \(selected.count) \(selected.count == 1 ? "invite" : "invites")")
                        }
                    }
                    .buttonStyle(DuelPrimaryButtonStyle()).disabled(selected.isEmpty || isSending)
                }.padding(16).background(.regularMaterial)
            }
            .navigationTitle("Invite players").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(isSending) } }
            .interactiveDismissDisabled(isSending)
            .task(id: SocialInboxSession(userID: viewModel.userID, hasToken: viewModel.accessToken?.isEmpty == false,
                                        isActive: scenePhase == .active)) {
                guard scenePhase == .active else { return }
                async let decorations: Void = loadDecorations()
                while !Task.isCancelled {
                    await refreshFriends()
                    do { try await Task.sleep(for: .seconds(5)) } catch { break }
                }
                _ = await decorations
            }
            .task(id: trimmedQuery) { await runSearch(trimmedQuery) }
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(DuelStyle.purple)
            TextField("Find a player by username", text: $searchText)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search).focused($searchFocused).onSubmit { searchFocused = false }
                .accessibilityLabel("Search players by username")
            if !searchText.isEmpty {
                Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(14).background(Color.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(DuelStyle.border))
    }

    private func row(_ profile: DFSProfileRecord) -> some View {
        let isSelected = selected[profile.id] != nil
        let entered = alreadyEnteredIDs.contains(profile.id)
        let invited = alreadyInvitedIDs.contains(profile.id)
        return Button {
            Haptics.light()
            if isSelected { selected[profile.id] = nil } else { selected[profile.id] = profile }
        } label: {
            HStack(spacing: 12) {
                DuelAvatar(name: profile.username, url: profile.avatarUrl.flatMap(URL.init(string:)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(profile.username).font(.subheadline.weight(.bold)).foregroundStyle(.primary)
                    Text("\((profile.rrScore ?? rrBaselineScore).formatted()) RR").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if entered || invited {
                    Text(entered ? "Entered" : "Invited").font(.caption.weight(.semibold)).foregroundStyle(DuelStyle.purple)
                } else {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "plus.circle")
                        .font(.title2).foregroundStyle(DuelStyle.purple)
                }
            }.padding(14).background(Color.card, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(isSelected ? DuelStyle.purple : DuelStyle.border, lineWidth: isSelected ? 1.5 : 1))
        }
        .buttonStyle(.plain).disabled(entered || invited || isSending)
        .accessibilityLabel("\(profile.username), \(profile.rrScore ?? rrBaselineScore) RR, \(entered ? "already entered" : invited ? "already invited" : isSelected ? "selected" : "not selected")")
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

    private func refreshFriends() async {
        guard let userID = viewModel.userID, let token = viewModel.accessToken else { return }
        let service = SupabaseService.shared
        // Friends first — the list appears the moment they land.
        do {
            let friendships = try await withDeadline(12) { try await service.fetchFriendships(userID: userID, accessToken: token) }
            let acceptedFriendIDs = friendships
                .filter { $0.status == "accepted" }
                .map { $0.requesterID == userID ? $0.addresseeID : $0.requesterID }
            if !acceptedFriendIDs.isEmpty {
                let profiles = try await withDeadline(12) { try await service.fetchProfiles(userIDs: acceptedFriendIDs, accessToken: token) }
                guard !Task.isCancelled else { return }
                friends = profiles.sorted { $0.username.lowercased() < $1.username.lowercased() }
            } else { friends = [] }
            loadError = nil
        } catch {
            print("[DFS] InviteFriendsSheet friends load failed: \(error.localizedDescription)")
            loadError = "Couldn't load friends — search a username instead."
        }
        isLoading = false
    }

    private func loadDecorations() async {
        guard let userID = viewModel.userID, let token = viewModel.accessToken else {
            isLoading = false
            loadError = "Sign in to invite players."
            return
        }
        let tid = tournamentID
        let service = SupabaseService.shared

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
        selected = selected.filter { !alreadyInvitedIDs.contains($0.key) && !alreadyEnteredIDs.contains($0.key) }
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
