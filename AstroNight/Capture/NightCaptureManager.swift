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
            AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 0.95]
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

final class NightCaptureManager: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var statusText: String?
    @Published private(set) var progress: Double = 0
    @Published var message: String?

    private var task: Task<Void, Never>?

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
        let options = NightOptions(shadowLift: night.shadowLift, denoise: night.denoise)
        let output = camera.photoOutput
        let queue = camera.sessionQueue
        let lens = "\(caps.lensName) · Night x\(frames)"
        let saveToPhotos = settings.saveToPhotos

        isRunning = true
        progress = 0
        statusText = "Capturing frame 1 of \(frames)"
        message = nil
        UIApplication.shared.isIdleTimerDisabled = true

        task = Task { [weak self] in
            guard let self = self else { return }
            await self.run(frames: frames, options: options, output: output, queue: queue,
                           lens: lens, saveToPhotos: saveToPhotos, store: store)
        }
    }

    private func run(frames: Int, options: NightOptions, output: AVCapturePhotoOutput,
                     queue: DispatchQueue, lens: String, saveToPhotos: Bool,
                     store: CaptureStore) async {
        var captured: [Data] = []
        do {
            for i in 0..<frames {
                try Task.checkCancellation()
                setStatus("Capturing frame \(i + 1) of \(frames)", progress: 0.6 * Double(i) / Double(frames))
                let frame = try await FrameGrabber.grab(output: output, queue: queue)
                captured.append(frame)
            }
            try Task.checkCancellation()
            setStatus("Aligning and stacking...", progress: 0.6)

            let result = try NightProcessor.process(frames: captured, options: options) { [weak self] fraction, text in
                self?.setStatus(text, progress: 0.6 + 0.4 * fraction)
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
            if result.rejected > 0 {
                note += " \(result.rejected) frame(s) were dropped because they could not be aligned (too much movement)."
            }
            if result.flat > 0 {
                note += " The scene had little detail to align on in \(result.flat) frame(s), so they were averaged without shifting."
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

    private func setStatus(_ text: String, progress value: Double) {
        DispatchQueue.main.async {
            self.statusText = text
            self.progress = min(max(value, 0), 1)
        }
    }

    private func finish(note: String) {
        DispatchQueue.main.async {
            self.isRunning = false
            self.statusText = nil
            self.progress = 0
            self.message = note
            self.task = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
