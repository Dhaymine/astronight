import SwiftUI
import UIKit

enum Theme {
    static let black = Color(red: 0.008, green: 0.010, blue: 0.030)
    static let navy = Color(red: 0.050, green: 0.070, blue: 0.160)
    static let blue = Color(red: 0.36, green: 0.56, blue: 1.0)
    static let violet = Color(red: 0.60, green: 0.42, blue: 0.96)
    static let dim = Color(red: 0.62, green: 0.68, blue: 0.82)

    static var accent: LinearGradient {
        LinearGradient(colors: [blue, violet], startPoint: .leading, endPoint: .trailing)
    }
}

enum Appearance {
    @MainActor
    static func configure() {
        let tab = UITabBarAppearance()
        tab.configureWithOpaqueBackground()
        tab.backgroundColor = UIColor(red: 0.02, green: 0.03, blue: 0.08, alpha: 1)
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab
    }
}

private struct Star {
    let x, y, r, phase: Double
}

/// Soft nebula glow plus slowly twinkling stars. Static when Reduce Motion is on.
struct StarBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stars: [Star] = (0..<70).map { _ in
        Star(x: .random(in: 0...1), y: .random(in: 0...1),
             r: .random(in: 0.5...1.4), phase: .random(in: 0...6.28))
    }

    var body: some View {
        ZStack {
            RadialGradient(colors: [Theme.violet.opacity(0.22), Color.clear],
                           center: .topTrailing, startRadius: 0, endRadius: 420)
            RadialGradient(colors: [Theme.blue.opacity(0.18), Color.clear],
                           center: .bottomLeading, startRadius: 0, endRadius: 420)
            if reduceMotion {
                starCanvas(time: 0)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 10)) { ctx in
                    starCanvas(time: ctx.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func starCanvas(time: Double) -> some View {
        Canvas { gc, size in
            for s in stars {
                gc.opacity = reduceMotion ? 0.55 : 0.3 + 0.35 * sin(time * 0.7 + s.phase)
                let rect = CGRect(x: s.x * size.width, y: s.y * size.height,
                                  width: s.r * 2, height: s.r * 2)
                gc.fill(Path(ellipseIn: rect), with: .color(.white))
            }
        }
    }
}
