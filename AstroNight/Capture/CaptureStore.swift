import Foundation
import ImageIO
import UIKit

struct CaptureFile: Codable, Hashable {
    enum Kind: String, Codable {
        case raw, jpeg, heif

        var label: String {
            switch self {
            case .raw: return "RAW (DNG)"
            case .jpeg: return "JPEG"
            case .heif: return "HEIF"
            }
        }
    }

    let name: String
    let kind: Kind
    let bytes: Int64

    var isRaw: Bool { kind == .raw }
}

struct CaptureRecord: Codable, Identifiable, Hashable {
    let id: String
    let date: Date
    let format: CaptureFormat
    let files: [CaptureFile]
    let width: Int
    let height: Int
    let lens: String
    let iso: Double?
    let shutter: Double?
    var savedToPhotos: Bool
    /// Lens model and focal length written by the camera into the photo (EXIF). Older captures have none.
    var lensDetail: String? = nil

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    var rawFile: CaptureFile? { files.first { $0.kind == .raw } }
    var processedFile: CaptureFile? { files.first { $0.kind != .raw } }
    var previewFile: CaptureFile? { processedFile ?? rawFile }
    var hasRaw: Bool { rawFile != nil }
}

struct CaptureDraft {
    let format: CaptureFormat
    let rawData: Data?
    let processedData: Data?
    let processedKind: CaptureFile.Kind?
    let width: Int
    let height: Int
    let lens: String
    let iso: Double?
    let shutter: Double?
    var lensDetail: String? = nil
}

/// Originals live in Documents/Captures/<id>/ and are never modified after saving.
final class CaptureStore: ObservableObject {
    @Published private(set) var records: [CaptureRecord] = []

    private let root: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("Captures", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
    }

    var totalBytes: Int64 { records.reduce(0) { $0 + $1.totalBytes } }

    func folder(for record: CaptureRecord) -> URL {
        root.appendingPathComponent(record.id, isDirectory: true)
    }

    func url(for file: CaptureFile, in record: CaptureRecord) -> URL {
        folder(for: record).appendingPathComponent(file.name)
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted]
        return e
    }

    func reload() {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        var found: [CaptureRecord] = []
        for dir in dirs {
            let json = dir.appendingPathComponent("capture.json")
            if let data = try? Data(contentsOf: json),
               let record = try? CaptureStore.decoder().decode(CaptureRecord.self, from: data) {
                found.append(record)
            }
        }
        records = found.sorted { $0.date > $1.date }
    }

    /// Safe to call from a background thread. Writes the files and returns the record.
    func write(_ draft: CaptureDraft) throws -> CaptureRecord {
        let date = Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let id = formatter.string(from: date) + "-" + String(format: "%04x", Int.random(in: 0..<65536))
        let dir = root.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var files: [CaptureFile] = []
        if let raw = draft.rawData {
            let name = "IMG.dng"
            try raw.write(to: dir.appendingPathComponent(name), options: .atomic)
            files.append(CaptureFile(name: name, kind: .raw, bytes: Int64(raw.count)))
        }
        if let data = draft.processedData, let kind = draft.processedKind {
            let name = kind == .heif ? "IMG.heic" : "IMG.jpg"
            try data.write(to: dir.appendingPathComponent(name), options: .atomic)
            files.append(CaptureFile(name: name, kind: kind, bytes: Int64(data.count)))
        }

        let record = CaptureRecord(
            id: id, date: date, format: draft.format, files: files,
            width: draft.width, height: draft.height, lens: draft.lens,
            iso: draft.iso, shutter: draft.shutter, savedToPhotos: false,
            lensDetail: draft.lensDetail
        )
        let json = try CaptureStore.encoder().encode(record)
        try json.write(to: dir.appendingPathComponent("capture.json"), options: .atomic)
        return record
    }

    // Main thread
    func insert(_ record: CaptureRecord) {
        records.insert(record, at: 0)
    }

    // Main thread
    func update(_ record: CaptureRecord) {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        }
        if let json = try? CaptureStore.encoder().encode(record) {
            try? json.write(to: folder(for: record).appendingPathComponent("capture.json"), options: .atomic)
        }
    }

    // Main thread
    func delete(_ record: CaptureRecord) {
        try? FileManager.default.removeItem(at: folder(for: record))
        records.removeAll { $0.id == record.id }
    }
}

enum Thumbnails {
    private static let cache = NSCache<NSString, UIImage>()

    static func image(url: URL, maxPixel: Int) -> UIImage? {
        let key = "\(url.path)#\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        cache.setObject(image, forKey: key)
        return image
    }
}
