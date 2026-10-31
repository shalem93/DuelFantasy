import SwiftUI

nonisolated enum AppAppearance: String, CaseIterable {
    case system, light, dark

    static let storageKey = "app_appearance"

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    /// Preserve a stored choice from the old switch without opting new installs
    /// out of the device's appearance. A new selection always takes precedence.
    static func migrateLegacyPreference(in defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: storageKey) == nil,
              let wasDark = defaults.object(forKey: "dark_mode") as? Bool else { return }
        defaults.set((wasDark ? Self.dark : Self.light).rawValue, forKey: storageKey)
    }
}

struct AppAppearancePicker: View {
    @Binding var selection: AppAppearance

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Appearance").font(.subheadline.weight(.medium))
            DuelSegmentedControl(options: AppAppearance.allCases, selection: $selection) { $0.title }
            Text("System follows your device settings.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Appearance")
    }
}
