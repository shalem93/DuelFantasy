//
//  GameOnApp.swift
//  GameOn
//
//  Created by Samuel Halem on 3/3/26.
//

import SwiftUI
import CoreData

@main
struct GameOnApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    let persistenceController = PersistenceController.shared
    @StateObject private var auth = AuthViewModel()
    @Environment(\.scenePhase) private var scenePhase
    /// Profile → Preferences → Appearance. System follows the device settings.
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system

    init() {
        // Drop any oversized legacy blobs out of UserDefaults BEFORE anything
        // reads/writes it. The CFPreferences domain has a 4MB ceiling; once
        // exceeded, writes fail silently and reads corrupt (`decode: bad range`),
        // which destabilized the RR total. Caches regenerate; settings are tiny.
        FileBlobStore.sweepOversizedDefaults()
        AppAppearance.migrateLegacyPreference()
        // MetricKit crash reporting: receives the previous run's crash/hang
        // diagnostics at launch and uploads them to the `crash_reports` table.
        CrashReporter.shared.start()
        HangWatchdog.shared.start()
        // Mixpanel: logins, app opens and key actions (release builds only).
        AppAnalytics.start()
        // Retry ESPN requests on site.web.api when site.api refuses them.
        URLProtocol.registerClass(ESPNFallbackURLProtocol.self)
        // Tab badges (Chat unread, DFS invites) in brand purple, not red.
        UITabBarItem.appearance().badgeColor = UIColor(red: 0.48, green: 0.23, blue: 0.93, alpha: 1)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if auth.isAuthenticated {
                    ContentView()
                        .preferredColorScheme(appearance.colorScheme)
                } else {
                    // Sign-in is drawn in fixed light colors.
                    AuthView()
                        .preferredColorScheme(.light)
                }
            }
            .environmentObject(auth)
            .environment(\.managedObjectContext, persistenceController.container.viewContext)
            .onOpenURL { url in DeepLinkRouter.shared.handle(url) }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    Task { await auth.refreshSessionIfNeeded() }
                    AppAnalytics.track(.appOpened, ["is_signed_in": auth.isAuthenticated])
                }
            }
        }
    }
}
