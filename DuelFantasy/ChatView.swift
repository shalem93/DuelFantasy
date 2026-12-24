import SwiftUI
import PhotosUI

// MARK: - Content Moderation

/// Lightweight client-side profanity filter for chat. Not a substitute for
/// server-side enforcement, but blocks the most obvious vulgar terms from
/// being submitted in the first place. Matches on letter-only normalized
/// form so common obfuscations like "f*ck" or "sh!t" are still caught.
enum ChatModeration {
    private static let bannedTerms: [String] = [
        "fuck", "shit", "bitch", "cunt", "dick", "pussy", "cock",
        "nigger", "nigga", "faggot", "kike", "spic", "chink",
        "slut", "whore", "asshole", "motherfucker", "bastard",
        "retard", "tranny"
    ]

    static func containsVulgarity(_ text: String) -> Bool {
        let lowered = text.lowercased()
            .folding(options: .diacriticInsensitive, locale: .current)
        let lettersOnly = String(lowered.unicodeScalars.filter {
            CharacterSet.letters.contains($0)
        })
        for term in bannedTerms where lettersOnly.contains(term) {
            return true
        }
        return false
    }
}

// MARK: - View Model

@Observable
@MainActor
final class ChatViewModel {
    var messages: [ChatMessageRecord] = []
    var draft: String = ""
    var isLoading: Bool = false
    var errorMessage: String?
    var leagueId: String?  // nil = All Chat
    /// userID → avatar URL. Populated on load + after each poll so chat
    /// bubbles can render the sender's profile picture without an extra
    /// JOIN on every message row.
    var avatarsByUserID: [String: String] = [:]
    /// messageID → array of reactions on that message. Updated every fetch
    /// + optimistically on add/remove so the chip rail responds instantly.
    var reactionsByMessageID: [String: [ChatReactionRecord]] = [:]

    private var pollingTask: Task<Void, Never>?

    func loadMessages(accessToken: String) async {
        isLoading = messages.isEmpty
        errorMessage = nil
        do {
            messages = try await SupabaseService.shared.fetchRecentMessages(leagueId: leagueId, accessToken: accessToken)
            await refreshAvatars(accessToken: accessToken)
            await refreshReactions(accessToken: accessToken)
        } catch {
            errorMessage = "Unable to load messages."
        }
        isLoading = false
    }

    /// Analytics label for this room: the main chat, a DM, a group chat or a league's chat.
    private var chatType: String {
        guard let leagueId else { return "global" }
        if leagueId.hasPrefix("dm-") { return "direct" }
        if leagueId.hasPrefix("group-") { return "group" }
        return "league"
    }

    func send(userId: String, username: String, accessToken: String) async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if ChatModeration.containsVulgarity(text) {
            // Keep the draft so the user can edit it instead of losing
            // what they wrote, and surface a transient alert via the
            // existing errorMessage channel.
            blockedMessageAlert = "Your message was blocked for inappropriate language. Please revise it before sending."
            return
        }
        draft = ""
        do {
            try await SupabaseService.shared.sendMessage(
                userId: userId,
                username: username,
                body: text,
                leagueId: leagueId,
                accessToken: accessToken
            )
            AppAnalytics.track(.chatMessageSent, ["chat_type": chatType, "message_type": "text"])
            // Reload to pick up our message + any new ones
            messages = try await SupabaseService.shared.fetchRecentMessages(leagueId: leagueId, accessToken: accessToken)
            await refreshAvatars(accessToken: accessToken)
        } catch {
            errorMessage = "Failed to send message."
        }
    }

    /// True while a photo uploads — the input bar shows a spinner on "+".
    var isUploadingMedia: Bool = false

    /// Sends a GIF/photo as its own message (body = the encoded media URL).
    /// Leaves the text draft untouched.
    func sendMedia(_ media: ChatMedia, userId: String, username: String, accessToken: String) async {
        do {
            try await SupabaseService.shared.sendMessage(
                userId: userId,
                username: username,
                body: media.body,
                leagueId: leagueId,
                accessToken: accessToken
            )
            AppAnalytics.track(.chatMessageSent, ["chat_type": chatType, "message_type": "media"])
            messages = try await SupabaseService.shared.fetchRecentMessages(leagueId: leagueId, accessToken: accessToken)
            await refreshAvatars(accessToken: accessToken)
        } catch {
            errorMessage = "Failed to send message."
        }
    }

    func sendPhoto(_ item: PhotosPickerItem, userId: String, username: String, accessToken: String) async {
        isUploadingMedia = true
        defer { isUploadingMedia = false }
        do {
            let media = try await ChatPhotoUpload.upload(item: item, userID: userId, accessToken: accessToken)
            await sendMedia(media, userId: userId, username: username, accessToken: accessToken)
        } catch {
            print("[Chat] photo upload failed: \(error.localizedDescription)")
            errorMessage = "Failed to send photo."
        }
    }

    /// Surfaced via `.alert` on the chat view when a send is blocked.
    var blockedMessageAlert: String?

    func startPolling(accessToken: String) {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)  // 4 seconds
                guard !Task.isCancelled else { break }
                if let leagueId = self?.leagueId,
                   let updated = try? await SupabaseService.shared.fetchRecentMessages(leagueId: leagueId, accessToken: accessToken) {
                    self?.messages = updated
                    await self?.refreshAvatars(accessToken: accessToken)
                    await self?.refreshReactions(accessToken: accessToken)
                } else if self?.leagueId == nil,
                          let updated = try? await SupabaseService.shared.fetchRecentMessages(leagueId: nil, accessToken: accessToken) {
                    self?.messages = updated
                    await self?.refreshAvatars(accessToken: accessToken)
                    await self?.refreshReactions(accessToken: accessToken)
                }
            }
        }
    }

    func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    /// Fetch avatar URLs for any senders we don't yet have a mapping for.
    /// Idempotent — only hits the API when there are new userIDs.
    private func refreshAvatars(accessToken: String) async {
        let missing = Array(Set(messages.map(\.userId)).subtracting(avatarsByUserID.keys))
        guard !missing.isEmpty else { return }
        if let profiles = try? await SupabaseService.shared.fetchProfiles(userIDs: missing, accessToken: accessToken) {
            for p in profiles {
                avatarsByUserID[p.id] = p.avatarUrl ?? ""
            }
        }
    }

    /// Pulls reactions for every currently-loaded message. Replaces the
    /// whole map each call so reactions removed by other users disappear.
    func refreshReactions(accessToken: String) async {
        let ids = messages.map(\.id)
        guard !ids.isEmpty else { return }
        if let reactions = try? await SupabaseService.shared.fetchChatReactions(messageIDs: ids, accessToken: accessToken) {
            reactionsByMessageID = Dictionary(grouping: reactions, by: \.messageId)
        }
    }

    /// Toggles the current user's reaction. If they already reacted with
    /// this emoji, the reaction is removed; otherwise it's added.
    /// Optimistically updates the local map before the server roundtrip.
    func toggleReaction(messageID: String, emoji: String, userID: String, accessToken: String) async {
        let existing = (reactionsByMessageID[messageID] ?? []).first(where: { $0.userId == userID && $0.emoji == emoji })
        if existing != nil {
            reactionsByMessageID[messageID]?.removeAll { $0.userId == userID && $0.emoji == emoji }
            try? await SupabaseService.shared.removeChatReaction(messageID: messageID, userID: userID, emoji: emoji, accessToken: accessToken)
        } else {
            let optimistic = ChatReactionRecord(
                id: UUID().uuidString, messageId: messageID,
                userId: userID, emoji: emoji, createdAt: Date()
            )
            reactionsByMessageID[messageID, default: []].append(optimistic)
            try? await SupabaseService.shared.addChatReaction(messageID: messageID, userID: userID, emoji: emoji, accessToken: accessToken)
        }
        await refreshReactions(accessToken: accessToken)
    }
}

// MARK: - Chat List View (Messages-style room list)

/// Unread message counts per chat room, shared by the Chat tab badge and
/// the chat list rows. Unread = someone else's message newer than the room's
/// `chat_last_read_` time (stamped when you enter and leave the room).
@Observable
@MainActor
final class ChatUnreadStore {
    static let shared = ChatUnreadStore()

    /// leagueId (nil = All Chat) → unread count. A room missing here failed
    /// to load, so the list falls back to its dot.
    private(set) var counts: [String?: Int] = [:]
    var total: Int { counts.values.reduce(0, +) }

    /// The room on screen right now; it always reads 0.
    private var openRoom: String?? = .none
    /// When each room was last marked read, so a refresh that started
    /// earlier can't bring its old count back.
    private var markedReadAt: [String?: Date] = [:]
    /// DM + group rooms (Best Ball leagues come from the VM each time).
    private var otherRooms: [String] = []
    private var lastRoomDiscovery: Date = .distantPast

    func enter(_ leagueId: String?) {
        openRoom = .some(leagueId)
        markRead(leagueId)
    }

    func leave(_ leagueId: String?) {
        if openRoom == .some(leagueId) { openRoom = .none }
        markRead(leagueId)
    }

    func markRead(_ leagueId: String?) {
        markedReadAt[leagueId] = Date()
        if counts[leagueId] != nil { counts[leagueId] = 0 }
    }

    /// Chat list path: it has already loaded every room.
    func refresh(rooms: [String?], userID: String, accessToken: String) async {
        otherRooms = rooms.compactMap { $0 }.filter { $0.hasPrefix("dm-") || $0.hasPrefix("group-") }
        lastRoomDiscovery = Date()
        await fetch(rooms: rooms, userID: userID, accessToken: accessToken)
    }

    /// Tab badge path (launch, foreground, 60s poll): rediscovers DM and
    /// group rooms at most every 10 minutes.
    func refresh(leagueIDs: [String], userID: String, accessToken: String) async {
        if Date().timeIntervalSince(lastRoomDiscovery) > 600 {
            async let dms = SupabaseService.shared.fetchDMConversations(userID: userID, accessToken: accessToken)
            async let groups = ChatListView.fetchGroupChats(userID: userID, accessToken: accessToken)
            let dmRooms = ((try? await dms) ?? []).compactMap(\.leagueId)
            otherRooms = dmRooms + (await groups).map(\.leagueId)
            lastRoomDiscovery = Date()
        }
        let rooms: [String?] = [nil] + Array(Set(leagueIDs + otherRooms))
        await fetch(rooms: rooms, userID: userID, accessToken: accessToken)
    }

    private func fetch(rooms: [String?], userID: String, accessToken: String) async {
        let started = Date()
        var lastRead: [String?: Date] = [:]
        for room in rooms { lastRead[room] = ChatListView.lastRead(leagueId: room) }
        var fresh = await SupabaseService.shared.fetchUnreadCounts(lastRead: lastRead, excludingUserID: userID, accessToken: accessToken)
        for (room, at) in markedReadAt where at > started && fresh[room] != nil {
            fresh[room] = 0
        }
        if case let .some(open) = openRoom, fresh[open] != nil { fresh[open] = 0 }
        counts = fresh
    }
}

struct ChatListView: View {
    var bestBallViewModel: BestBallViewModel
    var golfTiersViewModel: GolfTiersViewModel
    var playoffTiersViewModel: PlayoffTiersViewModel
    var soccerTiersViewModel: SoccerTiersViewModel
    var tennisBracketViewModel: TennisBracketViewModel
    @EnvironmentObject private var auth: AuthViewModel
    @State private var searchText = ""
    @State private var dmConversations: [ChatMessageRecord] = []
    @State private var dmDisplayNames: [String: String] = [:]  // leagueId → other user's display name
    @State private var latestMessageDates: [String?: Date] = [:]  // leagueId → latest message date
    @State private var latestMessages: [String?: ChatMessageRecord] = [:]  // leagueId → newest message (preview)
    @State private var groupChatInfos: [GroupChatInfo] = []

    private var brandPurple: Color {
        DuelStyle.purple
    }

    static func lastRead(leagueId: String?) -> Date {
        UserDefaults.standard.object(forKey: "chat_last_read_\(leagueId ?? "all")") as? Date ?? .distantPast
    }

    private func hasUnread(leagueId: String?) -> Bool {
        if let count = ChatUnreadStore.shared.counts[leagueId] { return count > 0 }
        guard let latest = latestMessageDates[leagueId] else { return false }
        return latest > Self.lastRead(leagueId: leagueId)
    }

    /// Mark a chat as read (call when user enters the room)
    static func markAsRead(leagueId: String?) {
        let key = "chat_last_read_\(leagueId ?? "all")"
        UserDefaults.standard.set(Date(), forKey: key)
        ChatUnreadStore.shared.markRead(leagueId)
    }

    var body: some View {
        NavigationStack {
            List {
                if matchesSearch("All Chat", "Everyone in DuelFantasy") {
                    // All Chat — always at the top
                    NavigationLink(value: ChatRoom(id: "all", title: "All Chat", leagueId: nil, sport: nil)) {
                        chatRow(
                            icon: "bubble.left.and.bubble.right.fill",
                            iconColor: brandPurple,
                            title: "All Chat",
                            subtitle: "Everyone in DuelFantasy",
                            showUnreadDot: hasUnread(leagueId: nil),
                            leagueId: .some(nil)
                        )
                    }
                    .listRowBackground(DuelHeroBackground())
                }

                // Direct Messages
                if !visibleDMs.isEmpty {
                    Section {
                        ForEach(visibleDMs) { convo in
                            let displayName = dmDisplayNames[convo.leagueId ?? ""] ?? (convo.userId == auth.userID ? "Direct Message" : convo.username)
                            NavigationLink(value: ChatRoom(
                                id: convo.leagueId ?? "",
                                title: displayName,
                                leagueId: convo.leagueId,
                                sport: nil
                            )) {
                                chatRow(
                                    icon: "person.fill",
                                    iconColor: .blue,
                                    title: displayName,
                                    subtitle: {
                                        let text = ChatMedia.previewText(convo.body)
                                        return String(text.prefix(40)) + (text.count > 40 ? "..." : "")
                                    }(),
                                    showUnreadDot: hasUnread(leagueId: convo.leagueId),
                                    leagueId: convo.leagueId
                                )
                            }
                        }
                    } header: {
                        Text("DIRECT MESSAGES")
                            .font(.duelDisplay(20, relativeTo: .headline))
                            .foregroundStyle(DuelStyle.purple)
                            .textCase(nil)
                    }
                }

                // League chats
                if !visibleLeagues.isEmpty {
                    Section {
                        ForEach(visibleLeagues) { league in
                            NavigationLink(value: ChatRoom(id: league.id, title: league.title, leagueId: league.id, sport: league.sport)) {
                                chatRow(
                                    icon: sportIcon(league.sport),
                                    iconColor: sportColor(league.sport),
                                    title: league.title,
                                    subtitle: "\(league.sport) Best Ball",
                                    showUnreadDot: hasUnread(leagueId: league.id),
                                    leagueId: league.id
                                )
                            }
                        }
                    } header: {
                        Text("LEAGUE CHATS")
                            .font(.duelDisplay(20, relativeTo: .headline))
                            .foregroundStyle(DuelStyle.purple)
                            .textCase(nil)
                    }
                }

                // Group Chats (from Tiers / Bracket games)
                if !visibleGroups.isEmpty {
                    Section {
                        ForEach(visibleGroups) { info in
                            NavigationLink(value: ChatRoom(
                                id: info.leagueId,
                                title: info.name,
                                leagueId: info.leagueId,
                                sport: nil
                            )) {
                                chatRow(
                                    icon: info.icon,
                                    iconColor: info.iconColor,
                                    title: info.name,
                                    subtitle: "\(info.gameTypeLabel) • \(info.tournamentName)",
                                    showUnreadDot: hasUnread(leagueId: info.leagueId),
                                    leagueId: info.leagueId
                                )
                            }
                        }
                    } header: {
                        Text("GROUP CHATS")
                            .font(.duelDisplay(20, relativeTo: .headline))
                            .foregroundStyle(DuelStyle.purple)
                            .textCase(nil)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(18)
            .scrollContentBackground(.hidden)
            .background(DuelStyle.page)
            .navigationTitle("Messages")
            .toolbar { ToolbarItem(placement: .principal) { DuelMasthead(title: "Messages") } }
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Find a friend or league")
            .overlay {
                if !searchText.isEmpty && !hasSearchResults {
                    ContentUnavailableView.search(text: searchText)
                }
            }
            .navigationDestination(for: ChatRoom.self) { room in
                ChatRoomView(leagueId: room.leagueId, title: room.title)
            }
            .task {
                if bestBallViewModel.myLeagues.isEmpty {
                    await bestBallViewModel.loadMyLeagues()
                }
                await loadDMConversations()
                await loadGroupChats()
                await loadUnreadIndicators()
            }
            // Coming back from a room: refresh previews/times so the row
            // shows the message you just sent and re-sorts by recency.
            .onAppear {
                Task { await loadUnreadIndicators() }
            }
            .refreshable {
                await bestBallViewModel.loadMyLeagues()
                await loadDMConversations()
                await loadGroupChats()
                await loadUnreadIndicators()
            }
        }
    }

    private var visibleDMs: [ChatMessageRecord] {
        dmConversations.filter { matchesSearch(dmDisplayNames[$0.leagueId ?? ""] ?? $0.username, ChatMedia.previewText($0.body)) }
    }

    private var visibleLeagues: [BestBallLeague] {
        byRecency(bestBallViewModel.myLeagues, id: \.id).filter { matchesSearch($0.title, $0.sport) }
    }

    private var visibleGroups: [GroupChatInfo] {
        byRecency(groupChatInfos, id: \.leagueId).filter { matchesSearch($0.name, $0.tournamentName) }
    }

    private func matchesSearch(_ title: String, _ subtitle: String) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || title.localizedCaseInsensitiveContains(query) || subtitle.localizedCaseInsensitiveContains(query)
    }

    private var hasSearchResults: Bool {
        matchesSearch("All Chat", "Everyone in DuelFantasy")
        || !visibleDMs.isEmpty || !visibleLeagues.isEmpty || !visibleGroups.isEmpty
    }

    private func loadDMConversations() async {
        guard let token = auth.accessToken, let userID = auth.userID else { return }
        let convos = (try? await SupabaseService.shared.fetchDMConversations(userID: userID, accessToken: token)) ?? []
        dmConversations = convos

        // Resolve other user's display name for each DM conversation
        var otherUserIDs: [String: String] = [:]  // leagueId → otherUserID
        for convo in convos {
            guard let lid = convo.leagueId, lid.hasPrefix("dm-") else { continue }
            let parts = lid.dropFirst(3).split(separator: "-")  // remove "dm-" prefix
            // DM ID format: dm-{uuid1}-{uuid2} — UUIDs contain hyphens, so rejoin properly
            // The ID is: dm-{min(id1,id2)}-{max(id1,id2)}
            // Since UUIDs are 36 chars each (with hyphens), extract them by position
            let remainder = String(lid.dropFirst(3)) // everything after "dm-"
            if remainder.count >= 73 { // 36 + 1 + 36
                let firstID = String(remainder.prefix(36))
                let secondID = String(remainder.suffix(36))
                let otherID = firstID == userID ? secondID : firstID
                otherUserIDs[lid] = otherID
            }
        }

        // Fetch profiles for all other users we don't already have names for
        let idsToFetch = Array(Set(otherUserIDs.values))
        guard !idsToFetch.isEmpty else { return }

        if let profiles = try? await SupabaseService.shared.fetchProfiles(userIDs: idsToFetch, accessToken: token) {
            var names: [String: String] = [:]
            let profilesByID = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
            for (leagueId, otherID) in otherUserIDs {
                if let profile = profilesByID[otherID] {
                    names[leagueId] = profile.username
                }
            }
            dmDisplayNames = names
        }
    }

    private func loadGroupChats() async {
        guard let token = auth.accessToken, let userID = auth.userID else { return }
        groupChatInfos = await Self.fetchGroupChats(userID: userID, accessToken: token)
    }

    /// Every Tiers / Bracket group the user is in, as chat rooms.
    static func fetchGroupChats(userID: String, accessToken token: String) async -> [GroupChatInfo] {
        // Fetch all groups from all 4 game types in parallel
        var infos: [GroupChatInfo] = []

        await withTaskGroup(of: [GroupChatInfo].self) { group in
            // Golf Tiers
            group.addTask {
                guard let records = try? await SupabaseService.shared.fetchAllMyGolfTiersGroups(userID: userID, accessToken: token) else { return [] }
                return records.map { r in
                    let tournamentName = GolfTiersTournament.majorTitle(for: r.tournamentID)
                        .replacingOccurrences(of: " Tiers", with: "")
                    return GroupChatInfo(
                        id: "golf-\(r.id)",
                        name: r.name,
                        gameType: "golf_tiers",
                        tournamentName: tournamentName,
                        leagueId: "group-golf_tiers-\(r.id)"
                    )
                }
            }

            // Playoff Tiers
            group.addTask {
                guard let records = try? await SupabaseService.shared.fetchAllMyPlayoffTiersGroups(userID: userID, accessToken: token) else { return [] }
                return records.map { r in
                    // Tournament ID format: "nba-playoffs-2026"
                    let parts = r.tournamentID.split(separator: "-")
                    let year = parts.last.map(String.init) ?? ""
                    let tournamentName: String
                    if r.tournamentID.hasPrefix(CFBPlayoffTiers.tournamentPrefix) {
                        tournamentName = "\(year) College Football Playoff"
                    } else {
                        tournamentName = r.tournamentID.hasPrefix("mlb-") ? "\(year) MLB Postseason" : "\(year) NBA Playoffs"
                    }
                    return GroupChatInfo(
                        id: "playoff-\(r.id)",
                        name: r.name,
                        gameType: "playoff_tiers",
                        tournamentName: tournamentName,
                        leagueId: "group-playoff_tiers-\(r.id)"
                    )
                }
            }

            // Soccer Tiers
            group.addTask {
                guard let records = try? await SupabaseService.shared.fetchAllMySoccerTiersGroups(userID: userID, accessToken: token) else { return [] }
                return records.map { r in
                    let tournamentName = SoccerTiersTournament.currentTitle()
                        .replacingOccurrences(of: " Tiers", with: "")
                    return GroupChatInfo(
                        id: "soccer-\(r.id)",
                        name: r.name,
                        gameType: "soccer_tiers",
                        tournamentName: tournamentName,
                        leagueId: "group-soccer_tiers-\(r.id)"
                    )
                }
            }

            // Tennis Bracket
            group.addTask {
                guard let records = try? await SupabaseService.shared.fetchAllMyTennisBracketGroups(userID: userID, accessToken: token) else { return [] }
                return records.map { r in
                    // Tournament ID format: "french_open-atp-2026"
                    let parts = r.tournamentID.split(separator: "-")
                    var tournamentName = r.tournamentID
                    if parts.count >= 3 {
                        let slamRaw = parts.dropLast(2).joined(separator: "-") // e.g. "french_open"
                        let drawRaw = String(parts[parts.count - 2]) // e.g. "atp"
                        if let slam = GrandSlam(rawValue: slamRaw) {
                            tournamentName = "\(slam.displayName) \(drawRaw.uppercased())"
                        }
                    }
                    return GroupChatInfo(
                        id: "tennis-\(r.id)",
                        name: r.name,
                        gameType: "tennis_bracket",
                        tournamentName: tournamentName,
                        leagueId: "group-tennis_bracket-\(r.id)"
                    )
                }
            }

            for await batch in group {
                infos.append(contentsOf: batch)
            }
        }

        // Sort by stable key so the chat list doesn't reorder every time
        // the user backs out of a chat room — TaskGroup completion order is
        // non-deterministic, which made FIFA / golf group rows visibly swap
        // positions after sending a message and returning.
        return infos.sorted { $0.id < $1.id }
    }

    private func loadUnreadIndicators() async {
        guard let token = auth.accessToken else { return }
        // Collect all room IDs we need timestamps for
        var roomIds: [String?] = [nil]  // All Chat
        for league in bestBallViewModel.myLeagues {
            roomIds.append(league.id)
        }
        // Include group chat room IDs
        for group in groupChatInfos {
            roomIds.append(group.leagueId)
        }
        // Fetch latest message dates from server
        let latest = await SupabaseService.shared.fetchLatestMessages(leagueIds: roomIds, accessToken: token)
        latestMessages = latest
        latestMessageDates = latest.mapValues(\.createdAt)
        // For DMs, use the createdAt from fetchDMConversations (already fetched, most recent message per DM)
        for convo in dmConversations {
            latestMessageDates[convo.leagueId] = convo.createdAt
            latestMessages[convo.leagueId] = convo
        }
        if let userID = auth.userID {
            await ChatUnreadStore.shared.refresh(rooms: roomIds + dmConversations.map(\.leagueId), userID: userID, accessToken: token)
        }
    }

    /// Rooms ordered newest-message-first (rooms with no messages keep
    /// their original order at the bottom), like Messages.
    private func byRecency<T>(_ items: [T], id: (T) -> String) -> [T] {
        items.enumerated().sorted { a, b in
            let da = latestMessageDates[id(a.element)], db = latestMessageDates[id(b.element)]
            switch (da, db) {
            case let (x?, y?): return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// Messages-style timestamp: "4:27 PM" today, "Yesterday", weekday
    /// within the week, otherwise a short date.
    private func previewTime(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        if let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: Date())).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.month(.defaultDigits).day().year(.twoDigits))
    }

    private func chatRow(icon: String, iconColor: Color, title: String, subtitle: String, showUnreadDot: Bool = false, leagueId: String?? = .none) -> some View {
        // `leagueId` present → show that room's newest message + time
        // instead of the static subtitle (falls back when the room is empty).
        let latest: ChatMessageRecord? = {
            guard case let .some(lid) = leagueId else { return nil }
            return latestMessages[lid]
        }()
        let unreadCount: Int? = {
            guard case let .some(lid) = leagueId else { return nil }
            return ChatUnreadStore.shared.counts[lid]
        }()
        let preview: String = {
            guard let latest else { return subtitle }
            let body = ChatMedia.previewText(latest.body.trimmingCharacters(in: .whitespacesAndNewlines))
            let mine = latest.userId == auth.userID
            let sender = mine ? "You" : latest.username
            return "\(sender): \(body)"
        }()
        let featured = leagueId.map { $0 == nil } ?? false
        return HStack(spacing: 12) {
            if icon == "person.fill" {
                DuelAvatar(name: title)
            } else {
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(featured ? DuelStyle.ink : iconColor)
                    .frame(width: 44, height: 44)
                    .background(featured ? DuelStyle.lime : iconColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.headline.weight(.heavy)).fontWidth(.condensed)
                        .foregroundStyle(featured ? Color.white : .primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let latest {
                        Text(previewTime(latest.createdAt))
                            .font(.caption2)
                            .foregroundStyle(featured ? DuelStyle.lime : (showUnreadDot ? DuelStyle.purple : .secondary))
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(featured ? Color.white.opacity(0.83) : (showUnreadDot ? .primary : .secondary))
                        .lineLimit(showUnreadDot ? 2 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let count = unreadCount, count > 0 {
                        Text(count > 99 ? "99+" : "\(count)")
                            .font(.caption.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(brandPurple, in: Capsule())
                            .padding(.top, 1)
                    } else if showUnreadDot {
                        Circle()
                            .fill(brandPurple)
                            .frame(width: 10, height: 10)
                            .padding(.top, 4)
                    }
                }
            }
        }
        .padding(.vertical, featured ? 14 : 8)
    }

    private func sportIcon(_ sport: String) -> String {
        switch sport {
        case "MLB": return "figure.baseball"
        case "NBA": return "figure.basketball"
        case "NHL": return "hockey.puck.fill"
        case "NFL", "CFB": return "figure.american.football"
        case "EPL": return "soccerball"
        default: return "sportscourt"
        }
    }

    private func sportColor(_ sport: String) -> Color {
        switch sport {
        case "MLB": return .red
        case "NBA": return .orange
        case "NFL", "CFB": return .blue
        case "EPL": return .green
        case "NHL": return .cyan
        default: return brandPurple
        }
    }
}

/// Navigation value for chat rooms
struct ChatRoom: Identifiable, Hashable {
    let id: String
    let title: String
    let leagueId: String?  // nil = All Chat
    let sport: String?
}

/// Info for a group chat room in the Messages tab
struct GroupChatInfo: Identifiable, Hashable {
    let id: String           // unique identifier
    let name: String         // group name, e.g. "Office Pool"
    let gameType: String     // "golf_tiers", "playoff_tiers", "soccer_tiers", "tennis_bracket"
    let tournamentName: String // "PGA Championship", "NBA Playoffs 2026", etc.
    let leagueId: String     // "group-golf_tiers-{uuid}"

    var icon: String {
        switch gameType {
        case "golf_tiers": return "figure.golf"
        case "playoff_tiers": return "figure.basketball"
        case "soccer_tiers": return "soccerball"
        case "tennis_bracket": return "figure.tennis"
        default: return "person.3.fill"
        }
    }

    var iconColor: Color {
        switch gameType {
        case "golf_tiers": return Color(red: 0.05, green: 0.45, blue: 0.25)
        case "playoff_tiers": return .orange
        case "soccer_tiers": return .green
        case "tennis_bracket": return .mint
        default: return .purple
        }
    }

    var gameTypeLabel: String {
        switch gameType {
        case "golf_tiers": return "Golf Tiers"
        case "playoff_tiers": return "Playoff Tiers"
        case "soccer_tiers": return "Soccer Tiers"
        case "tennis_bracket": return "Tennis Bracket"
        default: return "Group"
        }
    }
}

// MARK: - Chat Room View (individual message thread)

struct ChatRoomView: View {
    let leagueId: String?
    let title: String

    @EnvironmentObject private var auth: AuthViewModel
    @AppStorage("profile_name") private var profileName: String = ""
    @State private var viewModel: ChatViewModel
    /// When non-nil, the iMessage-style horizontal emoji picker is shown
    /// targeting this message. Set by long-press on a bubble; cleared on
    /// emoji tap or outside tap.
    @State private var reactionTargetMessageID: String?
    @State private var reactionDetails: ChatReactionDetailsTarget?
    /// Screen-coordinate frame of each rendered bubble. Lets the reaction
    /// picker overlay anchor itself directly above the bubble the user
    /// long-pressed, instead of always docking at the bottom of the
    /// screen — much less confusing when the bubble is high up.
    @State private var bubbleFrames: [String: CGRect] = [:]
    /// Tapping another sender’s avatar or name opens their shared player card.
    @State private var previewedUser: PlayerProfileTarget?
    @State private var showGIFPicker = false
    @State private var photoItem: PhotosPickerItem?
    /// Photo tapped in a bubble → full-screen viewer.
    @State private var viewingMedia: ChatMedia?

    @MainActor init(leagueId: String?, title: String, viewModel: ChatViewModel? = nil) {
        self.leagueId = leagueId
        self.title = title
        _viewModel = State(initialValue: viewModel ?? ChatViewModel())
    }

    private var brandPurple: Color {
        DuelStyle.purple
    }

    var body: some View {
        ZStack {
            chatBody
            if reactionTargetMessageID != nil {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            reactionTargetMessageID = nil
                        }
                    }
                reactionPickerOverlay
                    .transition(.scale(scale: 0.7, anchor: .center).combined(with: .opacity))
            }
        }
    }

    private var chatBody: some View {
        VStack(spacing: 0) {
            if viewModel.isLoading {
                Spacer()
                ProgressView("Loading chat...")
                    .foregroundStyle(.secondary)
                Spacer()
            } else if let error = viewModel.errorMessage, viewModel.messages.isEmpty {
                Spacer()
                Text(error)
                    .foregroundStyle(.secondary)
                    .padding()
                Spacer()
            } else if viewModel.messages.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.largeTitle).foregroundStyle(DuelStyle.purple)
                        .frame(width: 72, height: 72)
                        .background(DuelStyle.purple.opacity(0.10), in: RoundedRectangle(cornerRadius: 24))
                    Text("The conversation starts here").font(.headline)
                    Text("Talk matchups. Share a highlight. Say hello.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                Spacer()
            } else {
                messageList
            }

            Divider()
            inputBar
        }
        .alert("Message Blocked", isPresented: Binding(
            get: { viewModel.blockedMessageAlert != nil },
            set: { if !$0 { viewModel.blockedMessageAlert = nil } }
        ), actions: {
            Button("OK", role: .cancel) {}
        }, message: {
            Text(viewModel.blockedMessageAlert ?? "")
        })
        .onTapGesture {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        .background(DuelStyle.page)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .task {
            viewModel.leagueId = leagueId
            ChatListView.markAsRead(leagueId: leagueId)
            ChatUnreadStore.shared.enter(leagueId)
            guard let token = auth.accessToken else { return }
            await viewModel.loadMessages(accessToken: token)
            viewModel.startPolling(accessToken: token)
        }
        .onDisappear {
            ChatListView.markAsRead(leagueId: leagueId)
            ChatUnreadStore.shared.leave(leagueId)
            viewModel.stopPolling()
        }
        .fullScreenCover(item: Binding(
            get: { viewingMedia.map { IdentifiedMedia(media: $0) } },
            set: { viewingMedia = $0?.media }
        )) { item in
            ZStack {
                Color.black.ignoresSafeArea()
                RemoteAnimatedImage(url: item.media.url, maxPixel: 1600)
                    .aspectRatio(item.media.width / item.media.height, contentMode: .fit)
            }
            .overlay(alignment: .topTrailing) {
                Button { viewingMedia = nil } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .white.opacity(0.25))
                }
                .padding()
            }
            .onTapGesture { viewingMedia = nil }
        }
        .sheet(item: $previewedUser) { target in
            PlayerProfilePreviewSheet(target: target).environmentObject(auth)
        }
        .sheet(item: $reactionDetails) { target in
            ChatReactionDetailsSheet(target: target, chat: viewModel).environmentObject(auth)
        }
    }

    // MARK: - Message List

    /// A consecutive run of messages by the same sender within a short
    /// time window. Bunching them lets us draw the avatar + name once
    /// and tighten the spacing between bubbles in the same burst.
    private struct IdentifiedMedia: Identifiable {
        let media: ChatMedia
        var id: String { media.url.absoluteString }
    }

    private struct MessageGroup: Identifiable {
        let id: String
        let userId: String
        let username: String
        let isMe: Bool
        let messages: [ChatMessageRecord]
        let endTime: Date
    }

    private var messageGroups: [MessageGroup] {
        var groups: [MessageGroup] = []
        for message in viewModel.messages {
            let isMe = message.userId.lowercased() == auth.userID?.lowercased()
            // Bunch into the previous group if same sender AND within 2 min.
            if let last = groups.last,
               last.userId.lowercased() == message.userId.lowercased(),
               Calendar.current.isDate(last.endTime, inSameDayAs: message.createdAt),
               message.createdAt.timeIntervalSince(last.endTime) < 120 {
                let combined = last.messages + [message]
                groups[groups.count - 1] = MessageGroup(
                    id: last.id, userId: last.userId, username: last.username,
                    isMe: last.isMe, messages: combined, endTime: message.createdAt
                )
            } else {
                groups.append(MessageGroup(
                    id: message.id, userId: message.userId, username: message.username,
                    isMe: isMe, messages: [message], endTime: message.createdAt
                ))
            }
        }
        return groups
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(Array(messageGroups.enumerated()), id: \.element.id) { index, group in
                        if index == 0 || !Calendar.current.isDate(messageGroups[index - 1].endTime, inSameDayAs: group.endTime) {
                            Text(group.endTime.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Color.card, in: Capsule()).padding(.vertical, 8)
                        }
                        messageGroupView(group)
                            .id(group.messages.last?.id ?? group.id)
                    }
                }
                .padding(.vertical, 12)
            }
            // Anchor the content to the bottom of the scroll view so that
            // when the keyboard dismisses (or when there aren't enough
            // messages to fill the view) the messages sit just above the
            // input bar instead of leaving a chunk of whitespace below.
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: viewModel.messages.count) {
                if let last = viewModel.messages.last {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func messageGroupView(_ group: MessageGroup) -> some View {
        let avatarURL = viewModel.avatarsByUserID[group.userId] ?? ""
        // GroupMe-style layout: every sender is left-aligned with their
        // avatar and name. Your messages use solid logo purple and white text.
        return HStack(alignment: .top, spacing: 8) {
            if group.isMe || group.userId.isEmpty {
                avatarView(for: group.username, urlString: avatarURL)
                    .frame(minWidth: 40, minHeight: 44).accessibilityHidden(true)
            } else {
                Button {
                    Haptics.light()
                    previewedUser = PlayerProfileTarget(id: group.userId, name: group.username, avatarURL: avatarURL)
                } label: {
                    avatarView(for: group.username, urlString: avatarURL)
                        .frame(minWidth: 40, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel("View \(group.username)’s player card")
                    .accessibilityIdentifier("chatProfile-\(group.userId)")
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(group.isMe ? (group.username.isEmpty ? "You" : group.username) : group.username)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DuelStyle.purple)
                        // Tap another user's name to open a profile preview
                        // (RR / W-L / Add Friend). Disabled for the current
                        // user's own name.
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard !group.isMe, !group.userId.isEmpty else { return }
                            Haptics.light()
                            previewedUser = PlayerProfileTarget(id: group.userId, name: group.username, avatarURL: avatarURL)
                        }
                    Text((group.messages.first?.createdAt ?? Date()).formatted(date: .omitted, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, 4).padding(.bottom, 4)
                ForEach(Array(group.messages.enumerated()), id: \.element.id) { idx, message in
                    bubbleContent(message: message, isMe: group.isMe, position: bubblePosition(idx, count: group.messages.count))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
    }

    private enum BubblePosition { case single, top, middle, bottom }

    private func bubblePosition(_ idx: Int, count: Int) -> BubblePosition {
        if count == 1 { return .single }
        if idx == 0 { return .top }
        if idx == count - 1 { return .bottom }
        return .middle
    }

    private func bubbleContent(message: ChatMessageRecord, isMe: Bool, position: BubblePosition) -> some View {
        // Always-left-aligned layout, so every bubble uses the "incoming"
        // corner shape regardless of sender.
        let shape = bubbleShape(for: position, isMe: false)
        let bg: Color = isMe ? DuelStyle.logoPurple : Color.card
        let media = ChatMedia(body: message.body)
        return VStack(alignment: .leading, spacing: 0) {
            Group {
                if let media {
                    let size = media.displaySize()
                    RemoteAnimatedImage(url: media.url)
                        .frame(width: size.width, height: size.height)
                        .clipShape(shape)
                        .contentShape(shape)
                        .onTapGesture { viewingMedia = media }
                } else if let link = ChatPreviewLink(body: message.body) {
                    VStack(alignment: .leading, spacing: 2) {
                        ChatLinkPreviewCard(link: link, isMe: isMe,
                                            onDoubleTap: { reactWithThumbsUp(to: message.id) },
                                            onLongPress: { showReactions(for: message.id) })
                        if !link.caption.isEmpty {
                            messageBody(link.caption, isMe: isMe)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(bg)
                        }
                    }
                    .frame(maxWidth: 340, alignment: .leading)
                    .clipShape(shape)
                } else {
                    messageBody(message.body, isMe: isMe)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(bg)
                        .clipShape(shape)
                }
            }
                .background(
                    // Publishes this bubble's global frame into the
                    // shared `bubbleFrames` dict so the long-press
                    // picker overlay can anchor near it.
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { bubbleFrames[message.id] = proxy.frame(in: .global) }
                            .onChange(of: proxy.frame(in: .global)) { _, newFrame in
                                bubbleFrames[message.id] = newFrame
                            }
                    }
                )
                // Double-tap is the well-known iMessage shortcut for
                // "thumbs up." Fires before the long-press has a chance
                // to engage (count: 2 has higher precedence).
                .onTapGesture(count: 2) { reactWithThumbsUp(to: message.id) }
                // Win over the media bubble's single-tap viewer gesture.
                .highPriorityGesture(LongPressGesture(minimumDuration: 0.35)
                    .onEnded { _ in showReactions(for: message.id) })
                .accessibilityAction(named: "View reactions") { showReactionDetails(for: message.id) }
                .accessibilityIdentifier("chat-bubble-\(message.id)")
            // Negative top offset pulls the chip rail up so the chips
            // overlap the bottom edge of the bubble — matches GroupMe.
            reactionChipRail(for: message)
                .offset(y: -8)
                .padding(.leading, 8)
        }
    }

    private func reactWithThumbsUp(to messageID: String) {
        Haptics.light()
        guard let userID = auth.userID, let token = auth.accessToken else { return }
        Task {
            await viewModel.toggleReaction(messageID: messageID, emoji: "👍", userID: userID, accessToken: token)
        }
    }

    private func showReactions(for messageID: String) {
        Haptics.medium()
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            reactionTargetMessageID = messageID
        }
    }

    /// Standard emoji palette shown in the horizontal long-press picker.
    private static let reactionEmojis = ChatReactionSummary.palette

    /// Floating iMessage-style horizontal picker anchored to the bubble
    /// the user long-pressed. Falls back to a centered position if the
    /// bubble frame hasn't been measured yet.
    private var reactionPickerOverlay: some View {
        GeometryReader { screen in
            let summary = reactionTargetMessageID.map {
                ChatReactionSummary(messageID: $0, reactions: viewModel.reactionsByMessageID[$0] ?? [])
            }
            let hasReactions = (summary?.count ?? 0) > 0
            let pickerHeight: CGFloat = hasReactions ? 114 : 64
            let gap: CGFloat = 12
            let frame = reactionTargetMessageID.flatMap { bubbleFrames[$0] }
            let origin = screen.frame(in: .global).minY
            let bubbleTop = frame.map { $0.minY - origin } ?? screen.size.height * 0.5
            let bubbleBottom = frame.map { $0.maxY - origin } ?? screen.size.height * 0.5
            let idealY = bubbleTop > pickerHeight + gap
                ? bubbleTop - pickerHeight - gap : bubbleBottom + gap
            let centerY = min(max(pickerHeight / 2 + 8, idealY + pickerHeight / 2),
                              max(pickerHeight / 2 + 8, screen.size.height - pickerHeight / 2 - 8))
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Self.reactionEmojis, id: \.self) { emoji in
                            Button {
                                Haptics.light()
                                guard let messageID = reactionTargetMessageID,
                                      let userId = auth.userID,
                                      let token = auth.accessToken else { return }
                                Task {
                                    await viewModel.toggleReaction(messageID: messageID, emoji: emoji, userID: userId, accessToken: token)
                                }
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    reactionTargetMessageID = nil
                                }
                            } label: {
                                Text(emoji)
                                    .font(.system(size: 28))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                }.frame(height: 64)
                if hasReactions, let messageID = reactionTargetMessageID {
                    Divider()
                    Button { showReactionDetails(for: messageID) } label: {
                        HStack {
                            Label("View reactions", systemImage: "person.2.fill")
                            Spacer()
                            Text("\(summary?.count ?? 0)").monospacedDigit()
                            Image(systemName: "chevron.right").font(.caption.weight(.bold))
                        }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(DuelStyle.purple)
                        .padding(.horizontal, 18).frame(minHeight: 49)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("chat-view-reactions")
                }
            }
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).stroke(.black.opacity(0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
            .frame(width: max(0, screen.size.width - 48))
            .position(x: screen.size.width / 2, y: centerY)
        }
    }

    /// Horizontal rail of reaction chips under a bubble. GroupMe-style:
    /// every reaction shows a count (even 1), modest rounding, a thicker
    /// outline, and the outline goes BLUE when the current user has
    /// reacted with that emoji.
    @ViewBuilder
    private func reactionChipRail(for message: ChatMessageRecord) -> some View {
        let summary = ChatReactionSummary(messageID: message.id, reactions: viewModel.reactionsByMessageID[message.id] ?? [])
        if summary.count > 0 {
            HStack(spacing: 4) {
                ForEach(summary.groups) { group in
                    reactionChip(emoji: group.emoji, count: group.count,
                        isMine: group.userIDs.contains(auth.userID?.lowercased() ?? ""), messageID: message.id)
                }
            }
        }
    }

    private func reactionChip(emoji: String, count: Int, isMine: Bool, messageID: String) -> some View {
        let reactedBlue = Color(red: 0.0, green: 0.48, blue: 1.0)
        return Button { showReactionDetails(for: messageID, emoji: emoji) } label: {
            HStack(spacing: 4) {
                Text(emoji).font(.system(size: 13))
                Text("\(count)").font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(isMine ? reactedBlue : .secondary)
            }
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Color.card)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(isMine ? reactedBlue : Color(.systemGray3), lineWidth: 1.5))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(emoji), \(count) \(count == 1 ? "reaction" : "reactions")")
        .accessibilityHint("See who reacted. Touch and hold to change your reaction.")
        .accessibilityIdentifier("chat-reaction-\(messageID)-\(emoji)")
        .contextMenu {
            Button(isMine ? "Remove my \(emoji) reaction" : "React with \(emoji)") {
                guard let userID = auth.userID, let token = auth.accessToken else { return }
                Task { await viewModel.toggleReaction(messageID: messageID, emoji: emoji, userID: userID, accessToken: token) }
            }
        }
    }

    private func showReactionDetails(for messageID: String, emoji: String? = nil) {
        Haptics.light()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        reactionTargetMessageID = nil
        reactionDetails = ChatReactionDetailsTarget(messageID: messageID, emoji: emoji)
    }

    /// Per-position bubble shape that tightens internal corners when
    /// multiple bubbles stack from the same sender — gives the GroupMe
    /// "connected" look.
    private func bubbleShape(for position: BubblePosition, isMe: Bool) -> UnevenRoundedRectangle {
        let big: CGFloat = 16
        let small: CGFloat = 4
        switch position {
        case .single:
            return UnevenRoundedRectangle(cornerRadii: .init(topLeading: big, bottomLeading: big, bottomTrailing: big, topTrailing: big))
        case .top:
            return UnevenRoundedRectangle(cornerRadii: .init(
                topLeading: big,
                bottomLeading: isMe ? big : small,
                bottomTrailing: isMe ? small : big,
                topTrailing: big
            ))
        case .middle:
            return UnevenRoundedRectangle(cornerRadii: .init(
                topLeading: isMe ? big : small,
                bottomLeading: isMe ? big : small,
                bottomTrailing: isMe ? small : big,
                topTrailing: isMe ? small : big
            ))
        case .bottom:
            return UnevenRoundedRectangle(cornerRadii: .init(
                topLeading: isMe ? big : small,
                bottomLeading: big,
                bottomTrailing: big,
                topTrailing: isMe ? small : big
            ))
        }
    }

    /// Splits text into URLs vs plain runs and renders URLs as tappable
    /// styled links inline. AttributedString does the heavy lifting via
    /// NSDataDetector so we don't ship our own URL regex.
    @ViewBuilder
    private func messageBody(_ body: String, isMe: Bool) -> some View {
        if let attributed = try? AttributedString(markdown: linkifiedMarkdown(body)) {
            Text(attributed)
                .font(.subheadline)
                .foregroundStyle(isMe ? .white : .primary)
                .tint(isMe ? Color.white : brandPurple)
        } else {
            Text(body)
                .font(.subheadline)
                .foregroundStyle(isMe ? .white : .primary)
        }
    }

    /// Converts bare URLs in a string into Markdown links so AttributedString's
    /// markdown initializer styles them. Pre-escapes existing Markdown chars
    /// so user-typed brackets/parens don't accidentally become links.
    private func linkifiedMarkdown(_ body: String) -> String {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return body }
        let range = NSRange(body.startIndex..<body.endIndex, in: body)
        let matches = detector.matches(in: body, options: [], range: range)
        guard !matches.isEmpty else { return escapedMarkdown(body) }
        var result = ""
        var cursor = body.startIndex
        for match in matches {
            guard let r = Range(match.range, in: body), let url = match.url else { continue }
            // Append any text between the previous URL and this one, escaped.
            result += escapedMarkdown(String(body[cursor..<r.lowerBound]))
            let visible = String(body[r])
            result += "[\(visible)](\(url.absoluteString))"
            cursor = r.upperBound
        }
        result += escapedMarkdown(String(body[cursor..<body.endIndex]))
        return result
    }

    private func escapedMarkdown(_ s: String) -> String {
        // Minimal escape — just the characters that Markdown actively parses.
        var out = s
        for ch in ["\\", "*", "_", "`", "[", "]"] {
            out = out.replacingOccurrences(of: ch, with: "\\\(ch)")
        }
        return out
    }

    /// Circular avatar — falls back to a colored disc with the username's
    /// first letter when no image URL is set or the image fails to load.
    private func avatarView(for username: String, urlString: String) -> some View {
        Group {
            if !urlString.isEmpty, let url = URL(string: urlString) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        avatarFallback(for: username)
                    }
                }
                .frame(width: 32, height: 32)
                .clipShape(Circle())
            } else {
                avatarFallback(for: username)
            }
        }
    }

    private func avatarFallback(for username: String) -> some View {
        ZStack {
            Circle().fill(brandPurple.opacity(0.85))
            Text(String(username.prefix(1)).uppercased())
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 32, height: 32)
    }

    // MARK: - Input Bar

    private func sendMediaAction(_ send: @escaping (String, String, String) async -> Void) {
        guard let token = auth.accessToken, let userId = auth.userID else { return }
        let username = profileName.isEmpty ? "Anonymous" : profileName
        Task { await send(userId, username, token) }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 6) {
            PhotosPicker(selection: $photoItem, matching: .images) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13).fill(DuelStyle.purple.opacity(0.10)).frame(width: 40, height: 40)
                    if viewModel.isUploadingMedia {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(brandPurple)
                    }
                }
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel("Add photo")
            .disabled(viewModel.isUploadingMedia)
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                photoItem = nil
                Haptics.light()
                sendMediaAction { await viewModel.sendPhoto(item, userId: $0, username: $1, accessToken: $2) }
            }

            Button {
                Haptics.light()
                showGIFPicker = true
            } label: {
                Text("GIF")
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(brandPurple)
                    .frame(width: 44, height: 44)
                    .background(DuelStyle.purple.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 13))
            }
            .sheet(isPresented: $showGIFPicker) {
                GIFPickerSheet { media in
                    sendMediaAction { await viewModel.sendMedia(media, userId: $0, username: $1, accessToken: $2) }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }

            TextField("Message", text: $viewModel.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.subheadline)
                .lineLimit(1...4)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(DuelStyle.page)
                .clipShape(RoundedRectangle(cornerRadius: 20))

            Button {
                Haptics.light()
                guard let token = auth.accessToken,
                      let userId = auth.userID else { return }
                let username = profileName.isEmpty ? "Anonymous" : profileName
                Task {
                    await viewModel.send(userId: userId, username: username, accessToken: token)
                }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(viewModel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color(.systemGray3) : brandPurple)
            }
            .accessibilityLabel("Send message")
            .disabled(viewModel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.card)
    }


}
