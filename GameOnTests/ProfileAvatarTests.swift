import Foundation
import Testing
@testable import DuelFantasy

@MainActor private final class AvatarGate<Value> {
    private var pending: CheckedContinuation<Value, Error>?
    private var started: CheckedContinuation<Void, Never>?
    private var didStart = false
    func pause() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            didStart = true
            started?.resume()
            started = nil
        }
    }
    func waitUntilStarted() async {
        if didStart { return }
        await withCheckedContinuation { started = $0 }
    }
    func finish(_ value: Value) { pending?.resume(returning: value); pending = nil }
}

@MainActor
struct ProfileAvatarTests {
    private func defaults() -> UserDefaults {
        UserDefaults(suiteName: "avatar-tests-\(UUID().uuidString)")!
    }
    private func photo(_ owner: String, version: Int = 1) -> String {
        "\(SupabaseConfig.url.absoluteString)/storage/v1/object/public/avatars/\(owner)/avatar.jpg?t=\(version)"
    }
    private func profile(_ owner: String, _ url: String?) -> DFSProfileRecord {
        .init(id: owner, username: "Same Name", rrScore: nil, wins: nil, losses: nil, avatarUrl: url)
    }
    private func client(_ avatar: String? = nil) -> ProfileAvatarStore.Client {
        .init(profile: { user, _ in profile(user, avatar) },
            upload: { user, _, _ in photo(user) }, save: { _, _, _ in })
    }

    @Test func legacyDeviceWidePhotoIsNeverAssignedToAnyAccount() async {
        let disk = defaults()
        disk.set(photo("a"), forKey: "profile_avatar_url")
        let store = ProfileAvatarStore(defaults: disk, client: client())
        #expect(disk.string(forKey: "profile_avatar_url") == nil)
        for owner in ["a", "b"] {
            store.activate(userID: owner)
            #expect(store.url(for: owner) == nil)
            await store.refresh(userID: owner, token: "test")
            #expect(store.url(for: owner) == nil)
        }
    }

    @Test func cacheIsOwnedByUserIDAcrossSwitchesAndRelaunches() async {
        let disk = defaults()
        let store = ProfileAvatarStore(defaults: disk, client: client(photo("a")))
        store.activate(userID: "A")
        await store.refresh(userID: "A", token: "test")
        #expect(store.url(for: "a")?.absoluteString == photo("a"))
        #expect(store.url(for: "b") == nil) // Even before the auth-change callback.
        store.activate(userID: "b")
        #expect(store.url(for: "b") == nil)
        #expect(store.url(for: "a") == nil)
        let reopened = ProfileAvatarStore(defaults: disk, client: client())
        reopened.activate(userID: "b")
        #expect(reopened.url(for: "b") == nil)
        reopened.activate(userID: "a")
        #expect(reopened.url(for: "A")?.absoluteString == photo("a"))
        reopened.activate(userID: nil)
        #expect(reopened.url(for: "a") == nil && reopened.url(for: nil) == nil)
    }

    @Test func emptyServerPhotoClearsOnlyItsOwnersCachedImage() async {
        for missing in [nil, "", "   "] as [String?] {
            let disk = defaults()
            disk.set(["a": photo("a"), "b": photo("b")], forKey: ProfileAvatarStore.cacheKey)
            let store = ProfileAvatarStore(defaults: disk, client: client(missing))
            store.activate(userID: "b")
            await store.refresh(userID: "b", token: "test")
            #expect(store.url(for: "b") == nil)
            let cache = disk.dictionary(forKey: ProfileAvatarStore.cacheKey) as? [String: String]
            #expect(cache?["a"] == photo("a") && cache?["b"] == nil)
        }
    }

    @Test func failedReadKeepsOnlyThisAccountsOwnPhoto() async {
        let disk = defaults()
        disk.set(["a": photo("a")], forKey: ProfileAvatarStore.cacheKey)
        var service = client()
        service.profile = { _, _ in throw URLError(.notConnectedToInternet) }
        let store = ProfileAvatarStore(defaults: disk, client: service)
        store.activate(userID: "a")
        await store.refresh(userID: "a", token: "test")
        #expect(store.url(for: "a")?.absoluteString == photo("a"))
        store.activate(userID: "b")
        await store.refresh(userID: "b", token: "test")
        #expect(store.url(for: "b") == nil)
    }

    @Test func foreignServerRowsAndStorageFoldersCannotProvideAnotherUsersPhoto() async {
        var service = client(photo("a"))
        let store = ProfileAvatarStore(defaults: defaults(), client: service)
        store.activate(userID: "b")
        await store.refresh(userID: "b", token: "test") // Correct row, wrong storage owner.
        #expect(store.url(for: "b") == nil)
        service.profile = { _, _ in profile("a", photo("a")) }
        let wrongRow = ProfileAvatarStore(defaults: defaults(), client: service)
        wrongRow.activate(userID: "b")
        await wrongRow.refresh(userID: "b", token: "test")
        #expect(wrongRow.url(for: "b") == nil)
    }

    @Test func lateProfileReadCannotChangeNextAccountOrASubsequentSignIn() async {
        for next in ["b", "a"] {
            let gate = AvatarGate<DFSProfileRecord?>()
            var service = client()
            service.profile = { _, _ in try await gate.pause() }
            let store = ProfileAvatarStore(defaults: defaults(), client: service)
            store.activate(userID: "a")
            let request = Task { await store.refresh(userID: "a", token: "old") }
            await gate.waitUntilStarted()
            store.activate(userID: nil)
            store.activate(userID: next)
            gate.finish(profile("a", photo("a")))
            await request.value
            #expect(store.url(for: next) == nil)
        }
    }

    @Test func newestProfileReadWinsWhenResponsesArriveOutOfOrder() async {
        let gate = AvatarGate<DFSProfileRecord?>()
        var reads = 0
        var service = client()
        service.profile = { user, _ in
            reads += 1
            return reads == 1 ? try await gate.pause() : profile(user, photo(user, version: 2))
        }
        let store = ProfileAvatarStore(defaults: defaults(), client: service)
        store.activate(userID: "a")
        let old = Task { await store.refresh(userID: "a", token: "test") }
        await gate.waitUntilStarted()
        await store.refresh(userID: "a", token: "test")
        gate.finish(profile("a", nil))
        await old.value
        #expect(store.url(for: "a")?.absoluteString == photo("a", version: 2))
    }

    @Test func switchingDuringUploadPreventsSavingAndDoesNotStopNewAccountsSpinner() async throws {
        let gate = AvatarGate<String>()
        var saves: [String] = []
        var service = client()
        service.upload = { _, _, _ in try await gate.pause() }
        service.save = { owner, _, _ in saves.append(owner) }
        let store = ProfileAvatarStore(defaults: defaults(), client: service)
        store.activate(userID: "a")
        let old = try #require(store.beginUpload(for: "a"))
        let request = Task { try await store.uploadJPEG(Data([1]), operation: old, token: "a-token") }
        await gate.waitUntilStarted()
        store.activate(userID: "b")
        let next = try #require(store.beginUpload(for: "b"))
        gate.finish(photo("a"))
        try await request.value
        store.finishUpload(old)
        store.showUploadError("Old error", for: old)
        #expect(saves.isEmpty && store.url(for: "b") == nil)
        #expect(store.isUploading && store.uploadError == nil && store.isCurrent(next))
        store.finishUpload(next)
        #expect(!store.isUploading)
    }

    @Test func switchingDuringProfileSaveNeverPublishesPhotoToNewAccount() async throws {
        let gate = AvatarGate<Void>()
        var savedOwners: [String] = []
        var service = client()
        service.save = { owner, _, _ in savedOwners.append(owner); try await gate.pause() }
        let store = ProfileAvatarStore(defaults: defaults(), client: service)
        store.activate(userID: "a")
        let operation = try #require(store.beginUpload(for: "a"))
        let request = Task { try await store.uploadJPEG(Data([1]), operation: operation, token: "a-token") }
        await gate.waitUntilStarted()
        store.activate(userID: "b")
        gate.finish(())
        try await request.value
        #expect(savedOwners == ["a"] && store.url(for: "b") == nil && !store.isUploading)
    }

    @Test func anOldPickerSelectionCannotStartUploadingAfterSwitchingBack() async throws {
        var uploads = 0
        var service = client()
        service.upload = { owner, _, _ in uploads += 1; return photo(owner) }
        let store = ProfileAvatarStore(defaults: defaults(), client: service)
        store.activate(userID: "a")
        let operation = try #require(store.beginUpload(for: "a"))
        store.activate(userID: "b")
        store.activate(userID: "a")
        try await store.uploadJPEG(Data([1]), operation: operation, token: "old")
        #expect(uploads == 0 && store.url(for: "a") == nil)
    }

    @Test func aPendingRefreshCannotEraseANewlyUploadedPhoto() async throws {
        let gate = AvatarGate<DFSProfileRecord?>()
        var saved: [(String, String, String)] = []
        var service = client()
        service.profile = { _, _ in try await gate.pause() }
        service.save = { saved.append(($0, $1, $2)) }
        let disk = defaults()
        let store = ProfileAvatarStore(defaults: disk, client: service)
        store.activate(userID: "a")
        let refresh = Task { await store.refresh(userID: "a", token: "test") }
        await gate.waitUntilStarted()
        let upload = try #require(store.beginUpload(for: "a"))
        #expect(store.beginUpload(for: "a") == nil) // Repeated selection cannot overlap.
        try await store.uploadJPEG(Data([1]), operation: upload, token: "a-token")
        store.finishUpload(upload)
        gate.finish(profile("a", nil))
        await refresh.value
        #expect(saved.count == 1 && saved.first?.0 == "a" && saved.first?.2 == "a-token")
        #expect(store.url(for: "a")?.absoluteString == photo("a"))
        let reopened = ProfileAvatarStore(defaults: disk, client: client())
        reopened.activate(userID: "a")
        #expect(reopened.url(for: "a")?.absoluteString == photo("a"))
    }

    @Test func failedUploadKeepsTheExistingPhotoAndCanBeRetried() async throws {
        let disk = defaults()
        disk.set(["a": photo("a")], forKey: ProfileAvatarStore.cacheKey)
        var service = client()
        service.upload = { _, _, _ in throw URLError(.notConnectedToInternet) }
        let store = ProfileAvatarStore(defaults: disk, client: service)
        store.activate(userID: "a")
        let operation = try #require(store.beginUpload(for: "a"))
        do {
            try await store.uploadJPEG(Data([1]), operation: operation, token: "test")
            Issue.record("Expected upload failure")
        } catch {
            store.showUploadError("Try again", for: operation)
        }
        store.finishUpload(operation)
        #expect(store.url(for: "a")?.absoluteString == photo("a"))
        #expect(store.uploadError == "Try again" && !store.isUploading)
        #expect(store.beginUpload(for: "a") != nil && store.uploadError == nil)
    }
}
