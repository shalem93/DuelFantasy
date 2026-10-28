import Foundation
import SwiftUI
import UIKit
import UserNotifications

/// APNs registration + notification taps. Registration happens once the
/// user is signed in (ContentView's auth wiring calls `sync`); the token is
/// stored in `device_tokens` so the `send-invite-push` edge function can
/// reach this device. A tapped notification carrying a `url` opens it
/// through DeepLinkRouter exactly like a link from Messages would.
@MainActor
final class PushRegistrar {
    static let shared = PushRegistrar()

    private(set) var deviceToken: String?
    private var uploadedFor: (userID: String, token: String)?
    private var userID: String?
    private var accessToken: String?

    /// Debug builds get sandbox tokens; TestFlight / App Store get
    /// production. The edge function retries the other host on
    /// BadDeviceToken anyway, so this only needs to be a good first guess.
    private var environment: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }

    /// Called whenever auth lands or changes. Requests permission (first
    /// time only — iOS caches the answer), registers with APNs, and uploads
    /// the token once both it and the user are known.
    func sync(userID: String?, accessToken: String?) {
        self.userID = userID
        self.accessToken = accessToken
        guard userID != nil, accessToken != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            guard granted else { return }
            Task { @MainActor in
                UIApplication.shared.registerForRemoteNotifications()
            }
        }
        Task { await uploadIfReady() }
    }

    func didRegister(deviceToken data: Data) {
        deviceToken = data.map { String(format: "%02x", $0) }.joined()
        Task { await uploadIfReady() }
    }

    private func uploadIfReady() async {
        guard let token = deviceToken, let userID, let accessToken else { return }
        if let done = uploadedFor, done.userID == userID, done.token == token { return }
        do {
            try await SupabaseService.shared.upsertDeviceToken(
                userID: userID, token: token, environment: environment, accessToken: accessToken
            )
            uploadedFor = (userID, token)
            print("[Push] device token registered for \(userID.prefix(8))…")
        } catch {
            print("[Push] token upload failed: \(error.localizedDescription)")
        }
    }

    /// Sign-out: stop pushing to this device for the old account.
    func forget(accessToken: String?) {
        guard let token = deviceToken, let accessToken else { return }
        uploadedFor = nil
        Task { try? await SupabaseService.shared.deleteDeviceToken(token: token, accessToken: accessToken) }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in PushRegistrar.shared.didRegister(deviceToken: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("[Push] APNs registration failed: \(error.localizedDescription)")
    }

    /// Show the banner even while the app is in the foreground.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // A foreground push must refresh the open session as well as show iOS's banner.
        await MainActor.run { NotificationCenter.default.post(name: .socialInboxChanged, object: nil) }
        return [.banner, .sound, .badge]
    }

    /// Tap → deep link (e.g. duelfantasy://contest?id=cfb-20260925-2000).
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        await MainActor.run { NotificationCenter.default.post(name: .socialInboxChanged, object: nil) }
        let info = response.notification.request.content.userInfo
        guard let raw = info["url"] as? String, let url = URL(string: raw) else { return }
        await MainActor.run { DeepLinkRouter.shared.handle(url) }
    }
}
