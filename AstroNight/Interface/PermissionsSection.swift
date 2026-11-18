import SwiftUI

struct PermissionRow: View {
    let title: String
    let reason: String
    let state: PermissionState
    let request: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.headline).foregroundColor(.white)
                Spacer()
                Text(state.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(state.color)
            }
            Text(reason)
                .font(.footnote)
                .foregroundColor(Theme.dim)
            if state == .notDetermined {
                Button("Allow", action: request)
                    .buttonStyle(AccentButtonStyle())
                    .padding(.top, 2)
            } else if state == .denied || state == .restricted {
                Button("Open Settings") { PermissionManager.openSystemSettings() }
                    .buttonStyle(AccentButtonStyle())
                    .padding(.top, 2)
            }
        }
    }
}

struct PermissionsSection: View {
    @EnvironmentObject private var permissions: PermissionManager

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PermissionRow(
                title: "Camera",
                reason: "Needed for the live preview and to take photos. Nothing leaves your device.",
                state: permissions.camera,
                request: { permissions.requestCamera() }
            )
            Divider().background(Theme.blue.opacity(0.2))
            PermissionRow(
                title: "Photo library (add only)",
                reason: "Needed to save finished photos to your library. This permission does not let AstroNight read your other photos.",
                state: permissions.photos,
                request: { permissions.requestPhotos() }
            )
        }
    }
}
