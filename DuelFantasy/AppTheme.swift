import SwiftUI
import UIKit

/// Dark mode. Screens were drawn for light mode only, with white cards and
/// pale page tints written as literal colors; these resolve per appearance
/// and are exactly the old colors in light mode.
extension Color {
    init(light: Color, dark: Color) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
    }

    /// Card and row surface: white in light mode, the grouped-card gray in dark.
    static let card = Color(uiColor: .secondarySystemGroupedBackground)

    /// A pale page tint in light mode; in dark mode the same hue just above
    /// black, so the page gradients stay gradients behind light text.
    static func wash(red: Double, green: Double, blue: Double) -> Color {
        func dark(_ c: Double) -> Double { 0.02 + max(0, c - 0.9) * 0.5 }
        return Color(light: Color(red: red, green: green, blue: blue),
                     dark: Color(red: dark(red), green: dark(green), blue: dark(blue)))
    }
}
