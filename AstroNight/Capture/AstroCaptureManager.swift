import AVFoundation
import UIKit

final class AstroCaptureManager: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var statusText: String?
    @Published private(set) var progress: Double = 0
    @Published var message: String?
    @Published var starCheck: StarCheck?

    private var task: Task<Void, Never>?
    private var savedConfig: CameraConfiguration?
    private weak var cameraRef: CameraManager?

    func cancel() {
        task?.cancel()
    }

    // MARK: Camera preparation (main thread)

    /// Manual exposure with the longest shutter, focus near infinity.
    private func prepareCamera(camera: CameraManager, astro: AstroSettings,
                               caps: CameraCapabilities) -> (adjusted: Bool, text: String?) {
        let original = camera.config
        var plan: (iso: Float, shutter: Double)?
        if astro.autoExposure && original.exposureMode == .auto && caps.manualExposure
            && caps.minShutter > 0 && caps.maxShutter > caps.minShutter && caps.maxISO > caps.minISO {
            let shutter = min(caps.maxShutter, 4.0)
            let iso = min(max(Float(astro.isoLevel), caps.minISO), caps.maxISO)
            plan = (iso, shutter)
        }
        let focusManual = original.focusMode == .auto && caps.manualFocus
        let lockFocus = original.focusMode == .auto && !caps.manualFocus && caps.focusLock && !original.focusLocked
        let adjusted = plan != nil || focusManual || lockFocus
        guard adjusted else { return (false, nil) }

        savedConfig = original
        cameraRef = camera
        camera.update { c in
            if let p = plan {
                c.exposureMode = .manual
                c.exposureLocked = false
                c.iso = p.iso
                c.shutterSeconds = p.shutter
            }
            if focusManual {
                c.focusMode = .manual
                c.focusLocked = false
                c.lensPosition = 1.0
            }
            if lockFocus { c.focusLocked = true }
        }
        var text: String?
        if let p = plan { text = "\(CameraFormat.shutter(p.shutter)) · \(CameraFormat.iso(p.iso))" }
        return (true, text)
    }

    private func advice(count: Int, maxShutter: Double) -> String {
        var text: String
        if count >= 40 {
            text = "Excellent: plenty of stars for a reliable alignment."
        } else if count >= 15 {
            text = "Good: enough stars to align and stack."
        } else if count >= 4 {
            text = "Few stars. Stacking still works (it aligns on at least 4 stars), but a darker sky, a higher ISO or more Sensitivity will help."
        } else {
            text = "Too few stars to align on. The app will align on image details instead (moon, lights, horizon). For a real sky stack, find a darker place or raise ISO and Sensitivity."
        }
        if maxShutter > 0 && maxShutter < 1.0 {
            text += " This lens allows at most \(CameraFormat.shutter(maxShutter)) per frame, so only the brightest stars show. Use 50 to 100 frames on a tripod."
        }
        return text
    }

    // MARK: Star check

    func testShot(camera: CameraManager, astro: AstroSettings) {
        guard !isRunning else { return }
        guard camera.status == .running, let caps = camera.capabilities, caps.jpegAvailable else {
            message = "The camera is not ready yet."
            return
        }
        let output = camera.photoOutput
        let queue = camera.sessionQueue
        let sigma = astro.starSigma
        let maxShutter = caps.maxShutter
        let prep = prepareCamera(camera: camera, astro: astro, caps: caps)

        isRunning = true
        progress = 0
        statusText = "Star check..."
        message = nil

        task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }
            do {
                if prep.adjusted { await self.waitForCamera() }
                let data = try await FrameGrabber.grab(output: output, queue: queue)
                guard var check = AstroProcessor.analyze(data: data, sigma: sigma) else {
                    self.finish(note: "The test frame could not be analyzed.")
                    return
                }
                var note = ""
                if let text = prep.text { note += "Exposure: \(text). " }
                note += self.advice(count: check.count, maxShutter: maxShutter)
                check.note = note
                let shown = check
                DispatchQueue.main.async { self.starCheck = shown }
                self.finish(note: "Star check: \(shown.count) stars found.")
            } catch {
                self.finish(note: "Star check failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Sequence

    func start(camera: CameraManager, astro: AstroSettings, settings: CaptureSettings, store: CaptureStore) {
        guard !isRunning else { return }
        guard camera.status == .running, let caps = camera.capabilities else {
            message = "The camera is not ready yet."
            return
        }
        guard caps.jpegAvailable else {
            message = "Astro mode needs JPEG capture, which this lens does not offer."
            return
        }

        let frames = astro.frameCount
        let mode = astro.mode
        let divisor = (astro.halfSize || (mode.aligns && frames > 50)) ? 2 : 1
        let options = AstroOptions(mode: mode, sigmaClip: astro.sigmaClip, stretch: astro.stretch,
                                   noiseReduction: astro.noiseReduction, horizon: astro.horizon,
                                   gradient: astro.gradient * mode.gradientFactor,
                                   starSigma: astro.starSigma, divisor: divisor)
        let output = camera.photoOutput
        let queue = camera.sessionQueue
        let lens = "\(caps.lensName) · \(mode.title) x\(frames)"
        let saveToPhotos = settings.saveToPhotos

        let warped = mode.aligns ? Int64(frames) * 48_000_000 / Int64(divisor * divisor) : 0
        let needed = Int64(frames) * 6_000_000 + warped + 300_000_000
        if let available = try? URL(fileURLWithPath: NSTemporaryDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage,
           available < needed {
            message = "Not enough free storage for \(frames) frames (about \(SizeEstimator.text(Double(needed))) needed). Free some space, choose fewer frames, or turn on half-size output."
            return
        }

        let prep = prepareCamera(camera: camera, astro: astro, caps: caps)

        isRunning = true
        progress = 0
        statusText = "Starting..."
        message = nil
        UIApplication.shared.isIdleTimerDisabled = true

        task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }
            await self.run(frames: frames, options: options, output: output, queue: queue,
                           lens: lens, saveToPhotos: saveToPhotos, store: store,
                           needsSettle: prep.adjusted, planText: prep.text)
        }
    }

    private func run(frames: Int, options: AstroOptions, output: AVCapturePhotoOutput,
                     queue: DispatchQueue, lens: String, saveToPhotos: Bool,
                     store: CaptureStore, needsSettle: Bool, planText: String?) async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AstroFrames-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if needsSettle { await waitForCamera() }

            for s in [2, 1] {
                setStatus("Starting in \(s)... keep the phone still", progress: 0)
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }

            var urls: [URL] = []
            for i in 0..<frames {
                try Task.checkCancellation()
                if ProcessInfo.processInfo.thermalState == .critical {
                    throw AstroCaptureError.tooHot
                }
                setStatus("Capturing frame \(i + 1) of \(frames)", progress: 0.35 * Double(i) / Double(frames))
                let data = try await FrameGrabber.grab(output: output, queue: queue)
                let url = dir.appendingPathComponent(String(format: "f%03d.jpg", i))
                try data.write(to: url)
                urls.append(url)
            }
            try Task.checkCancellation()
            restoreCamera()

            setStatus("Analyzing frames...", progress: 0.35)
            let result = try AstroProcessor.process(frameURLs: urls, options: options) { [weak self] fraction, text in
                self?.setStatus(text, progress: 0.35 + 0.65 * fraction)
            }
            try Task.checkCancellation()
            setStatus("Saving...", progress: 1.0)

            let draft = CaptureDraft(
                format: .jpeg, rawData: nil, processedData: result.jpeg, processedKind: .jpeg,
                width: result.width, height: result.height, lens: lens,
                iso: result.iso, shutter: result.shutter
            )
            let record = try store.write(draft)

            var note = "\(options.mode.title) saved: \(result.framesUsed) of \(result.framesTotal) frames used."
            if let text = planText { note += " Exposure per frame: \(text)." }
            switch result.method {
            case .stars:
                note += " Aligned on stars (reference had \(result.referenceStars), about \(result.medianInliers) matched per frame)."
                if result.framesUsed > 1 {
                    note += String(format: " Alignment error up to %.2f px, largest rotation %.2f°.",
                                   result.rmsPixels, result.maxRotation)
                }
            case .image:
                note += " Too few stars to align on, so frames were aligned on image details instead."
                if result.unverified > 0 {
                    note += " \(result.unverified) frame(s) had too little detail and were stacked without shifting."
                }
            case .none:
                break
            }
            if result.lowStars > 0 {
                note += " \(result.lowStars) frame(s) had too few stars (clouds, blur or movement) and were skipped."
            }
            if result.matchFailed > 0 {
                note += " \(result.matchFailed) frame(s) could not be matched and were skipped."
            }
            if result.clippedPercent > 0.05 {
                note += String(format: " Outlier rejection removed %.1f%% of samples (aircraft, satellites, hot pixels).",
                               result.clippedPercent)
            }
            if result.gradientRemoved { note += " Sky glow gradient was removed." }
            if options.divisor > 1 { note += " Output is half size." }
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
            finish(note: "Astro capture cancelled.")
        } catch {
            finish(note: "Astro capture failed: \(error.localizedDescription)")
        }
    }

    // MARK: Helpers

    private func waitForCamera() async {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        guard let camera = cameraRef else { return }
        for _ in 0..<20 {
            let adjusting = await MainActor.run { camera.live.adjustingExposure || camera.live.adjustingFocus }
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

enum AstroCaptureError: LocalizedError {
    case tooHot

    var errorDescription: String? {
        switch self {
        case .tooHot: return "The phone is too hot. Let it cool down and try again."
        }
    }
}
