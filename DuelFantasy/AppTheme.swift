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

    /// Unselected buttons, chips and pills on a card. Light: systemGray6, as
    /// before. Dark: systemGray4, because dark systemGray6 is the card's own
    /// color and the Pick'em buttons vanished into it.
    static let chip = Color(uiColor: UIColor { traits in
        (traits.userInterfaceStyle == .dark ? UIColor.systemGray4 : UIColor.systemGray6).resolvedColor(with: traits)
    })

    /// A pale page tint in light mode; in dark mode the same hue just above
    /// black, so the page gradients stay gradients behind light text.
    /// Loading placeholders on a card: a shade darker than chip in light mode,
    /// where systemGray6 on white barely shows.
    static let skeleton = Color(uiColor: UIColor { traits in
        (traits.userInterfaceStyle == .dark ? UIColor.systemGray4 : UIColor.systemGray5).resolvedColor(with: traits)
    })
    static func wash(red: Double, green: Double, blue: Double) -> Color {
        func dark(_ c: Double) -> Double { 0.02 + max(0, c - 0.9) * 0.5 }
        return Color(light: Color(red: red, green: green, blue: blue),
                     dark: Color(red: dark(red), green: dark(green), blue: dark(blue)))
    }
}
