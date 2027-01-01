import SwiftUI

extension Color {
    /// Sparky's own green, lighter in dark mode.
    static let sparky = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.38, green: 0.76, blue: 0.60, alpha: 1)
                : UIColor(red: 0.12, green: 0.43, blue: 0.34, alpha: 1)
        })
}
