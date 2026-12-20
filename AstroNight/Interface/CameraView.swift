import SwiftUI

struct CameraView: View {
    @StateObject private var camera = CameraManager()
    @StateObject private var stability = StabilityMonitor()
    @StateObject private var capture = CaptureManager()
    @StateObject private var night = NightCaptureManager()
    @StateObject private var astroCapture = AstroCaptureManager()
    @EnvironmentObject private var permissions: PermissionManager
    @EnvironmentObject private var settings: CaptureSettings
    @EnvironmentObject private var nightSettings: NightSettings
    @EnvironmentObject private var astro: AstroSettings
    @EnvironmentObject private var store: CaptureStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var showControls = false
    @State private var showNightOptions = false
    @State private var showAstroOptions = false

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
        .sheet(isPresented: $showAstroOptions) {
            ZStack {
                Theme.black.ignoresSafeArea()
                AstroView(buttonTitle: "Done") { showAstroOptions = false }
            }
            .environmentObject(astro)
            .presentationDetents([.large])
        }
        .sheet(item: $astroCapture.starCheck) { check in
            StarCheckView(check: check)
        }
    }

    private func startAll() {
        guard permissions.camera == .granted else { return }
        camera.start()
        stability.start()
    }

    private func stopAll() {
        night.cancel()
        astroCapture.cancel()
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
        VStack(spacing: 0) {
            topBar
            previewArea
            bottomBar
        }
    }

    // MARK: Top information bar

    /// Everything here is read from the camera, not from the last thing that was requested.
    private var infoCells: [InfoCell] {
        InfoBar.cells(config: camera.config, live: camera.live,
                      aperture: camera.capabilities?.aperture ?? 0,
                      lensLabel: camera.activeLens?.label)
    }

    private var topBar: some View {
        HStack(spacing: 0) {
            ForEach(Array(infoCells.enumerated()), id: \.offset) { item in
                VStack(spacing: 2) {
                    Text(item.element.label)
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(0.8)
                        .foregroundColor(Theme.dim)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(item.element.value)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundColor(item.element.manual ? Theme.blueText : .white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Theme.black)
        .accessibilityElement(children: .combine)
    }

    // MARK: Preview area

    /// The preview keeps its real 4:3 shape. Messages, stability, lens selector and the control
    /// panel are drawn on top of it, so showing or hiding them never resizes the preview.
    private var previewArea: some View {
        ZStack(alignment: .bottom) {
            CameraPreview(session: camera.session)

            VStack(spacing: 0) {
                messageBanners
                HStack {
                    Spacer()
                    stabilityPill
                }
                .padding(8)
                Spacer()
            }

            VStack(spacing: 8) {
                captureStatus
                if showControls {
                    ManualControlsView(camera: camera)
                }
                previewControlsRow
            }
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.black)
        .clipped()
    }

    @ViewBuilder
    private var messageBanners: some View {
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
        if let text = astroCapture.message {
            banner(text, dismiss: { astroCapture.message = nil })
        }
    }

    private var stabilityPill: some View {
        HStack(spacing: 6) {
            Circle().fill(stability.level.color).frame(width: 8, height: 8)
            Text(stability.level.shortLabel)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Theme.black))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stability: \(stability.level.label)")
    }

    /// Capture progress and status, drawn over the preview so the bottom bar never changes height.
    @ViewBuilder
    private var captureStatus: some View {
        let text = astroCapture.statusText ?? night.statusText ?? capture.statusText
        if busy || text != nil {
            VStack(spacing: 6) {
                if let text = text {
                    Text(text)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                }
                if busy {
                    ProgressView(value: activeProgress)
                        .tint(Theme.blue)
                        .frame(width: 180)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: Metrics.cornerRadius).fill(Theme.black))
        }
    }

    private var busy: Bool {
        night.isRunning || astroCapture.isRunning
    }

    private var isReadyToCapture: Bool {
        camera.status == .running && camera.capabilities != nil
            && !capture.isCapturing && !busy && camera.switchingLensID == nil
    }

    /// Lens selector in the middle, controls toggle on the right.
    private var previewControlsRow: some View {
        ZStack {
            if camera.lenses.count > 1 {
                HStack(spacing: 8) {
                    ForEach(camera.lenses) { lens in
                        lensButton(lens)
                    }
                }
                .disabled(busy || capture.isCapturing)
            }
            HStack {
                Spacer()
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: Metrics.touch, height: Metrics.touch)
                        .background(Circle().fill(showControls ? Theme.blue : Theme.surfaceRaised))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showControls ? "Hide controls" : "Show controls")
            }
        }
        .padding(.horizontal, 12)
    }

    /// The whole capsule is tappable, not just the text.
    /// "Selected" comes from the camera the session really uses, never from the last tap.
    private func lensButton(_ lens: LensInfo) -> some View {
        let selected = camera.selectedLensID == lens.id
        let switching = camera.switchingLensID == lens.id
        let usable = lens.isAvailable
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
                Text(lens.isAvailable ? "\(lens.label) \(lens.name)" : lens.name)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(selected ? .white : (usable ? Theme.dim : Theme.dimmer))
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(Capsule().fill(selected ? Theme.blue : Theme.black))
            .frame(minHeight: Metrics.touch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.2), value: selected)
        .accessibilityLabel("\(lens.label) \(lens.name)")
        .accessibilityValue(selected ? "Active" : (usable ? "" : "Not available"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Bottom shooting area

    private var bottomBar: some View {
        VStack(spacing: 2) {
            modeRow
            if astro.isOn {
                astroRow
            }
            captureRow
        }
        .padding(.top, 4)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .background(Theme.black)
    }

    // MARK: Mode rows (Photo / Night / Astro)

    private var modeRow: some View {
        HStack(spacing: 8) {
            modeButton("Photo", selected: !nightSettings.nightMode && !astro.isOn, accent: Theme.blue) {
                nightSettings.nightMode = false
                astro.isOn = false
            }
            modeButton("Night", selected: nightSettings.nightMode, accent: Theme.blue) {
                nightSettings.nightMode = true
                astro.isOn = false
            }
            modeButton("Astro", selected: astro.isOn, accent: Theme.violet) {
                nightSettings.nightMode = false
                astro.isOn = true
            }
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
                        .background(Capsule().fill(Theme.surfaceRaised))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .disabled(busy)
    }

    private var astroRow: some View {
        HStack(spacing: 8) {
            Button {
                showAstroOptions = true
            } label: {
                Label("\(astro.mode.title) · \(astro.frameCount)", systemImage: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Theme.surfaceRaised))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            Button {
                astroCapture.testShot(camera: camera, astro: astro)
            } label: {
                Label("Star check", systemImage: "star.leadinghalf.filled")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Theme.surfaceRaised))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!isReadyToCapture)
            .opacity(isReadyToCapture ? 1 : 0.4)
        }
        .disabled(busy)
    }

    /// Selected: solid accent fill. Not selected: plain text. The touch target is 44 pt tall.
    private func modeButton(_ title: String, selected: Bool, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(selected ? .white : Theme.dim)
                .padding(.horizontal, 16)
                .frame(height: 34)
                .background(Capsule().fill(selected ? accent : Color.clear))
                .frame(minHeight: Metrics.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.15), value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Capture row

    private var formatTitle: String {
        if astro.isOn { return "ASTRO" }
        return nightSettings.nightMode ? "NIGHT" : settings.format.title
    }

    private var formatCaption: String {
        if astro.isOn { return "x\(astro.frameCount) FRAMES" }
        return nightSettings.nightMode ? "x\(nightSettings.frameCount) FRAMES" : "FORMAT"
    }

    private var activeProgress: Double {
        astroCapture.isRunning ? astroCapture.progress : night.progress
    }

    private var captureRow: some View {
        HStack {
            lastThumbnail
                .frame(width: 56, height: 56)
                .frame(width: 76, alignment: .leading)
            Spacer()
            captureButton
            Spacer()
            VStack(spacing: 3) {
                Text(formatTitle)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
                Text(formatCaption)
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(1.2)
                    .foregroundColor(Theme.dim)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
            .frame(width: 76, alignment: .trailing)
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 20)
    }

    private var captureButton: some View {
        Button {
            if busy {
                night.cancel()
                astroCapture.cancel()
            } else {
                takePhoto()
            }
        } label: {
            ZStack {
                Circle().stroke(Color.white, lineWidth: 4).frame(width: 72, height: 72)
                if busy {
                    RoundedRectangle(cornerRadius: 6).fill(Color.red).frame(width: 28, height: 28)
                } else if capture.isCapturing {
                    ProgressView().tint(.white)
                } else {
                    Circle()
                        .fill(astro.isOn ? Theme.violet : (nightSettings.nightMode ? Theme.blue : Color.white))
                        .frame(width: 58, height: 58)
                }
            }
            .frame(width: 84, height: 84)
            .contentShape(Circle())
        }
        .buttonStyle(ShutterButtonStyle())
        .disabled(!busy && !isReadyToCapture)
        .opacity((busy || isReadyToCapture) ? 1 : 0.4)
        .accessibilityLabel(busy ? "Cancel capture" : "Take photo")
    }

    private func takePhoto() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if astro.isOn {
            astroCapture.start(camera: camera, astro: astro, settings: settings, store: store)
        } else if nightSettings.nightMode {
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
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.dim, lineWidth: 1))
        } else {
            RoundedRectangle(cornerRadius: 10)
                .fill(Theme.surface)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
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
                    .foregroundColor(.white)
            }
        }
        .padding(10)
        .background(Theme.danger)
    }

    private func messageView(title: String, text: String, buttonTitle: String?, action: (() -> Void)?) -> some View {
        ZStack {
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
