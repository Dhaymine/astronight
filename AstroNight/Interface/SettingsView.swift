import SwiftUI

struct SettingsView: View {
    @AppStorage("redNightMode") private var redNight = false
    @EnvironmentObject private var store: CaptureStore

    private let currentPhase = 3
    private let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"
    private let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"

    private let phases: [(Int, String)] = [
        (1, "Project foundation"),
        (2, "Camera engine"),
        (3, "Image capture and formats"),
        (4, "Night photography"),
        (5, "Astrophotography"),
        (6, "Individual image editor"),
        (7, "Non-destructive editing"),
        (8, "Motion tracking"),
        (9, "Gallery and sessions"),
        (10, "Finalization")
    ]

    private func status(for phase: Int) -> String {
        if phase < currentPhase { return "Built" }
        if phase == currentPhase { return "This build" }
        return "Planned"
    }

    private func statusColor(for phase: Int) -> Color {
        if phase < currentPhase { return Color(red: 0.35, green: 0.85, blue: 0.6) }
        if phase == currentPhase { return Theme.violet }
        return Theme.dim
    }

    var body: some View {
        ScreenContainer(title: "Settings", subtitle: "Appearance, permissions and device") {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel("APPEARANCE")
                Toggle(isOn: $redNight) {
                    Text("Red night mode").foregroundColor(.white)
                }
                .tint(Theme.blue)
                Text("Tints the whole interface red so your eyes stay adapted to the dark. It affects everything inside AstroNight.")
                    .font(.footnote)
                    .foregroundColor(Theme.dim)
            }
            .card()

            VStack(alignment: .leading, spacing: 14) {
                SectionLabel("PERMISSIONS")
                PermissionsSection()
            }
            .card()

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel("STORAGE")
                InfoRow("Captures", "\(store.records.count)")
                InfoRow("Space used", SizeEstimator.text(Double(store.totalBytes)))
                Text("Originals are kept inside AstroNight and also appear in the Files app under On My iPhone, AstroNight, Captures.")
                    .font(.footnote)
                    .foregroundColor(Theme.dim)
            }
            .card()

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel("THIS DEVICE")
                InfoRow("Model", DeviceInfo.friendlyModel)
                InfoRow("iOS", DeviceInfo.systemVersion)
                InfoRow("Gyroscope", DeviceInfo.hasGyroscope ? "Available" : "Not available")
                InfoRow("Accelerometer", DeviceInfo.hasAccelerometer ? "Available" : "Not available")
                InfoRow("Magnetometer", DeviceInfo.hasMagnetometer ? "Available" : "Not available")
                InfoRow("Device motion", DeviceInfo.hasDeviceMotion ? "Available" : "Not available")
                Text("Camera ranges and supported formats are shown in Camera, then Show controls, then Info.")
                    .font(.footnote)
                    .foregroundColor(Theme.dim)
            }
            .card()

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("PRIVACY")
                Text("All processing happens on your device. AstroNight does not upload your photos and has no network features.")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.9))
            }
            .card()

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel("DEVELOPMENT ROADMAP")
                ForEach(phases, id: \.0) { item in
                    HStack {
                        Text("\(item.0)")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(Theme.blue)
                            .frame(width: 22, alignment: .leading)
                        Text(item.1).foregroundColor(.white)
                        Spacer()
                        Text(status(for: item.0))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(statusColor(for: item.0))
                    }
                    .font(.subheadline)
                }
            }
            .card()

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("ABOUT")
                InfoRow("AstroNight", "v\(version) (\(build))")
                Text("Capture the Night. Reveal the Universe.")
                    .font(.footnote)
                    .foregroundColor(Theme.dim)
            }
            .card()
        }
    }
}
