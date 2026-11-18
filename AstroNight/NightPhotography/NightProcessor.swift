import CoreGraphics
import CoreImage
import Foundation
import ImageIO

struct NightOptions {
    var shadowLift: Double
    var brightness: Double
    var sharpness: Double
    var noiseReduction: Double
    var maxLongSide: Int = 4032
    var jpegQuality: Double = 0.95
}

struct NightResult {
    let jpeg: Data
    let width: Int
    let height: Int
    let framesUsed: Int
    let framesTotal: Int
    let blurry: Int
    let rejected: Int
    let flat: Int
    let ghostPercent: Double
    let liftEV: Double
    let iso: Double?
    let shutter: Double?
}

enum NightError: LocalizedError {
    case noFrames, decodeFailed, renderFailed

    var errorDescription: String? {
        switch self {
        case .noFrames: return "No frames were captured."
        case .decodeFailed: return "The reference frame could not be read."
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
    let ghostPercent: Double
    let properties: [String: Any]
}

/// Sums aligned frames. A pixel that differs too much from the reference (a moving subject)
/// is skipped for that frame, so each pixel is averaged only over frames that agree with it.
private final class FrameStack {
    let width: Int
    let height: Int
    var sum: [UInt16]
    var counts: [UInt8]
    var added = 0

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        sum = [UInt16](repeating: 0, count: width * height * 4)
        counts = [UInt8](repeating: 0, count: width * height)
    }

    func addReference(_ rgba: [UInt8]) {
        let n = width * height
        rgba.withUnsafeBufferPointer { src in
            sum.withUnsafeMutableBufferPointer { acc in
                counts.withUnsafeMutableBufferPointer { cnt in
                    var i = 0
                    for p in 0..<n {
                        acc[i] = UInt16(src[i])
                        acc[i + 1] = UInt16(src[i + 1])
                        acc[i + 2] = UInt16(src[i + 2])
                        cnt[p] = 1
                        i += 4
                    }
                }
            }
        }
        added += 1
    }

    /// Destination pixel (x, y) receives source pixel (x + dx, y + dy).
    func add(_ frame: [UInt8], reference ref: [UInt8], dx: Int, dy: Int,
             threshold: Int) -> (candidates: Int, accepted: Int) {
        let yStart = max(0, -dy)
        let yEnd = min(height, height - dy)
        let xStart = max(0, -dx)
        let xEnd = min(width, width - dx)
        guard yEnd > yStart, xEnd > xStart else { return (0, 0) }
        let w = width
        var accepted = 0

        frame.withUnsafeBufferPointer { src in
            ref.withUnsafeBufferPointer { rf in
                sum.withUnsafeMutableBufferPointer { acc in
                    counts.withUnsafeMutableBufferPointer { cnt in
                        for y in yStart..<yEnd {
                            var d = y * w + xStart
                            var s = (y + dy) * w + xStart + dx
                            for _ in xStart..<xEnd {
                                let s4 = s * 4
                                let d4 = d * 4
                                let fr = Int(src[s4])
                                let fg = Int(src[s4 + 1])
                                let fb = Int(src[s4 + 2])
                                let rr = Int(rf[d4])
                                let rg = Int(rf[d4 + 1])
                                let rb = Int(rf[d4 + 2])
                                let lf = (fr * 77 + fg * 150 + fb * 29) >> 8
                                let lr = (rr * 77 + rg * 150 + rb * 29) >> 8
                                let diff = lf > lr ? lf - lr : lr - lf
                                if diff <= threshold + (lr >> 4) {
                                    acc[d4] &+= UInt16(fr)
                                    acc[d4 + 1] &+= UInt16(fg)
                                    acc[d4 + 2] &+= UInt16(fb)
                                    cnt[d] &+= 1
                                    accepted += 1
                                }
                                d += 1
                                s += 1
                            }
                        }
                    }
                }
            }
        }
        added += 1
        return ((xEnd - xStart) * (yEnd - yStart), accepted)
    }

    /// Average of the valid area as 16-bit RGBA (alpha forced to opaque).
    func averaged(x0: Int, y0: Int, cropWidth: Int, cropHeight: Int) -> [UInt16] {
        var out = [UInt16](repeating: 0, count: cropWidth * cropHeight * 4)
        let w = width
        sum.withUnsafeBufferPointer { src in
            counts.withUnsafeBufferPointer { cnt in
                out.withUnsafeMutableBufferPointer { dst in
                    for y in 0..<cropHeight {
                        var p = (y0 + y) * w + x0
                        var d = y * cropWidth * 4
                        for _ in 0..<cropWidth {
                            let c = UInt32(max(cnt[p], 1))
                            let s = p * 4
                            dst[d] = UInt16((UInt32(src[s]) * 257 + c / 2) / c)
                            dst[d + 1] = UInt16((UInt32(src[s + 1]) * 257 + c / 2) / c)
                            dst[d + 2] = UInt16((UInt32(src[s + 2]) * 257 + c / 2) / c)
                            dst[d + 3] = 65535
                            p += 1
                            d += 4
                        }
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

        progress(0, "Checking frame sharpness...")
        let ranking = try rankFrames(frames)

        var stacked = try stackFrames(frames, order: ranking.order, options: options, progress: progress)
        try Task.checkCancellation()

        progress(0.82, "Balancing brightness...")
        let curve = ToneMapper.makeCurve(data: stacked.data16, width: stacked.width, height: stacked.height,
                                         frames: stacked.used, strength: options.brightness)
        ToneMapper.apply(curve, to: &stacked.data16)
        try Task.checkCancellation()

        progress(0.88, "Finishing image...")
        let cw = stacked.width
        let ch = stacked.height
        let bytes = stacked.data16.withUnsafeBufferPointer { Data(buffer: $0) }
        stacked.data16.removeAll()

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { throw NightError.renderFailed }
        let base = CIImage(bitmapData: bytes, bytesPerRow: cw * 8,
                           size: CGSize(width: cw, height: ch),
                           format: .RGBA16, colorSpace: colorSpace)
        let finished = NoiseReducer.finish(base,
                                           shadowLift: options.shadowLift,
                                           noiseReduction: options.noiseReduction,
                                           sharpness: options.sharpness,
                                           saturation: curve.saturation)

        let context = CIContext(options: [.cacheIntermediates: false])
        guard let cg = context.createCGImage(finished, from: base.extent,
                                             format: .RGBA8, colorSpace: colorSpace) else {
            throw NightError.renderFailed
        }
        try Task.checkCancellation()
        progress(0.95, "Encoding JPEG...")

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
            blurry: ranking.blurry, rejected: stacked.rejected, flat: stacked.flat,
            ghostPercent: stacked.ghostPercent, liftEV: curve.liftEV,
            iso: iso, shutter: shutter
        )
    }

    // MARK: Frame ranking

    /// Sorts frames from sharpest to blurriest and drops the clearly blurry ones.
    private static func rankFrames(_ frames: [Data]) throws -> (order: [Int], blurry: Int) {
        var scores: [(index: Int, score: Double)] = []
        for (i, data) in frames.enumerated() {
            try Task.checkCancellation()
            let score = autoreleasepool { sharpnessScore(data) } ?? 0
            scores.append((i, score))
        }
        scores.sort { $0.score > $1.score }
        guard let best = scores.first?.score, best > 0 else {
            return (Array(0..<frames.count), 0)
        }
        var kept = scores.filter { $0.score >= best * 0.8 }
        let minimum = min(2, scores.count)
        if kept.count < minimum { kept = Array(scores.prefix(minimum)) }
        return (kept.map { $0.index }, scores.count - kept.count)
    }

    /// Mean gradient on a small grayscale thumbnail. Motion blur lowers it.
    private static func sharpnessScore(_ data: Data) -> Double? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: false,
            kCGImageSourceThumbnailMaxPixelSize: 768,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let w = cg.width
        let h = cg.height
        guard w > 4, h > 4 else { return nil }

        var gray = [UInt8](repeating: 0, count: w * h)
        let drawn = gray.withUnsafeMutableBytes { buffer -> Bool in
            let space = CGColorSpaceCreateDeviceGray()
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w, space: space,
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        var total = 0
        gray.withUnsafeBufferPointer { p in
            for y in 0..<(h - 1) {
                let row = y * w
                for x in 0..<(w - 1) {
                    let c = Int(p[row + x])
                    let right = Int(p[row + x + 1])
                    let below = Int(p[row + w + x])
                    total += abs(c - right) + abs(c - below)
                }
            }
        }
        return Double(total) / Double(w * h)
    }

    // MARK: Stacking

    /// Kept separate so the big sum buffer is released before rendering starts.
    private static func stackFrames(_ frames: [Data], order: [Int], options: NightOptions,
                                    progress: (Double, String) -> Void) throws -> StackOutput {
        progress(0.05, "Preparing reference frame...")
        guard let ref = decode(frames[order[0]], maxLongSide: options.maxLongSide) else {
            throw NightError.decodeFailed
        }
        let refPyramid = FrameAligner.pyramid(
            FrameAligner.gray(fromRGBA: ref.pixels, width: ref.width, height: ref.height)
        )
        let stack = FrameStack(width: ref.width, height: ref.height)
        stack.addReference(ref.pixels)

        var shifts: [(Int, Int)] = [(0, 0)]
        var rejected = 0
        var flat = 0
        var candidatePixels = 0
        var acceptedPixels = 0
        let maxShift = Int(Double(max(ref.width, ref.height)) * 0.08)
        let others = Array(order.dropFirst())

        for (n, frameIndex) in others.enumerated() {
            try autoreleasepool {
                try Task.checkCancellation()
                progress(0.05 + 0.75 * Double(n + 1) / Double(others.count + 1),
                         "Aligning frame \(n + 2) of \(order.count)...")

                guard let frame = decode(frames[frameIndex], maxLongSide: options.maxLongSide),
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
                let threshold = noiseThreshold(ref: ref.pixels, frame: frame.pixels,
                                               width: ref.width, height: ref.height, dx: dx, dy: dy)
                let result = stack.add(frame.pixels, reference: ref.pixels, dx: dx, dy: dy, threshold: threshold)
                candidatePixels += result.candidates
                acceptedPixels += result.accepted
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
        let ghost = candidatePixels > 0
            ? 100.0 * (1.0 - Double(acceptedPixels) / Double(candidatePixels))
            : 0.0
        return StackOutput(data16: data16, width: cw, height: ch, used: stack.added,
                           rejected: rejected, flat: flat, ghostPercent: ghost,
                           properties: ref.properties)
    }

    /// How different a pixel may be from the reference before it counts as movement.
    /// Estimated from the sensor noise actually present in this frame.
    private static func noiseThreshold(ref: [UInt8], frame: [UInt8],
                                       width: Int, height: Int, dx: Int, dy: Int) -> Int {
        let yStart = max(0, -dy)
        let yEnd = min(height, height - dy)
        let xStart = max(0, -dx)
        let xEnd = min(width, width - dx)
        guard yEnd > yStart, xEnd > xStart else { return 30 }

        var total = 0
        var n = 0
        ref.withUnsafeBufferPointer { rf in
            frame.withUnsafeBufferPointer { fp in
                var y = yStart
                while y < yEnd {
                    var x = xStart
                    while x < xEnd {
                        let d4 = (y * width + x) * 4
                        let s4 = ((y + dy) * width + x + dx) * 4
                        let lr = (Int(rf[d4]) * 77 + Int(rf[d4 + 1]) * 150 + Int(rf[d4 + 2]) * 29) >> 8
                        let lf = (Int(fp[s4]) * 77 + Int(fp[s4 + 1]) * 150 + Int(fp[s4 + 2]) * 29) >> 8
                        total += abs(lr - lf)
                        n += 1
                        x += 8
                    }
                    y += 8
                }
            }
        }
        guard n > 0 else { return 30 }
        let sigma = (Double(total) / Double(n)) * 1.2533
        return min(max(Int(2.8 * sigma + 6.0), 20), 70)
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
