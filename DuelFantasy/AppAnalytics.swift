import Foundation
import Mixpanel

/// Product analytics (Mixpanel): who opens the app and signs in, and what
/// they do once they're in. App Store and TestFlight builds only: debug
/// builds never initialize Mixpanel and print each event instead, so
/// simulator and Xcode runs stay out of the project.
///
/// Event names live in `Event` (snake_case, object then past-tense verb) and
/// are never built at runtime; property values are lowercase strings, numbers
/// or bools, and a property that doesn't apply is left out rather than sent
/// empty.
@MainActor
enum AppAnalytics {
    enum Event: String {
        case appOpened = "app_opened"
        case signUpCompleted = "sign_up_completed"
        case loginCompleted = "login_completed"
        case logoutCompleted = "logout_completed"
        case accountDeleted = "account_deleted"
        case tabViewed = "tab_viewed"
        case dfsLineupSubmitted = "dfs_lineup_submitted"
        case pickemPickMade = "pickem_pick_made"
        case bestBallLeagueCreated = "best_ball_league_created"
        case bestBallLeagueJoined = "best_ball_league_joined"
        case bestBallLeagueViewed = "best_ball_league_viewed"
        case bestBallTeamViewed = "best_ball_team_viewed"
        case chatMessageSent = "chat_message_sent"
    }

    struct Identity {
        private(set) var userID: String?
        private(set) var username: String?

        mutating func identify(userID: String, username: String?) {
            self.userID = userID
            self.username = Self.publicUsername(username)
        }

        mutating func setUsername(_ username: String, for userID: String) -> Bool {
            guard self.userID == userID, let name = Self.publicUsername(username), self.username != name else { return false }
            self.username = name
            return true
        }

        func eventProperties(_ properties: Properties) -> Properties {
            var properties = properties
            properties["username"] = username
            return properties
        }

        private static func publicUsername(_ username: String?) -> String? {
            guard let name = username?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, name != "Player" else { return nil }
            return name
        }
    }

    private static var identity = Identity()
    private static let token = "1eba688118aa5e92fac5e019420374bf"

    #if DEBUG
    private static let isEnabled = false
    #else
    private static let isEnabled = true
    #endif

    /// Once at launch, before anything is tracked.
    static func start() {
        guard isEnabled else { return }
        _ = Mixpanel.initialize(options: MixpanelOptions(token: token))
    }

    /// Ties this phone's events to the account: at sign-in and sign-up, and
    /// on every launch with a saved session. The Supabase user id, never the
    /// email (emails change).
    static func identify(userID: String, email: String?, username: String? = nil) {
        let previousID = identity.userID
        identity.identify(userID: userID, username: username)
        guard isEnabled else { return debugLog("identify \(userID)") }
        let mixpanel = Mixpanel.mainInstance()
        if let previous = previousID ?? mixpanel.userId, previous != userID {
            mixpanel.reset()
        }
        mixpanel.identify(distinctId: userID)
        if let email, !email.isEmpty {
            mixpanel.people.set(property: "$email", to: email)
        }
        if let name = identity.username { updateProfile(name) }
    }

    /// Called when the authenticated account's own profile is available.
    static func setUsername(_ username: String, for userID: String) {
        guard identity.setUsername(username, for: userID), let name = identity.username else { return }
        guard isEnabled else { return debugLog("username \(name)") }
        updateProfile(name)
    }

    private static func updateProfile(_ username: String) {
        Mixpanel.mainInstance().people.set(properties: ["$name": username, "username": username])
    }

    static func restoreSignedOutSession() {
        if isEnabled, Mixpanel.mainInstance().userId != nil { reset() }
    }

    /// On sign-out, so the next account on this phone starts its own history.
    static func reset() {
        identity = Identity()
        guard isEnabled else { return debugLog("reset") }
        Mixpanel.mainInstance().reset()
    }

    /// Values are String, Int, Double or Bool; anything else is dropped.
    static func track(_ event: Event, _ properties: [String: Any] = [:]) {
        let properties = identity.eventProperties(properties.compactMapValues { $0 as? MixpanelType })
        guard isEnabled else {
            let props = properties.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")
            return debugLog("\(event.rawValue) \(props)")
        }
        Mixpanel.mainInstance().track(event: event.rawValue, properties: properties)
    }

    private static func debugLog(_ message: String) {
        #if DEBUG
        NSLog("[Analytics] %@", message)
        #endif
    }
}
