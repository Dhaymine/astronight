import AVFoundation
import Photos
import UIKit

enum CaptureError: LocalizedError {
    case noData

    var errorDescription: String? {
        switch self {
        case .noData: return "The camera returned no image data."
        }
    }
}

/// Collects the pieces of one capture (RAW and/or processed) until iOS says it is finished.
final class PhotoCaptureProcessor: NSObject, AVCapturePhotoCaptureDelegate {
    let uniqueID: Int64
    let format: CaptureFormat
    let lens: String
    let saveToPhotos: Bool

    private(set) var rawData: Data?
    private(set) var processedData: Data?
    private(set) var metadata: [String: Any] = [:]
    private(set) var dimensions: CMVideoDimensions?
    private(set) var firstError: Error?
    private let onFinish: (PhotoCaptureProcessor) -> Void

    init(uniqueID: Int64, format: CaptureFormat, lens: String, saveToPhotos: Bool,
         onFinish: @escaping (PhotoCaptureProcessor) -> Void) {
        self.uniqueID = uniqueID
        self.format = format
        self.lens = lens
        self.saveToPhotos = saveToPhotos
        self.onFinish = onFinish
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error = error {
            if firstError == nil { firstError = error }
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            if firstError == nil { firstError = CaptureError.noData }
            return
        }
        if photo.isRawPhoto {
            rawData = data
        } else {
            processedData = data
        }
        if metadata.isEmpty { metadata = photo.metadata }
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        if let error = error, firstError == nil { firstError = error }
        dimensions = resolvedSettings.photoDimensions
        onFinish(self)
    }
}

final class CaptureManager: ObservableObject {
    @Published private(set) var isCapturing = false
    @Published private(set) var statusText: String?
    @Published private(set) var lastRecord: CaptureRecord?
    @Published var message: String?

    private var processors: [Int64: PhotoCaptureProcessor] = [:]
    private let lock = NSLock()

    func capture(camera: CameraManager, settings: CaptureSettings, store: CaptureStore) {
        guard !isCapturing else { return }
        guard let caps = camera.capabilities else {
            message = "The camera is not ready yet."
            return
        }
        let format = settings.format
        guard format.isAvailable(in: caps) else {
            message = "\(format.title) is not available on the \(caps.lensName) lens. Choose another format."
            return
        }

        let quality = settings.quality
        let output = camera.photoOutput
        let rawType = caps.rawPixelFormat

        // The quality value must live inside AVVideoCompressionPropertiesKey.
        // Putting AVVideoQualityKey directly in the format dictionary is rejected by iOS.
        func processedFormat(_ codec: AVVideoCodecType) -> [String: Any] {
            return [
                AVVideoCodecKey: codec,
                AVVideoCompressionPropertiesKey: [AVVideoQualityKey: quality]
            ]
        }

        let photoSettings: AVCapturePhotoSettings
        switch format {
        case .jpeg:
            photoSettings = AVCapturePhotoSettings(format: processedFormat(.jpeg))
        case .heif:
            photoSettings = AVCapturePhotoSettings(format: processedFormat(.hevc))
        case .raw:
            photoSettings = AVCapturePhotoSettings(rawPixelFormatType: rawType)
        case .rawJpeg:
            photoSettings = AVCapturePhotoSettings(
                rawPixelFormatType: rawType,
                processedFormat: processedFormat(.jpeg)
            )
        }

        // Keep processing light. Phase 4 adds multi-frame quality modes.
        photoSettings.photoQualityPrioritization = .speed

        if caps.photoSizes.count > 1 {
            var chosen = caps.photoSizes.last
            if let r = settings.resolution, caps.photoSizes.contains(r) { chosen = r }
            if let c = chosen {
                photoSettings.maxPhotoDimensions = CMVideoDimensions(width: Int32(c.width), height: Int32(c.height))
            }
        }

        let processor = PhotoCaptureProcessor(
            uniqueID: photoSettings.uniqueID,
            format: format,
            lens: caps.lensName,
            saveToPhotos: settings.saveToPhotos
        ) { [weak self] finished in
            self?.handleFinished(finished, store: store)
        }

        lock.lock()
        processors[photoSettings.uniqueID] = processor
        lock.unlock()

        isCapturing = true
        statusText = "Capturing..."
        message = nil

        camera.sessionQueue.async {
            output.capturePhoto(with: photoSettings, delegate: processor)
        }
    }

    private func handleFinished(_ p: PhotoCaptureProcessor, store: CaptureStore) {
        lock.lock()
        processors[p.uniqueID] = nil
        lock.unlock()

        if p.rawData == nil && p.processedData == nil {
            let text = p.firstError?.localizedDescription ?? "No image data was returned."
            DispatchQueue.main.async {
                self.isCapturing = false
                self.statusText = nil
                self.message = "Capture failed: \(text)"
            }
            return
        }

        DispatchQueue.main.async { self.statusText = "Saving..." }

        DispatchQueue.global(qos: .userInitiated).async {
            let meta = p.metadata
            let exif = meta[kCGImagePropertyExifDictionary as String] as? [String: Any]
            let iso = (exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue
            let shutter = (exif?[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue
            var width = Int(p.dimensions?.width ?? 0)
            var height = Int(p.dimensions?.height ?? 0)
            if width == 0 { width = (meta[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? 0 }
            if height == 0 { height = (meta[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? 0 }

            // What the camera itself wrote into the photo: proof of which lens took it.
            var detailParts: [String] = []
            if let model = exif?[kCGImagePropertyExifLensModel as String] as? String { detailParts.append(model) }
            if let focal = (exif?[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? NSNumber)?.doubleValue {
                detailParts.append(String(format: "%.0f mm equiv.", focal))
            }
            let draft = CaptureDraft(
                format: p.format, rawData: p.rawData, processedData: p.processedData,
                processedKind: p.format.processedKind,
                width: width, height: height, lens: p.lens, iso: iso, shutter: shutter,
                lensDetail: detailParts.isEmpty ? nil : detailParts.joined(separator: " · ")
            )

            var warning: String?
            if p.format.includesRaw && p.rawData == nil {
                warning = "The RAW (DNG) data was not delivered. Only the processed image was saved."
            } else if p.format.usesProcessed && p.processedData == nil {
                warning = "The processed image was not delivered. Only the RAW (DNG) file was saved."
            }

            do {
                let record = try store.write(draft)
                DispatchQueue.main.async {
                    store.insert(record)
                    self.lastRecord = record
                    self.isCapturing = false
                    self.statusText = nil
                    if let warning = warning { self.message = warning }
                }
                if p.saveToPhotos {
                    self.saveCopyToPhotos(record, store: store)
                }
            } catch {
                let text = error.localizedDescription
                DispatchQueue.main.async {
                    self.isCapturing = false
                    self.statusText = nil
                    self.message = "Could not save the photo: \(text)"
                }
            }
        }
    }

    private func saveCopyToPhotos(_ record: CaptureRecord, store: CaptureStore) {
        let ordered = record.files.sorted { !$0.isRaw && $1.isRaw }
        let items = ordered.map { (url: store.url(for: $0, in: record), isRaw: $0.isRaw) }
        PhotoLibrarySaver.save(files: items) { result in
            DispatchQueue.main.async {
                switch result {
                case .success:
                    var updated = record
                    updated.savedToPhotos = true
                    store.update(updated)
                    if self.lastRecord?.id == updated.id { self.lastRecord = updated }
                case .failure(let error):
                    self.message = "Saved inside AstroNight, but not in Photos: \(error.localizedDescription)"
                }
            }
        }
    }
}
