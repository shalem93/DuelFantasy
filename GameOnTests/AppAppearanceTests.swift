import Foundation
import SwiftUI
import Testing
@testable import DuelFantasy

struct AppAppearanceTests {
    private func withDefaults(_ check: (UserDefaults) -> Void) {
        let name = "appearance-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        check(defaults)
    }

    @Test func newInstallFollowsSystemWithoutTreatingMissingLegacyValueAsLight() {
        withDefaults { defaults in
            AppAppearance.migrateLegacyPreference(in: defaults)
            #expect(defaults.object(forKey: AppAppearance.storageKey) == nil)
            #expect(AppAppearance.system.colorScheme == nil)
        }
    }

    @Test func upgradingPreservesBothExplicitLegacyChoices() {
        for wasDark in [false, true] {
            withDefaults { defaults in
                defaults.set(wasDark, forKey: "dark_mode")
                AppAppearance.migrateLegacyPreference(in: defaults)
                let saved = defaults.string(forKey: AppAppearance.storageKey).flatMap(AppAppearance.init(rawValue:))
                #expect(saved == (wasDark ? .dark : .light))
                #expect(saved?.colorScheme == (wasDark ? .dark : .light))
            }
        }
    }

    @Test func relaunchNeverOverwritesAnyNewChoiceWithTheLegacySwitch() {
        for choice in AppAppearance.allCases {
            withDefaults { defaults in
                defaults.set(choice.rawValue, forKey: AppAppearance.storageKey)
                defaults.set(choice != .dark, forKey: "dark_mode")
                AppAppearance.migrateLegacyPreference(in: defaults)
                AppAppearance.migrateLegacyPreference(in: defaults)
                #expect(defaults.string(forKey: AppAppearance.storageKey) == choice.rawValue)
            }
        }
    }
}
