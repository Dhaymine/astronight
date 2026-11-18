import CoreImage
import Foundation
import ImageIO

struct NightOptions {
    var shadowLift: Double
    var denoise: Bool
    var maxLongSide: Int = 4032
    var jpegQuality: Double = 0.92
}

struct NightResult {
    let jpeg: Data
    let width: Int
    let height: Int
    let framesUsed: Int
    let framesTotal: Int
    let rejected: Int
    let flat: Int
    let iso: Double?
    let shutter: Double?
}

enum NightError: LocalizedError {
    case noFrames, decodeFailed, renderFailed

    var errorDescription: String? {
        switch self {
        case .noFrames: return "No frames were captured."
        case .decodeFailed: return "The first frame could not be read."
        case .renderFailed: return "The stacked image could not be rendered."
        }
    }
}

private struct DecodedFrame {
    let pixels: [UInt8]
    let width: Int
    let height: Int
    let properties: [String: Any]
}

private struct StackOutput {
    var data16: [UInt16]
    let width: Int
    let height: Int
    let used: Int
    let rejected: Int
    let flat: Int
    let properties: [String: Any]
}

/// Sums aligned frames in 16-bit integers and averages them at the end.
private final class FrameStack {
    let width: Int
    let height: Int
    var sum: [UInt16]
    var count = 0

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        sum = [UInt16](repeating: 0, count: width * height * 4)
    }

    /// Destination pixel (x, y) receives source pixel (x + dx, y + dy).
    func add(_ rgba: [UInt8], dx: Int, dy: Int) {
        let yStart = max(0, -dy)
        let yEnd = min(height, height - dy)
        let xStart = max(0, -dx)
        let xEnd = min(width, width - dx)
        guard yEnd > yStart, xEnd > xStart else { return }
        let n = (xEnd - xStart) * 4
        let w = width
        rgba.withUnsafeBufferPointer { src in
            sum.withUnsafeMutableBufferPointer { dst in
                for y in yStart..<yEnd {
                    var d = (y * w + xStart) * 4
                    var s = ((y + dy) * w + xStart + dx) * 4
                    for _ in 0..<n {
                        dst[d] &+= UInt16(src[s])
                        d += 1
                        s += 1
                    }
                }
            }
        }
        count += 1
    }

    /// Average of the valid area as 16-bit RGBA (alpha forced to opaque).
    func averaged(x0: Int, y0: Int, cropWidth: Int, cropHeight: Int) -> [UInt16] {
        var out = [UInt16](repeating: 0, count: cropWidth * cropHeight * 4)
        let c = UInt32(max(count, 1))
        let w = width
        sum.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<cropHeight {
                    var s = ((y0 + y) * w + x0) * 4
                    var d = y * cropWidth * 4
                    for _ in 0..<cropWidth {
                        dst[d] = UInt16((UInt32(src[s]) * 257 + c / 2) / c)
                        dst[d + 1] = UInt16((UInt32(src[s + 1]) * 257 + c / 2) / c)
                        dst[d + 2] = UInt16((UInt32(src[s + 2]) * 257 + c / 2) / c)
                        dst[d + 3] = 65535
                        s += 4
                        d += 4
                    }
                }
            }
        }
        return out
    }
}

enum NightProcessor {
    /// Blocking. Call from a background task. Checks for cancellation between frames.
    static func process(frames: [Data], options: NightOptions,
                        progress: (Double, String) -> Void) throws -> NightResult {
        guard !frames.isEmpty else { throw NightError.noFrames }

        var stacked = try stackFrames(frames, options: options, progress: progress)
        try Task.checkCancellation()
        progress(0.75, "Finishing image...")

        let cw = stacked.width
        let ch = stacked.height
        let bytes = stacked.data16.withUnsafeBufferPointer { Data(buffer: $0) }
        stacked.data16.removeAll()

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { throw NightError.renderFailed }
        let base = CIImage(bitmapData: bytes, bytesPerRow: cw * 8,
                           size: CGSize(width: cw, height: ch),
                           format: .RGBA16, colorSpace: colorSpace)
        let finished = NoiseReducer.finish(base, shadowLift: options.shadowLift, denoise: options.denoise)

        let context = CIContext(options: [.cacheIntermediates: false])
        guard let cg = context.createCGImage(finished, from: base.extent,
                                             format: .RGBA8, colorSpace: colorSpace) else {
            throw NightError.renderFailed
        }
        try Task.checkCancellation()
        progress(0.92, "Encoding JPEG...")

        let props = stacked.properties
        var out: [String: Any] = [:]
        var iso: Double?
        var shutter: Double?
        if let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            var e = exif
            e[kCGImagePropertyExifPixelXDimension as String] = cw
            e[kCGImagePropertyExifPixelYDimension as String] = ch
            out[kCGImagePropertyExifDictionary as String] = e
            iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue
            shutter = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary as String] {
            out[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        if let gps = props[kCGImagePropertyGPSDictionary as String] {
            out[kCGImagePropertyGPSDictionary as String] = gps
        }
        if let orientation = props[kCGImagePropertyOrientation as String] {
            out[kCGImagePropertyOrientation as String] = orientation
        }
        out[kCGImageDestinationLossyCompressionQuality as String] = options.jpegQuality

        let mutable = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(mutable, "public.jpeg" as CFString, 1, nil) else {
            throw NightError.renderFailed
        }
        CGImageDestinationAddImage(destination, cg, out as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw NightError.renderFailed }

        return NightResult(
            jpeg: mutable as Data, width: cw, height: ch,
            framesUsed: stacked.used, framesTotal: frames.count,
            rejected: stacked.rejected, flat: stacked.flat,
            iso: iso, shutter: shutter
        )
    }

    // MARK: Stacking

    /// Kept separate so the big sum buffer is released before rendering starts.
    private static func stackFrames(_ frames: [Data], options: NightOptions,
                                    progress: (Double, String) -> Void) throws -> StackOutput {
        progress(0, "Preparing reference frame...")
        guard let ref = decode(frames[0], maxLongSide: options.maxLongSide) else {
            throw NightError.decodeFailed
        }
        let refPyramid = FrameAligner.pyramid(
            FrameAligner.gray(fromRGBA: ref.pixels, width: ref.width, height: ref.height)
        )
        let stack = FrameStack(width: ref.width, height: ref.height)
        stack.add(ref.pixels, dx: 0, dy: 0)

        var shifts: [(Int, Int)] = [(0, 0)]
        var rejected = 0
        var flat = 0
        let maxShift = Int(Double(max(ref.width, ref.height)) * 0.08)

        for index in 1..<frames.count {
            try autoreleasepool {
                try Task.checkCancellation()
                progress(0.7 * Double(index) / Double(frames.count),
                         "Aligning frame \(index + 1) of \(frames.count)...")

                guard let frame = decode(frames[index], maxLongSide: options.maxLongSide),
                      frame.width == ref.width, frame.height == ref.height else {
                    rejected += 1
                    return
                }
                let pyramid = FrameAligner.pyramid(
                    FrameAligner.gray(fromRGBA: frame.pixels, width: frame.width, height: frame.height)
                )
                let estimate = FrameAligner.estimate(reference: refPyramid, frame: pyramid)
                guard estimate.reliable else {
                    rejected += 1
                    return
                }
                var dx = estimate.dx
                var dy = estimate.dy
                if estimate.confidence < 0.04 {
                    // Not enough detail to align on (for example a nearly black scene).
                    flat += 1
                    dx = 0
                    dy = 0
                }
                if abs(dx) > maxShift || abs(dy) > maxShift {
                    rejected += 1
                    return
                }
                stack.add(frame.pixels, dx: dx, dy: dy)
                shifts.append((dx, dy))
            }
        }

        // Crop to the area covered by every used frame, so no invalid borders remain.
        let x0 = shifts.map { max(0, -$0.0) }.max() ?? 0
        let x1 = ref.width - (shifts.map { max(0, $0.0) }.max() ?? 0)
        let y0 = shifts.map { max(0, -$0.1) }.max() ?? 0
        let y1 = ref.height - (shifts.map { max(0, $0.1) }.max() ?? 0)
        let cw = x1 - x0
        let ch = y1 - y0
        guard cw > 16, ch > 16 else { throw NightError.renderFailed }

        let data16 = stack.averaged(x0: x0, y0: y0, cropWidth: cw, cropHeight: ch)
        return StackOutput(data16: data16, width: cw, height: ch, used: stack.count,
                           rejected: rejected, flat: flat, properties: ref.properties)
    }

    // MARK: Decoding

    private static func decode(_ data: Data, maxLongSide: Int) -> DecodedFrame? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        let nativeW = (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? 0
        let nativeH = (props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? 0

        let image: CGImage?
        if max(nativeW, nativeH) > maxLongSide {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: false,
                kCGImageSourceThumbnailMaxPixelSize: maxLongSide,
                kCGImageSourceShouldCacheImmediately: false
            ]
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let cg = image, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        let w = cg.width
        let h = cg.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        return DecodedFrame(pixels: pixels, width: w, height: h, properties: props)
    }
}
