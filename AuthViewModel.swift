import Foundation
import SwiftUI
import Combine

@MainActor
final class AuthViewModel: ObservableObject {
    @Published var session: SupabaseAuthSession? {
        didSet { profileAvatars.activate(userID: session?.user.id) }
    }
    let profileAvatars = ProfileAvatarStore()
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?
    @Published var awaitingEmailConfirmation: Bool = false

    /// Email/username stashed during sign-up so OTP verification can finish the flow.
    private(set) var pendingEmail: String = ""
    private(set) var pendingPassword: String = ""
    private(set) var pendingUsername: String = ""

    private let sessionKey = "supabase_auth_session"
    /// Prevents concurrent refresh attempts (e.g. multiple 401s at once)
    private var activeRefreshTask: Task<String?, Never>?

    var isAuthenticated: Bool {
        session != nil
    }

    var userID: String? {
        session?.user.id
    }

    var userEmail: String {
        session?.user.email ?? ""
    }

    var accessToken: String? {
        session?.accessToken
    }

    init() {
        loadPersistedSession()
        if let session {
            AppAnalytics.identify(userID: session.user.id, email: session.user.email,
                                  username: LocalUserData.profileName(for: session.user.id))
        } else {
            AppAnalytics.restoreSignedOutSession()
        }
        installTokenRefreshProvider()
        Task {
            await refreshSessionIfNeeded()
            await restoreAnalyticsUsernameIfNeeded()
        }
    }

    /// Installs a closure on SupabaseService that auto-refreshes the token on 401 responses.
    private func installTokenRefreshProvider() {
        SupabaseService.shared.tokenRefreshProvider = { [weak self] in
            guard let self else { return nil }
            return await self.performTokenRefresh()
        }
    }

    /// Refreshes the session and returns the new access token, or nil on failure.
    /// Called both proactively (scenePhase) and reactively (401 retry from SupabaseService).
    /// Serialized: if multiple 401s arrive simultaneously, only one refresh runs.
    func performTokenRefresh() async -> String? {
        // If a refresh is already in flight, await it instead of starting another
        if let existing = activeRefreshTask {
            return await existing.value
        }

        let task = Task<String?, Never> {
            guard let currentSession = session,
                  let refreshToken = currentSession.refreshToken,
                  !refreshToken.isEmpty else { return nil }

            do {
                let refreshed = try await SupabaseService.shared.refreshSession(refreshToken: refreshToken)
                session = refreshed
                persistSession(refreshed)
                return refreshed.accessToken
            } catch {
                let message = error.localizedDescription.lowercased()
                // `already_used` historically signalled a race between two
                // concurrent refreshes, but `activeRefreshTask` serialises
                // refreshes so a genuine race can't happen anymore. Hitting
                // this branch means the persisted refresh token is dead —
                // typically because a prior `persistSession` write was
                // silently dropped (e.g., CFPreferences in direct mode from
                // a 4 MB+ blob overflow). Sign the user out so they can
                // re-auth and get a fresh refresh token, instead of looping
                // forever on the dead one.
                let isAlreadyUsed = message.contains("already used")
                    || message.contains("already_used")
                let isAuthRejection = isAlreadyUsed
                    || message.contains("not found") || message.contains("not_found")
                    || message.contains("revoked")
                    || message.contains("token expired") || message.contains("token_expired")
                    || message.contains("unauthorized")
                if isAuthRejection {
                    print("[Auth] Token refresh rejected — signing out: \(error.localizedDescription)")
                    AppAnalytics.reset()
                    session = nil
                    UserDefaults.standard.removeObject(forKey: sessionKey)
                } else {
                    print("[Auth] Token refresh failed (transient) — keeping session: \(error.localizedDescription)")
                }
                return nil
            }
        }
        activeRefreshTask = task
        let result = await task.value
        activeRefreshTask = nil
        return result
    }

    func signUp(email: String, password: String, username: String) async {
        isLoading = true
        errorMessage = nil
        do {
            let authSession = try await SupabaseService.shared.signUp(email: email, password: password)
            try await finishSignIn(authSession, username: username,
                                   event: .signUpCompleted, properties: ["sign_up_method": "email"])
        } catch let error as SupabaseServiceError {
            switch error {
            case .emailConfirmationRequired:
                // User was created and confirmation email was sent — go to OTP screen
                pendingEmail = email
                pendingPassword = password
                pendingUsername = username
                awaitingEmailConfirmation = true
            case .userAlreadyExists:
                errorMessage = "An account with this email already exists. Please sign in instead."
            case .rateLimited:
                // 429 — email rate limited. Account may or may not have been created.
                errorMessage = "Email rate limited. Wait a minute, then try signing in. If that fails, try signing up again."
            default:
                errorMessage = error.errorDescription ?? error.localizedDescription
            }
        } catch {
            errorMessage = userFriendlyAuthMessage(for: error, isSignUp: true)
        }
        isLoading = false
    }

    func verifyOTP(code: String) async {
        isLoading = true
        errorMessage = nil
        do {
            let authSession = try await SupabaseService.shared.verifyOTP(email: pendingEmail, token: code)
            try await finishSignIn(authSession, username: pendingUsername,
                                   event: .signUpCompleted, properties: ["sign_up_method": "email"])
            awaitingEmailConfirmation = false
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    func resendConfirmationEmail() async {
        isLoading = true
        errorMessage = nil
        do {
            try await SupabaseService.shared.resendConfirmationEmail(email: pendingEmail)
            errorMessage = nil
        } catch {
            // Even if resend fails (rate limit), don't leave the OTP screen
            let msg = error.localizedDescription.lowercased()
            if msg.contains("rate limit") {
                errorMessage = "Please wait a minute before requesting another code."
            } else {
                errorMessage = error.localizedDescription
            }
        }
        isLoading = false
    }

    func cancelEmailConfirmation() {
        awaitingEmailConfirmation = false
        pendingEmail = ""
        pendingPassword = ""
        pendingUsername = ""
        errorMessage = nil
    }

    func signIn(email: String, password: String, usernameFallback: String) async {
        isLoading = true
        errorMessage = nil
        do {
            // The field accepts email OR username — no "@" means it's a
            // username, resolved server-side by the signin-with-username
            // edge function (emails never reach the client).
            let identifier = email.trimmingCharacters(in: .whitespacesAndNewlines)
            let authSession: SupabaseAuthSession
            if identifier.contains("@") {
                authSession = try await SupabaseService.shared.signIn(email: identifier, password: password)
            } else {
                authSession = try await SupabaseService.shared.signInWithUsername(username: identifier, password: password)
            }
            try await finishSignIn(authSession, username: usernameFallback, event: .loginCompleted,
                                   properties: ["login_method": identifier.contains("@") ? "email" : "username"])
        } catch {
            errorMessage = userFriendlyAuthMessage(for: error, isSignUp: false)
        }
        isLoading = false
    }

    func refreshSessionIfNeeded() async {
        guard let currentSession = session,
              let refreshToken = currentSession.refreshToken,
              !refreshToken.isEmpty else { return }

        // Check if the JWT is expired or about to expire (within 5 minutes)
        if let expiration = jwtExpiration(from: currentSession.accessToken),
           expiration > Date().addingTimeInterval(300) {
            return // Token is still valid for more than 5 minutes
        }

        // Route through performTokenRefresh so we share the activeRefreshTask
        // serialization. Without this, multiple concurrent callers (init +
        // scenePhase + .task on launch + 9 polling tasks) could each fire
        // their own refreshSession with the same refresh token. Supabase
        // rotates the refresh token on success, so the losers get back
        // "Invalid Refresh Token: Already Used" which previously matched the
        // "invalid" substring heuristic and signed the user out by mistake.
        _ = await performTokenRefresh()
    }

    private func jwtExpiration(from token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var base64 = String(parts[1])
        // Pad to multiple of 4
        while base64.count % 4 != 0 {
            base64.append("=")
        }
        guard let data = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = json["exp"] as? TimeInterval else {
            return nil
        }
        return Date(timeIntervalSince1970: exp)
    }

    func signOut() async {
        if let token = accessToken {
            // Drop this device's push token first — the request needs the
            // session that signOut is about to revoke.
            await PushRegistrar.shared.forget(accessToken: token)
            await SupabaseService.shared.signOut(accessToken: token)
        }
        AppAnalytics.track(.logoutCompleted)
        AppAnalytics.reset()
        session = nil
        UserDefaults.standard.removeObject(forKey: sessionKey)
        LocalUserData.wipe(keepingKey: sessionKey)
    }

    /// Permanently deletes the user's account and all associated server data,
    /// then clears the local session. Required for Apple App Review 5.1.1(v).
    /// Returns true on success, false (with `error` set) on failure.
    @discardableResult
    func deleteAccount() async -> Bool {
        guard let token = accessToken else {
            errorMessage = "Not signed in"
            return false
        }
        do {
            try await SupabaseService.shared.deleteCurrentUser(accessToken: token)
            AppAnalytics.track(.accountDeleted)
            AppAnalytics.reset()
            session = nil
            UserDefaults.standard.removeObject(forKey: sessionKey)
            LocalUserData.wipe(keepingKey: sessionKey)
            return true
        } catch {
            errorMessage = "Couldn't delete account: \(error.localizedDescription)"
            return false
        }
    }

    private func finishSignIn(_ authSession: SupabaseAuthSession, username: String,
                              event: AppAnalytics.Event, properties: [String: Any]) async throws {
        let id = authSession.user.id
        persistSession(authSession)
        AppAnalytics.identify(userID: id, email: authSession.user.email, username: LocalUserData.profileName(for: id))
        session = authSession
        defer {
            if userID == id { AppAnalytics.track(event, properties) }
        }

        let name = try await ensureProfile(username: username, session: authSession)
        if userID == id { AppAnalytics.setUsername(name, for: id) }
    }

    private func restoreAnalyticsUsernameIfNeeded() async {
        guard let userID, let accessToken, LocalUserData.profileName(for: userID) == nil,
              let profile = try? await SupabaseService.shared.fetchProfiles(userIDs: [userID], accessToken: accessToken).first,
              profile.id == userID else { return }
        AppAnalytics.setUsername(profile.username, for: userID)
    }

    private func ensureProfile(username: String, session: SupabaseAuthSession) async throws -> String {
        let userID = session.user.id
        let accessToken = session.accessToken

        // Keep the registered username unless the caller explicitly provided a new one.
        let existing = try await SupabaseService.shared.fetchProfiles(userIDs: [userID], accessToken: accessToken)
        if username.isEmpty, let profile = existing.first, !profile.username.isEmpty, profile.username != "Player" {
            return profile.username
        }

        let finalName = username.isEmpty ? (session.user.email?.components(separatedBy: "@").first ?? "Player") : username
        try await SupabaseService.shared.upsertProfile(userID: userID, username: finalName, accessToken: accessToken)
        return finalName
    }

    private func persistSession(_ session: SupabaseAuthSession) {
        LocalUserData.claim(for: session.user.id, keepingKey: sessionKey)
        guard let encoded = try? JSONEncoder().encode(session) else {
            print("[Auth] persistSession: encoding failed")
            return
        }
        let defaults = UserDefaults.standard
        defaults.set(encoded, forKey: sessionKey)
        // CFPreferences can silently drop writes when the defaults domain
        // is over its size budget (the 4 MB blob overflow that originally
        // caused this whole class of bug). Verify the round-trip so the
        // failure surfaces immediately instead of stranding the user on a
        // dead refresh token after the next launch.
        if defaults.data(forKey: sessionKey) != encoded {
            print("[Auth] persistSession: UserDefaults write was dropped — session NOT persisted")
        }
    }

    private func loadPersistedSession() {
        guard let data = UserDefaults.standard.data(forKey: sessionKey),
              let decoded = try? JSONDecoder().decode(SupabaseAuthSession.self, from: data) else {
            return
        }
        session = decoded
    }

    private func userFriendlyAuthMessage(for error: Error, isSignUp: Bool) -> String {
        let message = error.localizedDescription
        let normalized = message.lowercased()
        if normalized.contains("rate limit") || normalized.contains("over_email_send") {
            return "Too many requests. Please wait a minute and try again."
        }
        if normalized.contains("invalid login credentials") {
            return isSignUp ? "An account with this email may already exist. Try signing in." : "Invalid email or password."
        }
        return message
    }
}


/// Everything the app caches on the device belongs to whoever is signed in:
/// DFS/Pick'em history, Fantasy past results, survivor/Best Ball snapshots,
/// RR buckets. Signing out and into a different account showed the OLD
/// account's Fantasy past results, so the device's data is owned by one user
/// id and wiped whenever a different user signs in (or on sign-out).
enum LocalUserData {
    private static let ownerKey = "local_data_owner_uid"

    /// Device-level keys that aren't anyone's data (one-time migration
    /// flags, settings) — wiping them would just re-run migrations.
    private static func isDeviceLevel(_ key: String) -> Bool {
        let k = key.lowercased()
        return k.hasPrefix("apple") || k.hasPrefix("ns") || k.hasPrefix("com.apple")
            || k.contains("version") || k.contains("migrat") || k.contains("heal")
            || k == "odds_api_key" || k.contains("force_update") || k.contains("update_check")
    }

    @MainActor static func profileName(for uid: String) -> String? {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: ownerKey) == uid,
              let name = defaults.string(forKey: "profile_name")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name != "Player" else { return nil }
        return name
    }

    @MainActor static func claim(for uid: String, keepingKey: String) {
        let defaults = UserDefaults.standard
        let owner = defaults.string(forKey: ownerKey)
        if let owner, owner != uid {
            print("[LocalUserData] account switch \(owner.prefix(8)) → \(uid.prefix(8)) — wiping device caches")
            wipe(keepingKey: keepingKey)
        }
        defaults.set(uid, forKey: ownerKey)
    }

    @MainActor static func wipe(keepingKey: String) {
        let defaults = UserDefaults.standard
        if let domain = Bundle.main.bundleIdentifier {
            for key in Array(defaults.persistentDomain(forName: domain)?.keys ?? [String: Any]().keys)
            where key != keepingKey && !isDeviceLevel(key) {
                defaults.removeObject(forKey: key)
            }
        }
        // FileBlob store (history blobs, fantasy caches, bot snapshots).
        let fm = FileManager.default
        if let base = try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
            let dir = base.appendingPathComponent("DuelFantasy", isDirectory: true)
            for file in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                try? fm.removeItem(at: file)
            }
        }
    }
}
