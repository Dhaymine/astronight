import AVFoundation
import Photos
import SwiftUI

enum PermissionState {
    case notDetermined, granted, limited, denied, restricted

    var label: String {
        switch self {
        case .notDetermined: return "Not asked yet"
        case .granted: return "Allowed"
        case .limited: return "Limited"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        }
    }

    var color: Color {
        switch self {
        case .granted: return Color(red: 0.35, green: 0.85, blue: 0.6)
        case .limited: return Color(red: 0.95, green: 0.8, blue: 0.35)
        case .notDetermined: return Theme.blue
        case .denied, .restricted: return Color(red: 1.0, green: 0.45, blue: 0.5)
        }
    }
}

/// Tracks the real system authorization state for the camera and photo library.
final class PermissionManager: ObservableObject {
    @Published private(set) var camera: PermissionState = .notDetermined
    @Published private(set) var photos: PermissionState = .notDetermined

    init() {
        refresh()
    }

    /// Call on the main thread.
    func refresh() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: camera = .granted
        case .denied: camera = .denied
        case .restricted: camera = .restricted
        case .notDetermined: camera = .notDetermined
        @unknown default: camera = .notDetermined
        }

        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized: photos = .granted
        case .limited: photos = .limited
        case .denied: photos = .denied
        case .restricted: photos = .restricted
        case .notDetermined: photos = .notDetermined
        @unknown default: photos = .notDetermined
        }
    }

    func requestCamera() {
        Task {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            await MainActor.run { self.refresh() }
        }
    }

    func requestPhotos() {
        Task {
            _ = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            await MainActor.run { self.refresh() }
        }
    }

    @MainActor
    static func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}
