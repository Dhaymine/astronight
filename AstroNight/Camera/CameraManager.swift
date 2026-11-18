import AVFoundation
import SwiftUI

enum CameraStatus: Equatable {
    case idle
    case running
    case noPermission
    case unavailable(String)
    case interrupted(String)
    case failed(String)
}

enum CameraError: LocalizedError {
    case cannotAddInput

    var errorDescription: String? {
        switch self {
        case .cannotAddInput: return "The camera input could not be added to the session."
        }
    }
}

/// Values read from the camera several times per second.
struct LiveReadout: Equatable {
    var iso: Float = 0
    var shutter: Double = 0
    var lensPosition: Float = 0
    var exposureOffset: Float = 0
    var adjustingFocus = false
    var adjustingExposure = false
    var adjustingWhiteBalance = false

    func isSignificantlyDifferent(from other: LiveReadout) -> Bool {
        if abs(iso - other.iso) > max(1, other.iso * 0.03) { return true }
        if abs(log2(max(shutter, 1e-6)) - log2(max(other.shutter, 1e-6))) > 0.05 { return true }
        if abs(lensPosition - other.lensPosition) > 0.01 { return true }
        if abs(exposureOffset - other.exposureOffset) > 0.05 { return true }
        return adjustingFocus != other.adjustingFocus
            || adjustingExposure != other.adjustingExposure
            || adjustingWhiteBalance != other.adjustingWhiteBalance
    }
}

final class CameraManager: ObservableObject {
    @Published private(set) var status: CameraStatus = .idle
    @Published private(set) var capabilities: CameraCapabilities?
    @Published private(set) var lenses: [LensInfo] = []
    @Published private(set) var selectedLensID: String?
    @Published private(set) var live = LiveReadout()
    @Published private(set) var config = CameraConfiguration()
    @Published var message: String?

    let session = AVCaptureSession()
    let photoOutput = AVCapturePhotoOutput()
    let sessionQueue = DispatchQueue(label: "com.dhaymine.astronight.camera")

    // Touched only on sessionQueue
    private var device: AVCaptureDevice?
    private var input: AVCaptureDeviceInput?
    private var configured = false
    private var timer: DispatchSourceTimer?
    private var appliedConfig = CameraConfiguration()
    private var lastLive = LiveReadout()
    private var observers: [NSObjectProtocol] = []

    deinit {
        timer?.cancel()
        for token in observers { NotificationCenter.default.removeObserver(token) }
    }

    // MARK: - Session lifecycle

    func start() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                self.runSession()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    self.sessionQueue.async {
                        if granted {
                            self.runSession()
                        } else {
                            self.post { $0.status = .noPermission }
                        }
                    }
                }
            default:
                self.post { $0.status = .noPermission }
            }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.stopTimer()
            if self.session.isRunning { self.session.stopRunning() }
            self.post { manager in
                switch manager.status {
                case .running, .interrupted: manager.status = .idle
                default: break
                }
            }
        }
    }

    private func runSession() {
        if !configured { configureSession() }
        guard configured else { return }
        if !session.isRunning { session.startRunning() }
        startTimer()
        let running = session.isRunning
        post { $0.status = running ? .running : .failed("The camera session could not start.") }
    }

    private func configureSession() {
        let found = CameraCapabilities.backLenses()
        guard let first = found.first(where: { $0.deviceType == .builtInWideAngleCamera }) ?? found.first,
              let dev = AVCaptureDevice(uniqueID: first.id) else {
            post { $0.status = .unavailable("No camera was found. The iOS Simulator has no camera, so run AstroNight on a real iPhone.") }
            return
        }

        session.beginConfiguration()
        session.sessionPreset = .photo
        do {
            let newInput = try AVCaptureDeviceInput(device: dev)
            guard session.canAddInput(newInput) else { throw CameraError.cannotAddInput }
            session.addInput(newInput)
            input = newInput
        } catch {
            session.commitConfiguration()
            let text = error.localizedDescription
            post { $0.status = .failed("Could not open the camera: \(text)") }
            return
        }
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        applyMaxPhotoDimensions(for: dev)
        session.commitConfiguration()

        device = dev
        configured = true
        registerNotifications()
        try? ExposureController.apply(CameraConfiguration(), to: dev)

        let caps = CameraCapabilities(device: dev, photoOutput: photoOutput)
        let id = dev.uniqueID
        post {
            $0.lenses = found
            $0.selectedLensID = id
            $0.capabilities = caps
        }
    }

    /// Always matches the output limit to the largest size the current lens supports.
    private func applyMaxPhotoDimensions(for dev: AVCaptureDevice) {
        let dims = dev.activeFormat.supportedMaxPhotoDimensions
        guard let largest = dims.max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) else { return }
        photoOutput.maxPhotoDimensions = largest
    }

    /// Fits saved settings inside what the given lens really supports.
    /// Out-of-range ISO or shutter values make iOS throw an exception that Swift cannot catch.
    private static func clamped(_ c: CameraConfiguration, to caps: CameraCapabilities) -> CameraConfiguration {
        var r = c
        if caps.minISO > 0, caps.maxISO >= caps.minISO {
            r.iso = min(max(r.iso, caps.minISO), caps.maxISO)
        }
        if caps.minShutter > 0, caps.maxShutter >= caps.minShutter {
            r.shutterSeconds = min(max(r.shutterSeconds, caps.minShutter), caps.maxShutter)
        }
        if caps.maxBias >= caps.minBias {
            r.exposureBias = min(max(r.exposureBias, caps.minBias), caps.maxBias)
        }
        r.lensPosition = min(max(r.lensPosition, 0), 1)
        if !caps.manualExposure && r.exposureMode == .manual { r.exposureMode = .auto }
        if !caps.manualFocus && r.focusMode == .manual { r.focusMode = .auto }
        if !caps.manualWhiteBalance && r.whiteBalanceMode == .manual { r.whiteBalanceMode = .auto }
        if !caps.exposureLock { r.exposureLocked = false }
        if !caps.focusLock { r.focusLocked = false }
        return r
    }

    // MARK: - Lens selection

    func selectLens(_ id: String) {
        sessionQueue.async { [weak self] in
            guard let self = self, self.configured,
                  id != self.device?.uniqueID,
                  let newDevice = AVCaptureDevice(uniqueID: id) else { return }
            let name = CameraCapabilities.lensName(for: newDevice.deviceType)
            let oldInput = self.input

            do {
                let newInput = try AVCaptureDeviceInput(device: newDevice)
                self.session.beginConfiguration()
                if let old = oldInput { self.session.removeInput(old) }

                if self.session.canAddInput(newInput) {
                    self.session.addInput(newInput)
                    self.session.sessionPreset = .photo
                    self.input = newInput
                    self.device = newDevice
                    self.applyMaxPhotoDimensions(for: newDevice)
                    self.session.commitConfiguration()
                } else {
                    if let old = oldInput, self.session.canAddInput(old) { self.session.addInput(old) }
                    self.session.commitConfiguration()
                    self.post { $0.message = "The \(name) lens cannot be used right now." }
                    return
                }
            } catch {
                let text = error.localizedDescription
                self.post { $0.message = "Could not switch to the \(name) lens: \(text)" }
                return
            }

            guard let active = self.device else { return }
            let caps = CameraCapabilities(device: active, photoOutput: self.photoOutput)
            let safe = CameraManager.clamped(self.appliedConfig, to: caps)
            let changed = safe != self.appliedConfig
            self.appliedConfig = safe

            var applyError: String?
            do {
                try ExposureController.apply(safe, to: active)
            } catch {
                applyError = error.localizedDescription
            }

            let activeID = active.uniqueID
            self.post {
                $0.config = safe
                $0.capabilities = caps
                $0.selectedLensID = activeID
                if let text = applyError {
                    $0.message = "The \(name) lens opened, but its settings could not be applied: \(text)"
                } else if changed {
                    $0.message = "Some settings were adjusted to fit the \(name) lens."
                }
            }
        }
    }

    // MARK: - Settings (call on the main thread)

    func update(_ change: (inout CameraConfiguration) -> Void) {
        var c = config
        change(&c)
        config = c
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.appliedConfig = c
            guard let dev = self.device else { return }
            do {
                try ExposureController.apply(c, to: dev)
            } catch {
                let text = error.localizedDescription
                self.post { $0.message = "Could not apply camera settings: \(text)" }
            }
        }
    }

    func setExposureMode(_ mode: ExposureMode) {
        update { c in
            c.exposureMode = mode
            c.exposureLocked = false
            if mode == .manual, let caps = capabilities {
                if live.iso > 0 { c.iso = min(max(live.iso, caps.minISO), caps.maxISO) }
                if live.shutter > 0 { c.shutterSeconds = min(max(live.shutter, caps.minShutter), caps.maxShutter) }
            }
        }
    }

    func setFocusMode(_ mode: FocusMode) {
        update { c in
            c.focusMode = mode
            c.focusLocked = false
            if mode == .manual { c.lensPosition = min(max(live.lensPosition, 0), 1) }
        }
    }

    func resetExposure() {
        update { c in
            c.exposureMode = .auto
            c.exposureBias = 0
            c.exposureLocked = false
        }
    }

    func resetFocus() {
        update { c in
            c.focusMode = .auto
            c.focusLocked = false
        }
    }

    func resetWhiteBalance() {
        update { c in
            c.whiteBalanceMode = .auto
            c.temperature = 5500
            c.tint = 0
        }
    }

    // MARK: - Live readout

    private func startTimer() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: sessionQueue)
        t.schedule(deadline: .now() + 0.2, repeating: 0.15)
        t.setEventHandler { [weak self] in self?.pollDevice() }
        t.resume()
        timer = t
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func pollDevice() {
        guard let d = device else { return }
        let reading = LiveReadout(
            iso: d.iso,
            shutter: d.exposureDuration.seconds,
            lensPosition: d.lensPosition,
            exposureOffset: d.exposureTargetOffset,
            adjustingFocus: d.isAdjustingFocus,
            adjustingExposure: d.isAdjustingExposure,
            adjustingWhiteBalance: d.isAdjustingWhiteBalance
        )
        if reading.isSignificantlyDifferent(from: lastLive) {
            lastLive = reading
            post { $0.live = reading }
        }
    }

    // MARK: - Interruptions and errors

    private func registerNotifications() {
        let nc = NotificationCenter.default

        observers.append(nc.addObserver(forName: AVCaptureSession.wasInterruptedNotification,
                                        object: session, queue: nil) { [weak self] note in
            guard let self = self else { return }
            var text = "The camera was interrupted."
            if let number = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber,
               let reason = AVCaptureSession.InterruptionReason(rawValue: number.intValue) {
                text = CameraManager.describe(reason)
            }
            self.post { $0.status = .interrupted(text) }
        })

        observers.append(nc.addObserver(forName: AVCaptureSession.interruptionEndedNotification,
                                        object: session, queue: nil) { [weak self] _ in
            self?.post { manager in
                if case .interrupted = manager.status { manager.status = .running }
            }
        })

        observers.append(nc.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                                        object: session, queue: nil) { [weak self] note in
            guard let self = self else { return }
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
            self.sessionQueue.async {
                if error?.code == .mediaServicesWereReset {
                    if !self.session.isRunning { self.session.startRunning() }
                    let running = self.session.isRunning
                    self.post { $0.status = running ? .running : .failed("The camera could not restart after a system reset.") }
                } else {
                    let text = error?.localizedDescription ?? "unknown error"
                    self.post { $0.status = .failed("Camera error: \(text)") }
                }
            }
        })
    }

    private static func describe(_ reason: AVCaptureSession.InterruptionReason) -> String {
        switch reason {
        case .videoDeviceNotAvailableInBackground:
            return "The camera is not available while the app is in the background."
        case .videoDeviceInUseByAnotherClient:
            return "The camera is being used by another app."
        case .videoDeviceNotAvailableWithMultipleForegroundApps:
            return "The camera is not available with multiple apps on screen."
        case .videoDeviceNotAvailableDueToSystemPressure:
            return "The camera is unavailable because the device is too hot or under heavy load."
        default:
            return "The camera was interrupted."
        }
    }

    // MARK: - Helpers

    private func post(_ block: @escaping (CameraManager) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            block(self)
        }
    }
}
