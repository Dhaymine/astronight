import SwiftUI
import UIKit
import XCTest
@testable import AstroNight

/// The design system promises readable text and visible accents. These checks keep it that way.
final class ThemeContrastTests: XCTestCase {
    private func linear(_ v: CGFloat) -> Double {
        let c = Double(v)
        return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private func luminance(_ color: Color) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// WCAG contrast ratio, 1 (none) to 21 (black on white).
    private func contrast(_ a: Color, _ b: Color) -> Double {
        let la = luminance(a)
        let lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private func assertText(_ foreground: Color, on background: Color, _ name: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        let ratio = contrast(foreground, background)
        XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name): contrast \(ratio) is below 4.5", file: file, line: line)
    }

    func testTextIsReadableOnEverySurface() {
        for (surface, name) in [(Theme.black, "black"), (Theme.surface, "surface"), (Theme.surfaceRaised, "raised")] {
            assertText(.white, on: surface, "white on \(name)")
            assertText(Theme.dim, on: surface, "dim on \(name)")
            assertText(Theme.blueText, on: surface, "blue text on \(name)")
        }
    }

    func testFilledControlsKeepTheirLabelsReadable() {
        assertText(.white, on: Theme.blue, "white on blue fill")
        assertText(.white, on: Theme.violet, "white on violet fill")
        assertText(.white, on: Theme.danger, "white on error banner")
    }

    func testAccentsAreVisibleAgainstTheBackground() {
        XCTAssertGreaterThanOrEqual(contrast(Theme.blue, Theme.black), 3.0)
        XCTAssertGreaterThanOrEqual(contrast(Theme.violet, Theme.black), 3.0)
    }

    func testSurfacesAreDistinguishableFromEachOther() {
        XCTAssertGreaterThan(contrast(Theme.surface, Theme.black), 1.05)
        XCTAssertGreaterThan(contrast(Theme.surfaceRaised, Theme.surface), 1.05)
    }

    func testEverySurfaceIsFullyOpaque() {
        for color in [Theme.black, Theme.surface, Theme.surfaceRaised, Theme.line, Theme.blue, Theme.violet, Theme.danger] {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
            XCTAssertEqual(a, 1.0, accuracy: 0.0001)
        }
    }
}
