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

    /// Cool, layered surfaces shared by feeds, dialogs and secondary controls.
    static let card = Color(light: .white, dark: Color(red: 0.096, green: 0.098, blue: 0.15))
    static let chip = Color(light: Color(red: 0.943, green: 0.944, blue: 0.971),
                            dark: Color(red: 0.155, green: 0.157, blue: 0.222))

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
