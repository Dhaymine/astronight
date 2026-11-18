import CoreImage
import Foundation
import ImageIO
import Photos

enum ExportFormat: String, CaseIterable, Identifiable {
    case jpeg, heif, tiff, png, dng

    var id: String { rawValue }

    var title: String {
        switch self {
        case .jpeg: return "JPEG"
        case .heif: return "HEIF"
        case .tiff: return "TIFF"
        case .png: return "PNG"
        case .dng: return "DNG"
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .heif: return "heic"
        case .tiff: return "tif"
        case .png: return "png"
        case .dng: return "dng"
        }
    }

    var typeIdentifier: String {
        switch self {
        case .jpeg: return "public.jpeg"
        case .heif: return "public.heic"
        case .tiff: return "public.tiff"
        case .png: return "public.png"
        case .dng: return "com.adobe.raw-image"
        }
    }

    var usesQuality: Bool { self == .jpeg || self == .heif }
}

enum ExportPlan {
    case copyOriginal(CaptureFile)
    case convert(source: CaptureFile)
}

struct ExportResult {
    let url: URL
    let converted: Bool
    let note: String
}

enum ExportError: LocalizedError {
    case noSource, decodeFailed, encodeFailed

    var errorDescription: String? {
        switch self {
        case .noSource: return "This capture has no source file for that format. DNG export needs a RAW original."
        case .decodeFailed: return "The source image could not be read."
        case .encodeFailed: return "The image could not be written in that format."
        }
    }
}

enum ImageExporter {
    static var heicEncoderAvailable: Bool {
        let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return types.contains("public.heic")
    }

    static func isAvailable(_ format: ExportFormat, for record: CaptureRecord) -> Bool {
        switch format {
        case .dng: return record.hasRaw
        case .heif: return heicEncoderAvailable
        default: return true
        }
    }

    static func plan(for format: ExportFormat, record: CaptureRecord) -> ExportPlan? {
        switch format {
        case .dng:
            if let raw = record.rawFile { return .copyOriginal(raw) }
            return nil
        case .jpeg:
            if let p = record.processedFile, p.kind == .jpeg { return .copyOriginal(p) }
        case .heif:
            if let p = record.processedFile, p.kind == .heif { return .copyOriginal(p) }
        default:
            break
        }
        if let source = record.processedFile ?? record.rawFile { return .convert(source: source) }
        return nil
    }

    static func estimatedBytes(for format: ExportFormat, record: CaptureRecord, quality: Double) -> Double {
        if let p = plan(for: format, record: record), case .copyOriginal(let file) = p {
            return Double(file.bytes)
        }
        let size = PhotoSize(width: record.width, height: record.height)
        switch format {
        case .jpeg: return SizeEstimator.jpegBytes(size, quality: quality)
        case .heif: return SizeEstimator.heifBytes(size, quality: quality)
        case .tiff: return SizeEstimator.tiffBytes(size)
        case .png: return SizeEstimator.pngBytes(size)
        case .dng: return Double(record.rawFile?.bytes ?? 0)
        }
    }

    static func describe(_ format: ExportFormat, record: CaptureRecord) -> String {
        guard let plan = plan(for: format, record: record) else { return "Not available for this capture." }
        switch plan {
        case .copyOriginal(let file):
            return "Native file: the original \(file.kind.label) is copied unchanged."
        case .convert(let source):
            return "Converted export: rendered from the \(source.kind.label) original. The original stays untouched."
        }
    }

    /// Run on a background thread.
    static func export(record: CaptureRecord, store: CaptureStore,
                       format: ExportFormat, quality: Double) throws -> ExportResult {
        guard let plan = plan(for: format, record: record) else { throw ExportError.noSource }
        let dir = try exportDirectory()
        let out = dir.appendingPathComponent("AstroNight-\(record.id).\(format.fileExtension)")
        try? FileManager.default.removeItem(at: out)

        switch plan {
        case .copyOriginal(let file):
            try FileManager.default.copyItem(at: store.url(for: file, in: record), to: out)
            return ExportResult(url: out, converted: false,
                                note: "Original \(file.kind.label) file, copied unchanged.")
        case .convert(let source):
            try render(from: store.url(for: source, in: record), isRaw: source.isRaw,
                       to: out, format: format, quality: quality)
            return ExportResult(url: out, converted: true,
                                note: "Converted from the \(source.kind.label) original. The original is untouched.")
        }
    }

    private static func render(from src: URL, isRaw: Bool, to out: URL,
                               format: ExportFormat, quality: Double) throws {
        try autoreleasepool {
            let image: CIImage
            if isRaw {
                guard let filter = CIFilter(imageURL: src, options: nil),
                      let developed = filter.outputImage else { throw ExportError.decodeFailed }
                image = developed
            } else {
                guard let loaded = CIImage(contentsOf: src, options: [.applyOrientationProperty: true]) else {
                    throw ExportError.decodeFailed
                }
                image = loaded
            }

            let context = CIContext(options: [.cacheIntermediates: false])
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let cg = context.createCGImage(image, from: image.extent,
                                                 format: .RGBA8, colorSpace: colorSpace) else {
                throw ExportError.encodeFailed
            }

            var props: [String: Any] = [:]
            if let source = CGImageSourceCreateWithURL(src as CFURL, nil),
               let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
                if let exif = all[kCGImagePropertyExifDictionary as String] {
                    props[kCGImagePropertyExifDictionary as String] = exif
                }
                if var tiff = all[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
                    tiff[kCGImagePropertyTIFFOrientation as String] = 1
                    props[kCGImagePropertyTIFFDictionary as String] = tiff
                }
                if let gps = all[kCGImagePropertyGPSDictionary as String] {
                    props[kCGImagePropertyGPSDictionary as String] = gps
                }
            }
            props[kCGImagePropertyOrientation as String] = 1
            if format.usesQuality {
                props[kCGImageDestinationLossyCompressionQuality as String] = quality
            }

            guard let dest = CGImageDestinationCreateWithURL(out as CFURL,
                                                             format.typeIdentifier as CFString, 1, nil) else {
                throw ExportError.encodeFailed
            }
            CGImageDestinationAddImage(dest, cg, props as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw ExportError.encodeFailed }
        }
    }

    private static func exportDirectory() throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("AstroNightExport", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
            let cutoff = Date().addingTimeInterval(-86_400)
            for item in items {
                if let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                   modified < cutoff {
                    try? fm.removeItem(at: item)
                }
            }
        }
        return dir
    }
}

enum PhotoSaveError: LocalizedError {
    case denied

    var errorDescription: String? {
        switch self {
        case .denied: return "Photo library access is turned off. Enable it in Settings."
        }
    }
}

enum PhotoLibrarySaver {
    /// Saves files as one asset. Put the processed file first and the RAW file last.
    static func save(files: [(url: URL, isRaw: Bool)],
                     completion: @escaping (Result<Void, Error>) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                completion(.failure(PhotoSaveError.denied))
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                for (index, file) in files.enumerated() {
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = false
                    if file.isRaw { options.uniformTypeIdentifier = "com.adobe.raw-image" }
                    let type: PHAssetResourceType = (file.isRaw && index > 0) ? .alternatePhoto : .photo
                    request.addResource(with: type, fileURL: file.url, options: options)
                }
            }, completionHandler: { success, error in
                if success {
                    completion(.success(()))
                } else {
                    completion(.failure(error ?? PhotoSaveError.denied))
                }
            })
        }
    }
}
