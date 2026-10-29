import Foundation
import Testing
@testable import DuelFantasy

@MainActor private final class ReactionProfileGate {
    private var continuation: CheckedContinuation<[DFSProfileRecord], Error>?
    private var started: CheckedContinuation<Void, Never>?
    private var isStarted = false
    func pause() async throws -> [DFSProfileRecord] {
        try await withCheckedThrowingContinuation {
            continuation = $0; isStarted = true
            started?.resume(); started = nil
        }
    }
    func waitUntilStarted() async {
        if isStarted { return }
        await withCheckedContinuation { started = $0 }
    }
    func finish(_ rows: [DFSProfileRecord]) { continuation?.resume(returning: rows); continuation = nil }
}

@MainActor
struct ChatReactionDetailsTests {
    private func reaction(_ user: String, _ emoji: String, message: String = "message", id: String = UUID().uuidString) -> ChatReactionRecord {
        .init(id: id, messageId: message, userId: user, emoji: emoji, createdAt: Date())
    }
    private func profile(_ user: String, name: String? = nil) -> DFSProfileRecord {
        .init(id: user, username: name ?? user, rrScore: nil, wins: nil, losses: nil, avatarUrl: "https://example.com/\(user).jpg")
    }

    @Test func eachPersonKeepsTheirOwnEmojisAndOnlyTheSelectedMessageCounts() {
        let summary = ChatReactionSummary(messageID: "MESSAGE", reactions: [
            reaction("sam", "🔥"), reaction("tk", "🔥"), reaction("tk", "😂"),
            reaction("stranger", "❤️", message: "other-message")])
        #expect(summary.count == 3 && summary.people.count == 2)
        #expect(summary.groups.first(where: { $0.emoji == "🔥" })?.count == 2)
        #expect(summary.people.first(where: { $0.id == "tk" })?.emojis == ["😂", "🔥"])
        #expect(summary.people(reactingWith: "🔥").map(\.id) == ["sam", "tk"])
        #expect(summary.people(reactingWith: "😂").map(\.id) == ["tk"])
        #expect(summary.people(reactingWith: nil).count == 2)
        #expect(summary.people(reactingWith: "❤️").isEmpty)
    }

    @Test func optimisticDuplicatesAndMixedCaseUserIDsDoNotInflateCounts() {
        let summary = ChatReactionSummary(messageID: "message", reactions: [
            reaction("SAM", "🔥", id: "optimistic"), reaction("sam", "🔥", id: "saved"),
            reaction("sam", "❤️"), reaction("", "🔥"), reaction("tk", " ")])
        #expect(summary.count == 2 && summary.people.count == 1)
        #expect(summary.groups.allSatisfy { $0.count == 1 })
        #expect(summary.people.first?.emojis == ["❤️", "🔥"])
    }

    @Test func legacyCustomEmojiAndEmptyMessagesHaveStableFilters() {
        let rows = [reaction("a", "🏀"), reaction("b", "🔥"), reaction("b", "🏀")]
        let first = ChatReactionSummary(messageID: "message", reactions: rows)
        let second = ChatReactionSummary(messageID: "message", reactions: rows.reversed())
        #expect(first.groups.map(\.emoji) == second.groups.map(\.emoji))
        #expect(first.groups.first(where: { $0.emoji == "🏀" })?.count == 2)
        #expect(ChatReactionSummary(messageID: "missing", reactions: rows).count == 0)
    }

    @Test func peopleWhoNeverPostedStillLoadTheirNamesAndPhotos() async {
        var requested: [String] = []
        let model = ChatReactionProfiles(client: .init { ids, _ in
            requested = ids
            return [profile("SILENT", name: "Silent Rival"), profile("poster", name: "Sam.i.am")]
        })
        await model.load(userIDs: ["poster", "silent", "SILENT"], messageID: "message", viewerID: "viewer", token: "test")
        #expect(requested == ["poster", "silent"])
        #expect(model.profiles["silent"]?.username == "Silent Rival")
        #expect(model.profiles["silent"]?.avatarUrl == "https://example.com/SILENT.jpg")
        #expect(model.error == nil && !model.isLoading)
    }

    @Test func profileFailuresAreVisibleAndRetryable() async {
        var fail = true
        let model = ChatReactionProfiles(client: .init { _, _ in
            if fail { throw URLError(.notConnectedToInternet) }
            return [profile("silent")]
        })
        await model.load(userIDs: ["silent"], messageID: "message", viewerID: "viewer", token: "test")
        #expect(model.error != nil && model.profiles.isEmpty && !model.isLoading)
        fail = false
        await model.load(userIDs: ["silent"], messageID: "message", viewerID: "viewer", token: "test")
        #expect(model.error == nil && model.profiles["silent"] != nil)
    }

    @Test func newReactorProfilesLoadWithoutRefetchingEveryone() async {
        var requests: [[String]] = []
        let model = ChatReactionProfiles(client: .init { ids, _ in
            requests.append(ids)
            return ids.map { profile($0) } + [profile("not-requested")]
        })
        await model.load(userIDs: ["a"], messageID: "message", viewerID: "viewer", token: "test")
        await model.load(userIDs: ["a", "b"], messageID: "message", viewerID: "viewer", token: "test")
        await model.load(userIDs: ["a", "b"], messageID: "message", viewerID: "viewer", token: "test")
        #expect(requests == [["a"], ["b"]])
        #expect(model.profiles.keys.sorted() == ["a", "b"])
    }

    @Test func lateProfileReadCannotCrossAccountsOrMessages() async {
        for otherMessage in [false, true] {
            let gate = ReactionProfileGate()
            var reads = 0
            let model = ChatReactionProfiles(client: .init { _, _ in
                reads += 1
                return reads == 1 ? try await gate.pause() : [profile("b")]
            })
            let old = Task { await model.load(userIDs: ["a"], messageID: "old", viewerID: "viewer", token: "test") }
            await gate.waitUntilStarted()
            await model.load(userIDs: ["b"], messageID: otherMessage ? "new" : "old",
                viewerID: otherMessage ? "viewer" : "new-viewer", token: "test")
            gate.finish([profile("a")])
            await old.value
            #expect(model.profiles.keys.sorted() == ["b"] && !model.isLoading)
        }
    }

    @Test func missingCredentialsAndNoReactionsNeverFetchProfiles() async {
        var calls = 0
        let model = ChatReactionProfiles(client: .init { _, _ in calls += 1; return [] })
        await model.load(userIDs: ["a"], messageID: "message", viewerID: nil, token: "test")
        await model.load(userIDs: ["a"], messageID: "message", viewerID: "viewer", token: nil)
        await model.load(userIDs: [], messageID: "message", viewerID: "viewer", token: "test")
        #expect(calls == 0 && model.profiles.isEmpty && !model.isLoading)
    }
}
