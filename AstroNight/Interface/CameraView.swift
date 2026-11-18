import SwiftUI

struct CameraView: View {
    @StateObject private var camera = CameraManager()
    @StateObject private var stability = StabilityMonitor()
    @EnvironmentObject private var permissions: PermissionManager
    @Environment(\.scenePhase) private var scenePhase
    @State private var showControls = true

    var body: some View {
        ZStack {
            Theme.black.ignoresSafeArea()
            switch permissions.camera {
            case .notDetermined:
                messageView(
                    title: "Camera access",
                    text: "AstroNight needs the camera for the live preview and manual controls. Everything stays on your device.",
                    buttonTitle: "Allow camera",
                    action: { permissions.requestCamera() }
                )
            case .denied, .restricted:
                messageView(
                    title: "Camera access needed",
                    text: "Camera access is turned off. Enable it in Settings to use AstroNight.",
                    buttonTitle: "Open Settings",
                    action: { PermissionManager.openSystemSettings() }
                )
            default:
                cameraContent
            }
        }
        .onAppear { startAll() }
        .onDisappear { stopAll() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { startAll() } else { stopAll() }
        }
        .onChange(of: permissions.camera) { state in
            if state == .granted { startAll() }
        }
        .onChange(of: camera.status) { _ in permissions.refresh() }
    }

    private func startAll() {
        guard permissions.camera == .granted else { return }
        camera.start()
        stability.start()
    }

    private func stopAll() {
        camera.stop()
        stability.stop()
    }

    // MARK: Content

    @ViewBuilder
    private var cameraContent: some View {
        switch camera.status {
        case .unavailable(let text):
            messageView(title: "Camera unavailable", text: text, buttonTitle: nil, action: nil)
        case .failed(let text):
            messageView(title: "Camera problem", text: text, buttonTitle: "Try again", action: { startAll() })
        case .noPermission:
            messageView(
                title: "Camera access needed",
                text: "Camera access is turned off. Enable it in Settings to use AstroNight.",
                buttonTitle: "Open Settings",
                action: { PermissionManager.openSystemSettings() }
            )
        default:
            liveView
        }
    }

    private var liveView: some View {
        ZStack {
            CameraPreview(session: camera.session)
                .ignoresSafeArea(edges: .top)

            VStack(spacing: 0) {
                topBar
                if case .interrupted(let text) = camera.status {
                    banner(text, dismiss: nil)
                }
                if let text = camera.message {
                    banner(text, dismiss: { camera.message = nil })
                }
                Spacer()
                bottomArea
            }
        }
    }

    private var topBar: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(readoutText)
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white)
                Text(modeText)
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.5)
                    .foregroundColor(Theme.dim)
            }
            Spacer()
            Text(stability.level.label)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.black)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(stability.level.color))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.5))
    }

    private var readoutText: String {
        let live = camera.live
        guard live.iso > 0 else { return "ISO - · -" }
        return "\(CameraFormat.iso(live.iso)) · \(CameraFormat.shutter(live.shutter)) · F \(String(format: "%.2f", live.lensPosition))"
    }

    private var modeText: String {
        let c = camera.config
        let exposure = c.exposureMode == .manual ? "MANUAL EXPOSURE" : (c.exposureLocked ? "AE LOCKED" : "AUTO EXPOSURE")
        let focus = c.focusMode == .manual ? "MANUAL FOCUS" : (c.focusLocked ? "AF LOCKED" : "AUTO FOCUS")
        return "\(exposure) · \(focus)"
    }

    private var bottomArea: some View {
        VStack(spacing: 8) {
            if camera.lenses.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(camera.lenses) { lens in
                            Button(lens.name) { camera.selectLens(lens.id) }
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(camera.selectedLensID == lens.id ? .white : Theme.dim)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(
                                    Capsule().fill(camera.selectedLensID == lens.id ? Theme.blue.opacity(0.85) : Theme.navy.opacity(0.9))
                                )
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }

            Button(showControls ? "Hide controls" : "Show controls") {
                showControls.toggle()
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Capsule().fill(Theme.navy.opacity(0.9)))

            if showControls {
                ManualControlsView(camera: camera)
            }
        }
        .padding(.bottom, 8)
    }

    // MARK: Pieces

    private func banner(_ text: String, dismiss: (() -> Void)?) -> some View {
        HStack(alignment: .top) {
            Text(text)
                .font(.footnote)
                .foregroundColor(.white)
            Spacer()
            if let dismiss = dismiss {
                Button("OK", action: dismiss)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(Theme.blue)
            }
        }
        .padding(10)
        .background(Color(red: 0.45, green: 0.12, blue: 0.2).opacity(0.92))
    }

    private func messageView(title: String, text: String, buttonTitle: String?, action: (() -> Void)?) -> some View {
        ZStack {
            StarBackground().ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.title3.weight(.bold)).foregroundColor(.white)
                Text(text).font(.subheadline).foregroundColor(Theme.dim)
                if let buttonTitle = buttonTitle, let action = action {
                    Button(buttonTitle, action: action)
                        .buttonStyle(AccentButtonStyle())
                }
            }
            .card()
            .padding(24)
        }
    }
}
