import CoreImage
import Foundation

struct CropRect: Equatable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

enum AlignmentError: LocalizedError {
    case cannotRead(String)

    var errorDescription: String? {
        switch self {
        case .cannotRead(let name): return "The frame \(name) could not be read."
        }
    }
}

enum StarAlignment {
    /// The area of the reference image that every aligned frame covers (no invalid borders).
    static func validCrop(transforms: [SimilarityTransform], width: Int, height: Int) -> CropRect? {
        let w = Double(width)
        let h = Double(height)
        var left = 0.0
        var top = 0.0
        var right = w
        var bottom = h
        for t in transforms {
            let c0 = t.apply(x: 0, y: 0)
            let c1 = t.apply(x: w, y: 0)
            let c2 = t.apply(x: w, y: h)
            let c3 = t.apply(x: 0, y: h)
            left = max(left, max(c0.x, c3.x))
            right = min(right, min(c1.x, c2.x))
            top = max(top, max(c0.y, c1.y))
            bottom = min(bottom, min(c2.y, c3.y))
        }
        let x0 = Int(left.rounded(.up)) + 2
        let y0 = Int(top.rounded(.up)) + 2
        let x1 = Int(right.rounded(.down)) - 2
        let y1 = Int(bottom.rounded(.down)) - 2
        guard x1 - x0 > 64, y1 - y0 > 64 else { return nil }
        return CropRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Core Image has its origin at the bottom-left, star coordinates at the top-left.
    /// Half-pixel offsets between the two conventions are ignored (a few hundredths of a pixel at small angles).
    static func ciTransform(_ t: SimilarityTransform, height: Int) -> CGAffineTransform {
        let h = Double(height)
        return CGAffineTransform(a: CGFloat(t.a), b: CGFloat(-t.b),
                                 c: CGFloat(t.b), d: CGFloat(t.a),
                                 tx: CGFloat(t.tx - t.b * h),
                                 ty: CGFloat(h - t.a * h - t.ty))
    }

    /// Renders the aligned frame, cropped to `crop`, as RGBA8 into `buffer`.
    static func render(url: URL, transform: SimilarityTransform, crop: CropRect, imageHeight: Int,
                       context: CIContext, colorSpace: CGColorSpace,
                       into buffer: UnsafeMutableRawPointer) throws {
        guard let source = CIImage(contentsOf: url, options: [.applyOrientationProperty: false]) else {
            throw AlignmentError.cannotRead(url.lastPathComponent)
        }
        let moved = source.transformed(by: ciTransform(transform, height: imageHeight))
        let rect = CGRect(x: crop.x, y: imageHeight - crop.y - crop.height,
                          width: crop.width, height: crop.height)
        context.render(moved, toBitmap: buffer, rowBytes: crop.width * 4,
                       bounds: rect, format: .RGBA8, colorSpace: colorSpace)
    }
}
