import SwiftUI

@main
struct AstroNightApp: App {
    init() {
        Appearance.configure()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
    }
}
