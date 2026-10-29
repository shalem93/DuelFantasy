import Foundation
import Observation

struct ChatReactionDetailsTarget: Identifiable {
    let messageID: String
    var emoji: String? = nil
    var id: String { messageID + ":" + (emoji ?? "all") }
}

/// One count per person/emoji, scoped to the selected message. A person
/// can use multiple emojis; optimistic and saved copies must not double-count.
struct ChatReactionSummary {
    static let palette = ["👍", "❤️", "😂", "🔥", "😮", "😢", "🎉", "😍", "👀", "👏"]
    struct Group: Identifiable {
        let emoji: String
        let userIDs: [String]
        var id: String { emoji }
        var count: Int { userIDs.count }
    }
    struct Person: Identifiable {
        let id: String
        let emojis: [String]
    }
    let groups: [Group]
    let people: [Person]
    var count: Int { groups.reduce(0) { $0 + $1.count } }

    init(messageID: String, reactions: [ChatReactionRecord]) {
        var byUser: [String: Set<String>] = [:]
        for reaction in reactions where reaction.messageId.lowercased() == messageID.lowercased() {
            let user = reaction.userId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let emoji = reaction.emoji.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !user.isEmpty, !emoji.isEmpty else { continue }
            byUser[user, default: []].insert(emoji)
        }
        let emojis = Set(byUser.values.flatMap { $0 }).sorted {
            let left = Self.palette.firstIndex(of: $0) ?? Int.max
            let right = Self.palette.firstIndex(of: $1) ?? Int.max
            return left == right ? $0 < $1 : left < right
        }
        groups = emojis.map { emoji in
            Group(emoji: emoji, userIDs: byUser.keys.filter { byUser[$0]?.contains(emoji) == true }.sorted())
        }
        people = byUser.keys.sorted().map { user in
            Person(id: user, emojis: emojis.filter { byUser[user]?.contains($0) == true })
        }
    }

    func people(reactingWith emoji: String?) -> [Person] {
        guard let emoji else { return people }
        return people.filter { $0.emojis.contains(emoji) }
    }
}

/// Resolve every reactor, including people who haven't sent a chat message.
/// The room's existing reaction polling drives counts while this sheet is open.
@MainActor @Observable
final class ChatReactionProfiles {
    struct Client {
        var fetch: ([String], String) async throws -> [DFSProfileRecord]
        static let live = Client { ids, token in
            try await SupabaseService.shared.fetchProfiles(userIDs: ids, accessToken: token)
        }
    }
    private let client: Client
    private var scope: String?
    private var requestID = UUID()
    private(set) var profiles: [String: DFSProfileRecord] = [:]
    private(set) var isLoading = false
    private(set) var error: String?

    init(client: Client = .live) { self.client = client }

    func load(userIDs: [String], messageID: String, viewerID: String?, token: String?) async {
        let nextScope = "\(viewerID?.lowercased() ?? ""):\(messageID.lowercased())"
        if scope != nextScope {
            scope = nextScope
            requestID = UUID()
            profiles = [:]
            isLoading = false
            error = nil
        }
        guard let viewerID, !viewerID.isEmpty, let token, !token.isEmpty else { return }
        let wanted = Set(userIDs.map { $0.lowercased() }.filter { !$0.isEmpty })
        let missing = wanted.subtracting(profiles.keys).sorted()
        guard !missing.isEmpty else { error = nil; return }
        let request = UUID()
        requestID = request
        isLoading = true
        error = nil
        defer { if requestID == request { isLoading = false } }
        do {
            let rows = try await client.fetch(missing, token)
            guard !Task.isCancelled, requestID == request, scope == nextScope else { return }
            for row in rows where wanted.contains(row.id.lowercased()) {
                profiles[row.id.lowercased()] = row
            }
        } catch {
            guard !Task.isCancelled, requestID == request, scope == nextScope else { return }
            self.error = "Couldn't load some names. Try again."
        }
    }
}
