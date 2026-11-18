import SwiftUI

struct CameraView: View {
    @StateObject private var camera = CameraManager()
    @StateObject private var stability = StabilityMonitor()
    @StateObject private var capture = CaptureManager()
    @StateObject private var night = NightCaptureManager()
    @EnvironmentObject private var permissions: PermissionManager
    @EnvironmentObject private var settings: CaptureSettings
    @EnvironmentObject private var nightSettings: NightSettings
    @EnvironmentObject private var store: CaptureStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var showControls = false
    @State private var showNightOptions = false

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
        .onChange(of: camera.capabilities) { caps in ensureFormatAvailable(caps) }
        .sheet(isPresented: $showNightOptions) {
            NightOptionsView()
                .environmentObject(nightSettings)
                .presentationDetents([.medium, .large])
        }
    }

    private func startAll() {
        guard permissions.camera == .granted else { return }
        camera.start()
        stability.start()
    }

    private func stopAll() {
        night.cancel()
        camera.stop()
        stability.stop()
    }

    /// If the chosen format is not offered by this lens, switch visibly and tell the user.
    private func ensureFormatAvailable(_ caps: CameraCapabilities?) {
        guard let caps = caps, !settings.format.isAvailable(in: caps) else { return }
        let old = settings.format
        let options: [CaptureFormat] = [.jpeg, .heif]
        guard let replacement = options.first(where: { $0.isAvailable(in: caps) }) else { return }
        settings.format = replacement
        camera.message = "\(old.title) is not available on the \(caps.lensName) lens, so the format was changed to \(replacement.title)."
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
                if let text = capture.message {
                    banner(text, dismiss: { capture.message = nil })
                }
                if let text = night.message {
                    banner(text, dismiss: { night.message = nil })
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

    private var isReadyToCapture: Bool {
        camera.status == .running && camera.capabilities != nil
            && !capture.isCapturing && !night.isRunning && camera.switchingLensID == nil
    }

    private var bottomArea: some View {
        VStack(spacing: 8) {
            if camera.lenses.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(camera.lenses) { lens in
                            lensButton(lens)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .disabled(night.isRunning || capture.isCapturing || camera.switchingLensID != nil)
            }

            if showControls {
                ManualControlsView(camera: camera)
            }

            modeRow

            captureRow

            Button(showControls ? "Hide controls" : "Show controls") {
                showControls.toggle()
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Capsule().fill(Theme.navy.opacity(0.9)))
        }
        .padding(.bottom, 8)
    }

    /// The whole capsule is tappable, not just the text.
    private func lensButton(_ lens: LensInfo) -> some View {
        let selected = camera.selectedLensID == lens.id
        let switching = camera.switchingLensID == lens.id
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            camera.selectLens(lens.id)
        } label: {
            HStack(spacing: 6) {
                if switching {
                    ProgressView()
                        .scaleEffect(0.7)
                        .tint(.white)
                }
                Text(lens.name)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(selected ? .white : Theme.dim)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(
                Capsule().fill(selected ? Theme.blue.opacity(0.85) : Theme.navy.opacity(0.9))
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: Mode row (Photo / Night)

    private var modeRow: some View {
        HStack(spacing: 8) {
            modeButton("Photo", selected: !nightSettings.nightMode) { nightSettings.nightMode = false }
            modeButton("Night", selected: nightSettings.nightMode) { nightSettings.nightMode = true }
            if nightSettings.nightMode {
                Button {
                    showNightOptions = true
                } label: {
                    Label("\(nightSettings.frameCount) · \(nightSettings.tripod ? "Tripod" : "Handheld")",
                          systemImage: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Theme.navy.opacity(0.9)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .disabled(night.isRunning)
    }

    private func modeButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(selected ? .white : Theme.dim)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Capsule().fill(selected ? Theme.violet.opacity(0.85) : Theme.navy.opacity(0.9)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: Capture row

    private var captureRow: some View {
        VStack(spacing: 4) {
            HStack {
                lastThumbnail
                    .frame(width: 52, height: 52)
                Spacer()
                captureButton
                Spacer()
                VStack(spacing: 2) {
                    Text(nightSettings.nightMode ? "NIGHT" : settings.format.title)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                    Text(nightSettings.nightMode ? "x\(nightSettings.frameCount) FRAMES" : "FORMAT")
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(1.5)
                        .foregroundColor(Theme.dim)
                }
                .frame(width: 64)
            }
            .padding(.horizontal, 24)

            if night.isRunning {
                ProgressView(value: night.progress)
                    .tint(Theme.blue)
                    .padding(.horizontal, 60)
            }

            if let text = night.statusText ?? capture.statusText {
                Text(text)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.blue)
            }
        }
    }

    private var captureButton: some View {
        Button {
            if night.isRunning {
                night.cancel()
            } else {
                takePhoto()
            }
        } label: {
            ZStack {
                Circle().stroke(Color.white, lineWidth: 4).frame(width: 72, height: 72)
                if night.isRunning {
                    RoundedRectangle(cornerRadius: 6).fill(Color.red).frame(width: 28, height: 28)
                } else if capture.isCapturing {
                    ProgressView().tint(.white)
                } else {
                    Circle()
                        .fill(nightSettings.nightMode ? Theme.violet : Color.white)
                        .frame(width: 58, height: 58)
                }
            }
        }
        .disabled(!night.isRunning && !isReadyToCapture)
        .opacity((night.isRunning || isReadyToCapture) ? 1 : 0.4)
        .accessibilityLabel(night.isRunning ? "Cancel night capture" : "Take photo")
    }

    private func takePhoto() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if nightSettings.nightMode {
            night.start(camera: camera, night: nightSettings, settings: settings, store: store)
        } else {
            capture.capture(camera: camera, settings: settings, store: store)
        }
    }

    @ViewBuilder
    private var lastThumbnail: some View {
        if let record = store.records.first, let file = record.previewFile {
            AsyncThumbnail(url: store.url(for: file, in: record), maxPixel: 160)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.6), lineWidth: 1))
        } else {
            RoundedRectangle(cornerRadius: 10)
                .fill(Theme.navy.opacity(0.7))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.blue.opacity(0.25), lineWidth: 1))
        }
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
