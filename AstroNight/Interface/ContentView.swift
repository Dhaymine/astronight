import SwiftUI

struct ContentView: View {
    @AppStorage("redNightMode") private var redNight = false
    @StateObject private var permissions = PermissionManager()
    @StateObject private var captureStore = CaptureStore()
    @StateObject private var captureSettings = CaptureSettings()
    @StateObject private var nightSettings = NightSettings()
    @StateObject private var astroSettings = AstroSettings()
    @State private var tab = 0
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $tab) {
            CameraView()
                .tabItem { Label("Camera", systemImage: "camera.fill") }
                .tag(0)

            AstroView(buttonTitle: "Open camera in Astro mode") {
                nightSettings.nightMode = false
                astroSettings.isOn = true
                tab = 0
            }
            .tabItem { Label("Astro", systemImage: "sparkles") }
            .tag(1)

            CapturesView()
                .tabItem { Label("Gallery", systemImage: "photo.on.rectangle") }
                .tag(2)

            PhaseView(
                title: "Sessions",
                subtitle: "Organize every night under the stars",
                phase: 9,
                phaseName: "Session management",
                features: [
                    "Sessions holding originals, edits, recipes and stacking frames",
                    "Resume unfinished processing where possible",
                    "Export or delete complete sessions with confirmation"
                ]
            )
            .tabItem { Label("Sessions", systemImage: "tray.full") }
            .tag(3)

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(4)
        }
        .environmentObject(permissions)
        .environmentObject(captureStore)
        .environmentObject(captureSettings)
        .environmentObject(nightSettings)
        .environmentObject(astroSettings)
        .tint(Theme.blue)
        .colorMultiply(redNight ? Color(red: 1.0, green: 0.12, blue: 0.08) : Color.white)
        .onChange(of: scenePhase) { phase in
            if phase == .active { permissions.refresh() }
        }
    }
}
