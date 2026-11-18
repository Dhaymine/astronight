import AVFoundation
import Foundation

struct PhotoSize: Hashable, Codable, Identifiable {
    let width: Int
    let height: Int

    var id: String { "\(width)x\(height)" }
    var pixels: Double { Double(width) * Double(height) }
    var label: String {
        String(format: "%d x %d (%.0f MP)", width, height, pixels / 1_000_000)
    }
}

/// Native capture formats (what the camera hardware and iOS actually produce).
enum CaptureFormat: String, CaseIterable, Identifiable, Codable {
    case jpeg, heif, raw, rawJpeg

    var id: String { rawValue }

    var title: String {
        switch self {
        case .jpeg: return "JPEG"
        case .heif: return "HEIF"
        case .raw: return "RAW (DNG)"
        case .rawJpeg: return "RAW + JPEG"
        }
    }

    var detail: String {
        switch self {
        case .jpeg: return "Processed by iOS. Opens everywhere."
        case .heif: return "Processed by iOS. About half the size of JPEG."
        case .raw: return "Unprocessed sensor data saved as DNG. Best for editing."
        case .rawJpeg: return "A DNG plus a processed JPEG of the same shot."
        }
    }

    var includesRaw: Bool { self == .raw || self == .rawJpeg }
    var usesProcessed: Bool { self != .raw }

    var processedKind: CaptureFile.Kind? {
        switch self {
        case .jpeg, .rawJpeg: return .jpeg
        case .heif: return .heif
        case .raw: return nil
        }
    }

    var processedCodec: AVVideoCodecType? {
        switch self {
        case .jpeg, .rawJpeg: return .jpeg
        case .heif: return .hevc
        case .raw: return nil
        }
    }

    func isAvailable(in caps: CameraCapabilities) -> Bool {
        switch self {
        case .jpeg: return caps.jpegAvailable
        case .heif: return caps.heifAvailable
        case .raw: return caps.rawAvailable
        case .rawJpeg: return caps.rawAvailable && caps.jpegAvailable
        }
    }

    func unavailableReason(in caps: CameraCapabilities) -> String {
        switch self {
        case .jpeg: return "JPEG capture is not available."
        case .heif: return "HEIF capture is not supported by this device."
        case .raw, .rawJpeg: return "The \(caps.lensName) lens does not offer RAW capture."
        }
    }
}

enum SizeEstimator {
    static func jpegBytes(_ size: PhotoSize, quality: Double) -> Double {
        size.pixels * (0.08 + 0.25 * quality * quality)
    }

    static func heifBytes(_ size: PhotoSize, quality: Double) -> Double {
        jpegBytes(size, quality: quality) * 0.5
    }

    static func rawBytes(_ size: PhotoSize) -> Double { size.pixels * 1.9 }
    static func tiffBytes(_ size: PhotoSize) -> Double { size.pixels * 3.0 }
    static func pngBytes(_ size: PhotoSize) -> Double { size.pixels * 3.0 * 0.65 }

    static func estimate(format: CaptureFormat, size: PhotoSize, quality: Double) -> Double {
        switch format {
        case .jpeg: return jpegBytes(size, quality: quality)
        case .heif: return heifBytes(size, quality: quality)
        case .raw: return rawBytes(size)
        case .rawJpeg: return rawBytes(size) + jpegBytes(size, quality: quality)
        }
    }

    static func text(_ bytes: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// Capture preferences, stored on the device.
final class CaptureSettings: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var format: CaptureFormat {
        didSet { defaults.set(format.rawValue, forKey: "capFormat") }
    }
    @Published var quality: Double {
        didSet { defaults.set(quality, forKey: "capQuality") }
    }
    @Published var saveToPhotos: Bool {
        didSet { defaults.set(saveToPhotos, forKey: "capSaveToPhotos") }
    }
    /// nil means "largest the lens offers".
    @Published var resolution: PhotoSize? {
        didSet {
            if let r = resolution {
                defaults.set("\(r.width)x\(r.height)", forKey: "capResolution")
            } else {
                defaults.removeObject(forKey: "capResolution")
            }
        }
    }

    init() {
        format = CaptureFormat(rawValue: defaults.string(forKey: "capFormat") ?? "") ?? .jpeg
        let q = defaults.double(forKey: "capQuality")
        quality = q > 0 ? min(max(q, 0.5), 1.0) : 0.9
        saveToPhotos = defaults.object(forKey: "capSaveToPhotos") as? Bool ?? true
        if let text = defaults.string(forKey: "capResolution") {
            let parts = text.split(separator: "x").compactMap { Int($0) }
            resolution = parts.count == 2 ? PhotoSize(width: parts[0], height: parts[1]) : nil
        } else {
            resolution = nil
        }
    }
}
