import SwiftUI

struct ContentView: View {
    @AppStorage("redNightMode") private var redNight = false
    @StateObject private var permissions = PermissionManager()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            CameraHomeView()
                .tabItem { Label("Camera", systemImage: "camera.fill") }

            PhaseView(
                title: "Astro",
                subtitle: "Astrophotography engine",
                phase: 5,
                phaseName: "Star detection, alignment and stacking",
                features: [
                    "Star detection and matching across frames",
                    "Alignment with translation and rotation, with quality reporting",
                    "Average and median stacking with outlier rejection",
                    "Milky Way, Star Field, Deep Sky, Star Trails and Night Landscape modes",
                    "Frame inspection and rejection before stacking"
                ]
            )
            .tabItem { Label("Astro", systemImage: "sparkles") }

            PhaseView(
                title: "Gallery",
                subtitle: "Your captured and processed images",
                phase: 9,
                phaseName: "Gallery and editing entry point",
                features: [
                    "Library of captured images and stacked results",
                    "Individual non-destructive editor (Phases 6 and 7)",
                    "Export to JPEG, HEIF, TIFF and PNG, and DNG when a RAW original exists"
                ]
            )
            .tabItem { Label("Gallery", systemImage: "photo.on.rectangle") }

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

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .environmentObject(permissions)
        .tint(Theme.blue)
        .colorMultiply(redNight ? Color(red: 1.0, green: 0.12, blue: 0.08) : Color.white)
        .onChange(of: scenePhase) { phase in
            if phase == .active { permissions.refresh() }
        }
    }
}
