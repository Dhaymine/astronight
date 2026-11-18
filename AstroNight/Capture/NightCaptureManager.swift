import AVFoundation
import UIKit

/// Captures one JPEG frame and hands it back through async/await.
final class FrameGrabber: NSObject, AVCapturePhotoCaptureDelegate {
    private var data: Data?
    private var failure: Error?
    private var continuation: CheckedContinuation<Data, Error>?

    static func grab(output: AVCapturePhotoOutput, queue: DispatchQueue) async throws -> Data {
        let grabber = FrameGrabber()
        let settings = AVCapturePhotoSettings(format: [
            AVVideoCodecKey: AVVideoCodecType.jpeg,
            AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 0.97]
        ])
        settings.photoQualityPrioritization = .speed
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            grabber.continuation = cont
            queue.async {
                output.capturePhoto(with: settings, delegate: grabber)
            }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error = error {
            failure = error
            return
        }
        guard let bytes = photo.fileDataRepresentation() else {
            failure = CaptureError.noData
            return
        }
        data = bytes
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        guard let cont = continuation else { return }
        continuation = nil
        if let problem = error ?? failure {
            cont.resume(throwing: problem)
        } else if let bytes = data {
            cont.resume(returning: bytes)
        } else {
            cont.resume(throwing: CaptureError.noData)
        }
    }
}

struct NightExposurePlan {
    let iso: Float
    let shutter: Double
}

/// In dark scenes, trades ISO for a longer shutter at the same brightness.
/// A lower ISO means less noise in every frame.
enum NightExposurePlanner {
    static func plan(live: LiveReadout, caps: CameraCapabilities, tripod: Bool) -> NightExposurePlan? {
        guard caps.manualExposure, live.iso > 0, live.shutter > 0,
              caps.minISO > 0, caps.maxISO > caps.minISO,
              caps.minShutter > 0, caps.maxShutter > caps.minShutter else { return nil }

        let metered = Double(live.iso) * live.shutter
        let cap = min(tripod ? 1.0 : 1.0 / 15.0, caps.maxShutter)
        guard cap > live.shutter * 1.25 else { return nil }

        var shutter = cap
        var iso = metered / shutter
        let lowest = Double(caps.minISO)
        if iso < lowest {
            iso = lowest
            shutter = metered / iso
        }
        iso = min(max(iso, lowest), Double(caps.maxISO))
        shutter = min(max(shutter, caps.minShutter), caps.maxShutter)
        guard shutter > live.shutter * 1.25 else { return nil }
        return NightExposurePlan(iso: Float(iso), shutter: shutter)
    }
}

final class NightCaptureManager: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var statusText: String?
    @Published private(set) var progress: Double = 0
    @Published var message: String?

    private var task: Task<Void, Never>?
    private var savedConfig: CameraConfiguration?
    private weak var cameraRef: CameraManager?

    func cancel() {
        task?.cancel()
    }

    func start(camera: CameraManager, night: NightSettings, settings: CaptureSettings, store: CaptureStore) {
        guard !isRunning else { return }
        guard camera.status == .running, let caps = camera.capabilities else {
            message = "The camera is not ready yet."
            return
        }
        guard caps.jpegAvailable else {
            message = "Night mode needs JPEG capture, which this lens does not offer."
            return
        }

        let frames = night.frameCount
        let options = NightOptions(
            shadowLift: night.shadowLift,
            brightness: night.brightness,
            sharpness: night.sharpness,
            noiseReduction: night.noiseReduction
        )
        let output = camera.photoOutput
        let queue = camera.sessionQueue
        let lens = "\(caps.lensName) · Night x\(frames)"
        let saveToPhotos = settings.saveToPhotos

        // Prepare the camera on the main thread: longer shutter, locked focus and exposure.
        let original = camera.config
        var plan: NightExposurePlan?
        if night.autoExposure && original.exposureMode == .auto {
            plan = NightExposurePlanner.plan(live: camera.live, caps: caps, tripod: night.tripod)
        }
        let lockFocus = original.focusMode == .auto && caps.focusLock && !original.focusLocked
        let lockExposure = plan == nil && original.exposureMode == .auto
            && caps.exposureLock && !original.exposureLocked
        let adjustsCamera = plan != nil || lockFocus || lockExposure

        var planText: String?
        if let p = plan {
            planText = "\(CameraFormat.shutter(p.shutter)) · \(CameraFormat.iso(p.iso))"
        }

        if adjustsCamera {
            savedConfig = original
            cameraRef = camera
            camera.update { c in
                if let p = plan {
                    c.exposureMode = .manual
                    c.exposureLocked = false
                    c.iso = p.iso
                    c.shutterSeconds = p.shutter
                }
                if lockExposure { c.exposureLocked = true }
                if lockFocus { c.focusLocked = true }
            }
        }

        isRunning = true
        progress = 0
        statusText = adjustsCamera ? "Setting exposure..." : "Capturing frame 1 of \(frames)"
        message = nil
        UIApplication.shared.isIdleTimerDisabled = true

        task = Task { [weak self] in
            guard let self = self else { return }
            await self.run(frames: frames, options: options, output: output, queue: queue,
                           lens: lens, saveToPhotos: saveToPhotos, store: store,
                           needsSettle: adjustsCamera, planText: planText)
        }
    }

    private func run(frames: Int, options: NightOptions, output: AVCapturePhotoOutput,
                     queue: DispatchQueue, lens: String, saveToPhotos: Bool,
                     store: CaptureStore, needsSettle: Bool, planText: String?) async {
        var captured: [Data] = []
        do {
            if needsSettle { await waitForCamera() }

            for i in 0..<frames {
                try Task.checkCancellation()
                setStatus("Capturing frame \(i + 1) of \(frames)", progress: 0.5 * Double(i) / Double(frames))
                let frame = try await FrameGrabber.grab(output: output, queue: queue)
                captured.append(frame)
            }
            try Task.checkCancellation()

            // The sequence is done: give the live preview back its normal settings.
            restoreCamera()

            setStatus("Analyzing frames...", progress: 0.5)
            let result = try NightProcessor.process(frames: captured, options: options) { [weak self] fraction, text in
                self?.setStatus(text, progress: 0.5 + 0.5 * fraction)
            }
            captured.removeAll()
            try Task.checkCancellation()
            setStatus("Saving...", progress: 1.0)

            let draft = CaptureDraft(
                format: .jpeg, rawData: nil, processedData: result.jpeg, processedKind: .jpeg,
                width: result.width, height: result.height, lens: lens,
                iso: result.iso, shutter: result.shutter
            )
            let record = try store.write(draft)

            var note = "Night photo saved: \(result.framesUsed) of \(result.framesTotal) frames stacked."
            if let text = planText { note += " Exposure per frame: \(text)." }
            if result.blurry > 0 {
                note += " \(result.blurry) blurry frame(s) were skipped."
            }
            if result.rejected > 0 {
                note += " \(result.rejected) frame(s) were dropped because they could not be aligned (too much movement)."
            }
            if result.ghostPercent > 3 {
                note += " Movement was detected in about \(Int(result.ghostPercent.rounded()))% of the image. Those areas come from a single frame to avoid ghosting, so they are a little noisier."
            }
            if result.flat > 0 {
                note += " The scene had little detail to align on in \(result.flat) frame(s), so they were averaged without shifting."
            }
            if result.liftEV > 0.2 {
                note += String(format: " Brightness was raised by about %.1f EV.", result.liftEV)
            }

            DispatchQueue.main.async {
                store.insert(record)
                self.finish(note: note)
            }

            if saveToPhotos, let file = record.processedFile {
                let url = store.url(for: file, in: record)
                PhotoLibrarySaver.save(files: [(url: url, isRaw: false)]) { outcome in
                    DispatchQueue.main.async {
                        switch outcome {
                        case .success:
                            var updated = record
                            updated.savedToPhotos = true
                            store.update(updated)
                        case .failure(let error):
                            self.message = "Saved inside AstroNight, but not in Photos: \(error.localizedDescription)"
                        }
                    }
                }
            }
        } catch is CancellationError {
            finish(note: "Night capture cancelled.")
        } catch {
            finish(note: "Night capture failed: \(error.localizedDescription)")
        }
    }

    /// Gives manual exposure and focus lock time to settle before the first frame.
    private func waitForCamera() async {
        try? await Task.sleep(nanoseconds: 600_000_000)
        guard let camera = cameraRef else { return }
        for _ in 0..<12 {
            let adjusting = await MainActor.run { camera.live.adjustingExposure }
            if !adjusting { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func restoreCamera() {
        DispatchQueue.main.async {
            guard let saved = self.savedConfig, let camera = self.cameraRef else { return }
            self.savedConfig = nil
            camera.update { $0 = saved }
        }
    }

    private func setStatus(_ text: String, progress value: Double) {
        DispatchQueue.main.async {
            self.statusText = text
            self.progress = min(max(value, 0), 1)
        }
    }

    private func finish(note: String) {
        DispatchQueue.main.async {
            if let saved = self.savedConfig, let camera = self.cameraRef {
                self.savedConfig = nil
                camera.update { $0 = saved }
            }
            self.isRunning = false
            self.statusText = nil
            self.progress = 0
            self.message = note
            self.task = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
