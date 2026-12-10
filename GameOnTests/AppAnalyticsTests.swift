import Testing
@testable import DuelFantasy

@MainActor
struct AppAnalyticsTests {
    @Test func signedInEventsCarryThePublicUsernameAndKeepEventProperties() {
        var identity = AppAnalytics.Identity()
        identity.identify(userID: "user-1", username: "  Sample.Handle  ")
        let payload = identity.eventProperties(["tab": "fantasy", "username": "spoofed"])
        #expect(payload["username"] as? String == "Sample.Handle")
        #expect(payload["tab"] as? String == "fantasy")
    }

    @Test func lateProfileFromAnotherAccountCannotLabelEvents() {
        var identity = AppAnalytics.Identity()
        identity.identify(userID: "user-1", username: "First")
        identity.identify(userID: "user-2", username: nil)
        let acceptedOldName = identity.setUsername("First", for: "user-1")
        #expect(!acceptedOldName)
        #expect(identity.eventProperties([:])["username"] == nil)
        let acceptedNewName = identity.setUsername("Second", for: "user-2")
        #expect(acceptedNewName)
        #expect(identity.eventProperties([:])["username"] as? String == "Second")
    }

    @Test func anonymousAndPlaceholderProfilesDoNotSendAUsername() {
        var identity = AppAnalytics.Identity()
        #expect(identity.eventProperties(["username": "spoofed"])["username"] == nil)
        identity.identify(userID: "user-1", username: "Player")
        #expect(identity.eventProperties([:])["username"] == nil)
        let acceptedBlankName = identity.setUsername(" ", for: "user-1")
        #expect(!acceptedBlankName)
    }
}
