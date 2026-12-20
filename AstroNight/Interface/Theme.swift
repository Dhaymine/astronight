import SwiftUI
import UIKit

/// Design tokens. Every surface is a solid color: no blur, no glass, no gradients.
/// Contrast of the text and accent pairs is checked by ThemeContrastTests.
enum Theme {
    // Surfaces, from the background up
    /// App background and camera chrome.
    static let black = Color(red: 0.008, green: 0.010, blue: 0.030)
    /// Panels and cards.
    static let surface = Color(red: 0.055, green: 0.067, blue: 0.118)
    /// Chips and inactive controls sitting on a surface.
    static let surfaceRaised = Color(red: 0.094, green: 0.110, blue: 0.180)
    /// Subtle outlines and dividers.
    static let line = Color(red: 0.16, green: 0.18, blue: 0.27)

    // Accents
    /// Primary accent: active states and primary actions (filled, with white text).
    static let blue = Color(red: 0.14, green: 0.42, blue: 0.93)
    /// Lighter blue for small text and icons on dark surfaces.
    static let blueText = Color(red: 0.38, green: 0.58, blue: 1.0)
    /// Astro only: Astro mode, Astro screens.
    static let violet = Color(red: 0.50, green: 0.34, blue: 0.90)
    static let success = Color(red: 0.35, green: 0.85, blue: 0.60)
    /// Error and warning banners (white text).
    static let danger = Color(red: 0.55, green: 0.13, blue: 0.20)

    // Text
    /// Secondary text.
    static let dim = Color(red: 0.62, green: 0.64, blue: 0.69)
    /// Disabled text only. Not for anything the person needs to read.
    static let dimmer = Color(red: 0.40, green: 0.42, blue: 0.48)

    /// Kept so older code keeps working. Same as `surface`.
    static let navy = surface
    /// Solid, not a gradient.
    static let accent = blue
}

enum Metrics {
    static let cornerRadius: CGFloat = 12
    /// Smallest comfortable touch target.
    static let touch: CGFloat = 44
}

enum Appearance {
    @MainActor
    static func configure() {
        let tab = UITabBarAppearance()
        tab.configureWithOpaqueBackground()
        tab.backgroundColor = UIColor(Theme.black)
        tab.shadowColor = UIColor(Theme.line)
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab
    }
}
