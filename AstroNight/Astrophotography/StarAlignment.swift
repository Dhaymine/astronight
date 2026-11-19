import CoreImage
import Foundation

struct SkyCrop: Equatable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

enum AstroAlignError: LocalizedError {
    case cannotRead(String)

    var errorDescription: String? {
        switch self {
        case .cannotRead(let name): return "The frame \(name) could not be read."
        }
    }
}

enum StarAlignment {
    /// The area (in output pixels, after dividing by `divisor`) that every aligned frame covers.
    static func validCrop(transforms: [SkyTransform], width: Int, height: Int, divisor: Int) -> SkyCrop? {
        let w = Double(width)
        let h = Double(height)
        var left = 0.0
        var top = 0.0
        var right = w
        var bottom = h
        for t in transforms {
            let c0 = t.apply(0, 0)
            let c1 = t.apply(w, 0)
            let c2 = t.apply(w, h)
            let c3 = t.apply(0, h)
            left = max(left, max(c0.x, c3.x))
            right = min(right, min(c1.x, c2.x))
            top = max(top, max(c0.y, c1.y))
            bottom = min(bottom, min(c2.y, c3.y))
        }
        let d = max(divisor, 1)
        let x0 = (Int(left.rounded(.up)) + 3 + d - 1) / d
        let y0 = (Int(top.rounded(.up)) + 3 + d - 1) / d
        let x1 = (Int(right.rounded(.down)) - 3) / d
        let y1 = (Int(bottom.rounded(.down)) - 3) / d
        guard x1 - x0 > 64, y1 - y0 > 64 else { return nil }
        return SkyCrop(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Core Image has its origin at the bottom-left, star coordinates at the top-left.
    static func ciTransform(_ t: SkyTransform, height: Int) -> CGAffineTransform {
        let h = Double(height)
        return CGAffineTransform(a: CGFloat(t.a), b: CGFloat(-t.b),
                                 c: CGFloat(t.b), d: CGFloat(t.a),
                                 tx: CGFloat(t.tx - t.b * h),
                                 ty: CGFloat(h - t.a * h - t.ty))
    }

    /// Renders the aligned frame, cropped to `crop`, as RGBA8 into `buffer`.
    /// `imageHeight` is the full-resolution height. With `divisor` 2 the output is half size.
    static func render(url: URL, transform: SkyTransform, crop: SkyCrop, imageHeight: Int, divisor: Int,
                       context: CIContext, colorSpace: CGColorSpace,
                       into buffer: UnsafeMutableRawPointer) throws {
        guard let source = CIImage(contentsOf: url, options: [.applyOrientationProperty: false]) else {
            throw AstroAlignError.cannotRead(url.lastPathComponent)
        }
        var moved = source.transformed(by: ciTransform(transform, height: imageHeight))
        let d = Double(max(divisor, 1))
        if divisor > 1 {
            moved = moved.transformed(by: CGAffineTransform(scaleX: 1.0 / d, y: 1.0 / d))
        }
        let scaledHeight = Double(imageHeight) / d
        let rect = CGRect(x: Double(crop.x),
                          y: scaledHeight - Double(crop.y + crop.height),
                          width: Double(crop.width),
                          height: Double(crop.height))
        context.render(moved, toBitmap: buffer, rowBytes: crop.width * 4,
                       bounds: rect, format: .RGBA8, colorSpace: colorSpace)
    }
}
