import Foundation
import Observation

/// Device caches and in-flight photo work always belong to one auth session.
/// Never adopt the old device-wide URL: its owner cannot be established.
@MainActor @Observable
final class ProfileAvatarStore {
    struct Client {
        var profile: (String, String) async throws -> DFSProfileRecord?
        var upload: (String, Data, String) async throws -> String
        var save: (String, String, String) async throws -> Void

        static let live = Client(
            profile: { userID, token in
                try await SupabaseService.shared.fetchProfiles(userIDs: [userID], accessToken: token).first
            },
            upload: { userID, data, token in
                try await SupabaseService.shared.uploadAvatar(userID: userID, jpegData: data, accessToken: token)
            },
            save: { userID, url, token in
                try await SupabaseService.shared.updateProfileAvatarURL(userID: userID, avatarURL: url, accessToken: token)
            }
        )
    }

    struct Upload: Equatable {
        let userID: String
        fileprivate let session: UUID
        fileprivate let id: UUID
    }

    static let cacheKey = "profile_avatar_urls_by_user"
    private let defaults: UserDefaults
    private let client: Client
    private var urls: [String: String]
    private var userID: String?
    private var session = UUID()
    private var loadID: UUID?
    private var revision = 0
    private var upload: Upload?
    private(set) var uploadError: String?
    var isUploading: Bool { upload != nil }

    init(defaults: UserDefaults = .standard, client: Client = .live) {
        self.defaults = defaults
        self.client = client
        urls = defaults.dictionary(forKey: Self.cacheKey) as? [String: String] ?? [:]
        defaults.removeObject(forKey: "profile_avatar_url")
    }

    /// Called by AuthViewModel itself, including logout and expired sessions.
    /// A → B → A creates a new session too, invalidating A's original work.
    func activate(userID: String?) {
        let next = Self.owner(userID)
        guard self.userID != next else { return }
        self.userID = next
        session = UUID()
        loadID = nil
        upload = nil
        uploadError = nil
        urls = defaults.dictionary(forKey: Self.cacheKey) as? [String: String] ?? [:]
    }

    func url(for requestedUserID: String?) -> URL? {
        guard let owner = Self.owner(requestedUserID), owner == userID else { return nil }
        return Self.validURL(urls[owner], owner: owner)
    }

    func refresh(userID: String, token: String) async {
        guard let owner = Self.owner(userID), owner == self.userID, !token.isEmpty else { return }
        let capturedSession = session
        let capturedRevision = revision
        let request = UUID()
        loadID = request
        do {
            let profile = try await client.profile(userID, token)
            guard !Task.isCancelled, session == capturedSession, self.userID == owner,
                  loadID == request, revision == capturedRevision, upload == nil,
                  profile == nil || Self.owner(profile?.id) == owner else { return }
            // A successful read with no avatar is authoritative: clear this
            // account's old image, including a photo removed on another device.
            setURL(Self.validURL(profile?.avatarUrl, owner: owner), owner: owner)
        } catch {
            // A failed read may keep this user's own cached photo, never another's.
        }
    }

    func beginUpload(for requestedUserID: String?) -> Upload? {
        guard let owner = Self.owner(requestedUserID), owner == userID, upload == nil else { return nil }
        let operation = Upload(userID: owner, session: session, id: UUID())
        upload = operation
        uploadError = nil
        revision &+= 1
        return operation
    }

    func isCurrent(_ operation: Upload) -> Bool {
        operation == upload && operation.session == session && operation.userID == userID
    }

    func finishUpload(_ operation: Upload) {
        guard isCurrent(operation) else { return }
        upload = nil
    }

    func showUploadError(_ message: String, for operation: Upload) {
        guard isCurrent(operation) else { return }
        uploadError = message
    }

    func clearUploadError() { uploadError = nil }

    func uploadJPEG(_ data: Data, operation: Upload, token: String) async throws {
        guard isCurrent(operation), !Task.isCancelled, !token.isEmpty else { return }
        let rawURL = try await client.upload(operation.userID, data, token)
        guard isCurrent(operation), !Task.isCancelled else { return }
        guard let url = Self.validURL(rawURL, owner: operation.userID) else { throw URLError(.badServerResponse) }
        try await client.save(operation.userID, url.absoluteString, token)
        guard isCurrent(operation), !Task.isCancelled else { return }
        revision &+= 1
        setURL(url, owner: operation.userID)
    }

    private func setURL(_ url: URL?, owner: String) {
        urls[owner] = url?.absoluteString
        defaults.set(urls, forKey: Self.cacheKey)
    }

    private static func owner(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value.lowercased()
    }

    private static func validURL(_ raw: String?, owner: String) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else { return nil }
        // Our upload path embeds the owner. Also reject already-contaminated
        // cache/server URLs that point at a different user's storage folder.
        let prefix = "/storage/v1/object/public/avatars/"
        if url.host == SupabaseConfig.url.host, url.path.hasPrefix(prefix) {
            let folder = url.path.dropFirst(prefix.count).split(separator: "/").first.map(String.init)
            guard folder?.lowercased() == owner else { return nil }
        }
        return url
    }
}
