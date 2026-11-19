import CoreGraphics
import CoreImage
import Darwin
import Foundation
import ImageIO
import UIKit

enum AlignMethod {
    case stars, image, none
}

struct AstroOptions {
    var mode: AstroMode
    var sigmaClip: Bool
    var stretch: Double
    var noiseReduction: Double
    var horizon: Double
    var gradient: Double
    var starSigma: Double
    /// 1 = full size, 2 = half size output.
    var divisor: Int
    var jpegQuality: Double = 0.95
}

struct AstroResult {
    let jpeg: Data
    let width: Int
    let height: Int
    let framesUsed: Int
    let framesTotal: Int
    let lowStars: Int
    let matchFailed: Int
    let unverified: Int
    let referenceStars: Int
    let medianInliers: Int
    let rmsPixels: Double
    let maxRotation: Double
    let clippedPercent: Double
    let liftEV: Double
    let method: AlignMethod
    let gradientRemoved: Bool
    let iso: Double?
    let shutter: Double?
}

/// Result of the star check on one test frame.
struct StarCheck: Identifiable {
    let id = UUID()
    let count: Int
    let noise: Double
    let background: Double
    let medianPeak: Double
    let image: UIImage
    /// Normalized positions (0 to 1) in the displayed, correctly rotated image.
    let points: [CGPoint]
    var note: String
}

enum AstroError: LocalizedError {
    case noFrames, decodeFailed, cropTooSmall, renderFailed, ioFailed, notEnoughFrames
    case notEnoughStorage(Int64)

    var errorDescription: String? {
        switch self {
        case .noFrames: return "No frames were captured."
        case .decodeFailed: return "A frame could not be read."
        case .notEnoughFrames: return "Fewer than 2 usable frames were left, so nothing could be stacked."
        case .cropTooSmall: return "The frames moved too much relative to each other, so almost nothing overlaps."
        case .renderFailed: return "The stacked image could not be rendered."
        case .ioFailed: return "A temporary file could not be read or written."
        case .notEnoughStorage(let bytes):
            return "Not enough free storage. Processing needs about \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) temporarily."
        }
    }
}

private struct LoadedGray {
    let plane: SkyPlane
    let fullWidth: Int
    let fullHeight: Int
    let scale: Double
    let properties: [String: Any]
}

private struct FramePrep {
    let stars: [SkyStar]
    let noise: Double
    let background: Double
    let sharp: Double
}

private struct Placement {
    let index: Int
    let transform: SkyTransform
}

private struct ScanResult {
    var preps: [FramePrep?]
    var width: Int
    var height: Int
}

private struct AlignOutcome {
    var placements: [Placement] = []
    var method: AlignMethod = .stars
    var lowStars = 0
    var matchFailed = 0
    var unverified = 0
    var inliers: [Int] = []
    var worstRms = 0.0
    var maxRotation = 0.0
    var referenceStars = 0
}

private struct FinishedImage {
    let jpeg: Data
    let lift: Double
    let iso: Double?
    let shutter: Double?
    let gradientApplied: Bool
}

private struct RGBAFrame {
    let pixels: [UInt8]
    let width: Int
    let height: Int
    let properties: [String: Any]
}

enum AstroProcessor {
    /// Plane size used for star detection and image alignment (long side).
    private static let workSize = 2016

    // MARK: Entry points

    /// Blocking. Call from a background task. Checks for cancellation between steps.
    static func process(frameURLs: [URL], options: AstroOptions,
                        progress: (Double, String) -> Void) throws -> AstroResult {
        guard !frameURLs.isEmpty else { throw AstroError.noFrames }
        if options.mode == .trails {
            return try processTrails(urls: frameURLs, options: options, progress: progress)
        }
        return try processAligned(urls: frameURLs, options: options, progress: progress)
    }

    /// Star check for one test frame: detects stars and builds a brightened preview with positions.
    static func analyze(data: Data, sigma: Double) -> StarCheck? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let loaded = loadGray(source: source, maxPixel: workSize) else { return nil }
        let scan = StarDetector.detect(loaded.plane, scale: loaded.scale,
                                       fullWidth: loaded.fullWidth, fullHeight: loaded.fullHeight, sigma: sigma)
        let orientation = (loaded.properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        guard let preview = makePreview(plane: loaded.plane, background: scan.background, orientation: orientation) else {
            return nil
        }
        let fullW = Double(loaded.fullWidth)
        let fullH = Double(loaded.fullHeight)
        let points = scan.stars.map { star -> CGPoint in
            oriented(star.x / fullW, star.y / fullH, orientation: orientation)
        }
        let peaks = scan.stars.map { $0.peak }.sorted()
        let median = peaks.isEmpty ? 0 : peaks[peaks.count / 2]
        return StarCheck(count: scan.stars.count, noise: scan.noise, background: scan.background,
                         medianPeak: median, image: preview, points: points, note: "")
    }

    // MARK: Aligned stacking

    private static func processAligned(urls: [URL], options: AstroOptions,
                                       progress: (Double, String) -> Void) throws -> AstroResult {
        let scan = try scanFrames(urls: urls, options: options, progress: progress)
        let width = scan.width
        let height = scan.height
        guard width > 0 else { throw AstroError.decodeFailed }

        let outcome = try alignFrames(urls: urls, scan: scan, options: options, progress: progress)
        let placements = outcome.placements

        guard let crop = StarAlignment.validCrop(transforms: placements.map { $0.transform },
                                                 width: width, height: height, divisor: options.divisor) else {
            throw AstroError.cropTooSmall
        }
        let frameBytes = Int64(crop.width) * Int64(crop.height) * 4
        let needed = frameBytes * Int64(placements.count)
        if let available = availableBytes(), available < needed + 300_000_000 {
            throw AstroError.notEnoughStorage(needed)
        }

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("AstroWork-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let files = try warpFrames(urls: urls, placements: placements, crop: crop, imageHeight: height,
                                   divisor: options.divisor, work: work, progress: progress)

        let combined = try combine(files: files, width: crop.width, height: crop.height,
                                   clip: options.sigmaClip) { fraction in
            progress(0.70 + 0.12 * fraction, "Stacking frames...")
        }
        var data16 = combined.data

        var limitFraction = 1.0
        if options.mode == .landscape {
            limitFraction = max(options.horizon - 0.04, 0.2)
            progress(0.82, "Averaging the ground...")
            if let ground = try staticAverage(urls: urls, crop: crop, imageWidth: width,
                                              imageHeight: height, divisor: options.divisor) {
                blendGround(sky: &data16, ground: ground, crop: crop,
                            imageHeight: height / max(options.divisor, 1), horizon: options.horizon)
            }
        }

        let props = frameProperties(urls[placements[0].index])
        let done = try finishImage(data: &data16, width: crop.width, height: crop.height, properties: props,
                                   options: options, strength: options.stretch,
                                   colorBoost: options.mode.colorBoost,
                                   gradient: options.gradient, limitFraction: limitFraction,
                                   progress: progress)

        let sortedInliers = outcome.inliers.sorted()
        let samples = Double(crop.width) * Double(crop.height) * Double(files.count)
        return AstroResult(
            jpeg: done.jpeg, width: crop.width, height: crop.height,
            framesUsed: files.count, framesTotal: urls.count,
            lowStars: outcome.lowStars, matchFailed: outcome.matchFailed, unverified: outcome.unverified,
            referenceStars: outcome.referenceStars,
            medianInliers: sortedInliers.isEmpty ? 0 : sortedInliers[sortedInliers.count / 2],
            rmsPixels: outcome.worstRms, maxRotation: outcome.maxRotation,
            clippedPercent: samples > 0 ? 100.0 * Double(combined.rejected) / samples : 0,
            liftEV: done.lift, method: outcome.method, gradientRemoved: done.gradientApplied,
            iso: done.iso, shutter: done.shutter
        )
    }

    // MARK: Step 1: stars in every frame

    private static func scanFrames(urls: [URL], options: AstroOptions,
                                   progress: (Double, String) -> Void) throws -> ScanResult {
        var result = ScanResult(preps: [], width: 0, height: 0)
        for (i, url) in urls.enumerated() {
            try Task.checkCancellation()
            progress(0.22 * Double(i) / Double(urls.count), "Finding stars in frame \(i + 1) of \(urls.count)...")
            let prep: FramePrep? = autoreleasepool { () -> FramePrep? in
                guard let loaded = loadGray(url: url, maxPixel: workSize) else { return nil }
                if result.width == 0 {
                    result.width = loaded.fullWidth
                    result.height = loaded.fullHeight
                }
                guard loaded.fullWidth == result.width, loaded.fullHeight == result.height else { return nil }
                let found = StarDetector.detect(loaded.plane, scale: loaded.scale,
                                                fullWidth: loaded.fullWidth, fullHeight: loaded.fullHeight,
                                                sigma: options.starSigma)
                return FramePrep(stars: found.stars, noise: found.noise, background: found.background,
                                 sharp: sharpness(loaded.plane))
            }
            result.preps.append(prep)
        }
        return result
    }

    // MARK: Step 2: alignment (stars first, image details as a fallback)

    private static func alignFrames(urls: [URL], scan: ScanResult, options: AstroOptions,
                                    progress: (Double, String) -> Void) throws -> AlignOutcome {
        let preps = scan.preps
        let valid = preps.indices.filter { preps[$0] != nil }
        guard valid.count >= 2 else { throw AstroError.notEnoughFrames }

        let counts = valid.map { preps[$0]!.stars.count }.sorted()
        let medianCount = counts[counts.count / 2]
        let minCount = max(3, medianCount / 2)

        var outcome = AlignOutcome()

        // Reference for star alignment: the frame with the most stars.
        let starRef = valid.max(by: { a, b in
            let pa = preps[a]!
            let pb = preps[b]!
            return Double(pa.stars.count) + 0.001 * pa.sharp < Double(pb.stars.count) + 0.001 * pb.sharp
        })!
        let refStars = preps[starRef]!.stars
        outcome.referenceStars = refStars.count

        var starPlacements: [Placement] = [Placement(index: starRef, transform: SkyTransform.identity)]
        var lowStars = 0
        var matchFailed = 0
        var inliers: [Int] = []
        var worstRms = 0.0
        var maxRotation = 0.0

        if refStars.count >= 4 {
            let others = valid.filter { $0 != starRef }
            for (n, i) in others.enumerated() {
                try Task.checkCancellation()
                progress(0.22 + 0.10 * Double(n) / Double(max(others.count, 1)), "Matching stars in frame \(n + 2) of \(valid.count)...")
                let p = preps[i]!
                if p.stars.count < minCount {
                    lowStars += 1
                    continue
                }
                if let m = StarMatcher.match(reference: refStars, frame: p.stars,
                                             width: scan.width, height: scan.height) {
                    starPlacements.append(Placement(index: i, transform: m.transform))
                    inliers.append(m.inliers)
                    worstRms = max(worstRms, m.rms)
                    maxRotation = max(maxRotation, abs(m.transform.rotationDegrees))
                } else {
                    matchFailed += 1
                }
            }
        }

        let wanted = max(1, Int(0.25 * Double(valid.count - 1)))
        let starsWorked = refStars.count >= 4 && starPlacements.count - 1 >= wanted

        if starsWorked {
            outcome.placements = starPlacements
            outcome.method = .stars
            outcome.lowStars = lowStars
            outcome.matchFailed = matchFailed
            outcome.inliers = inliers
            outcome.worstRms = worstRms
            outcome.maxRotation = maxRotation
        } else {
            // Too few stars: align on image details instead.
            outcome.method = .image
            let imageRef = valid.max(by: { preps[$0]!.sharp < preps[$1]!.sharp })!
            guard let refLoaded = loadGray(url: urls[imageRef], maxPixel: workSize) else {
                throw AstroError.decodeFailed
            }
            let refPyramid = ImageShift.pyramid(refLoaded.plane)
            outcome.placements = [Placement(index: imageRef, transform: SkyTransform.identity)]

            let others = valid.filter { $0 != imageRef }
            for (n, i) in others.enumerated() {
                try Task.checkCancellation()
                progress(0.22 + 0.20 * Double(n) / Double(max(others.count, 1)), "Aligning frame \(n + 2) of \(valid.count) on image details...")
                var unverified = 0
                let placed: Placement? = autoreleasepool { () -> Placement? in
                    guard let loaded = loadGray(url: urls[i], maxPixel: workSize),
                          loaded.fullWidth == scan.width, loaded.fullHeight == scan.height else { return nil }
                    let pyramid = ImageShift.pyramid(loaded.plane)
                    if let e = ImageShift.estimate(reference: refPyramid, frame: pyramid), e.confidence >= 0.1 {
                        let t = SkyTransform(a: 1, b: 0, tx: e.tx * loaded.scale, ty: e.ty * loaded.scale)
                        return Placement(index: i, transform: t)
                    }
                    unverified = 1
                    return Placement(index: i, transform: SkyTransform.identity)
                }
                if let placed = placed {
                    outcome.placements.append(placed)
                    outcome.unverified += unverified
                } else {
                    outcome.matchFailed += 1
                }
            }
        }

        outcome.placements.sort { $0.index < $1.index }
        guard outcome.placements.count >= 2 else { throw AstroError.notEnoughFrames }
        return outcome
    }

    // MARK: Step 3: warp frames into the reference geometry

    private static func warpFrames(urls: [URL], placements: [Placement], crop: SkyCrop, imageHeight: Int,
                                   divisor: Int, work: URL,
                                   progress: (Double, String) -> Void) throws -> [URL] {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { throw AstroError.renderFailed }
        let context = CIContext(options: [.cacheIntermediates: false])
        let frameBytes = crop.width * crop.height * 4
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: frameBytes, alignment: 16)
        defer { buffer.deallocate() }

        var files: [URL] = []
        for (k, item) in placements.enumerated() {
            try Task.checkCancellation()
            progress(0.45 + 0.25 * Double(k) / Double(placements.count),
                     "Aligning frame \(k + 1) of \(placements.count)...")
            try autoreleasepool {
                try StarAlignment.render(url: urls[item.index], transform: item.transform, crop: crop,
                                         imageHeight: imageHeight, divisor: divisor,
                                         context: context, colorSpace: srgb, into: buffer)
                let file = work.appendingPathComponent(String(format: "w%03d.raw", k))
                let data = Data(bytesNoCopy: buffer, count: frameBytes, deallocator: .none)
                try data.write(to: file)
                files.append(file)
            }
        }
        return files
    }

    // MARK: Star trails

    private static func processTrails(urls: [URL], options: AstroOptions,
                                      progress: (Double, String) -> Void) throws -> AstroResult {
        var acc: [UInt8] = []
        var w = 0
        var h = 0
        var props: [String: Any] = [:]
        var used = 0
        var skipped = 0
        let n = urls.count
        let maxPixel: Int? = options.divisor > 1 ? workSize : nil

        for (i, url) in urls.enumerated() {
            try Task.checkCancellation()
            progress(0.8 * Double(i) / Double(n), "Blending frame \(i + 1) of \(n)...")
            autoreleasepool {
                guard let frame = decodeRGBA(url: url, maxPixel: maxPixel) else {
                    skipped += 1
                    return
                }
                if acc.isEmpty {
                    acc = frame.pixels
                    w = frame.width
                    h = frame.height
                    props = frame.properties
                    used += 1
                    return
                }
                guard frame.width == w, frame.height == h else {
                    skipped += 1
                    return
                }
                acc.withUnsafeMutableBufferPointer { a in
                    frame.pixels.withUnsafeBufferPointer { s in
                        for j in 0..<a.count where s[j] > a[j] { a[j] = s[j] }
                    }
                }
                used += 1
            }
        }
        guard used > 0, w > 0 else { throw AstroError.decodeFailed }

        var data16 = acc.map { UInt16($0) * 257 }
        acc.removeAll()
        let done = try finishImage(data: &data16, width: w, height: h, properties: props,
                                   options: options, strength: options.stretch * 0.5, colorBoost: 0.0,
                                   gradient: 0.0, limitFraction: 1.0, progress: progress)

        return AstroResult(
            jpeg: done.jpeg, width: w, height: h, framesUsed: used, framesTotal: n,
            lowStars: 0, matchFailed: skipped, unverified: 0, referenceStars: 0, medianInliers: 0,
            rmsPixels: 0, maxRotation: 0, clippedPercent: 0, liftEV: done.lift,
            method: .none, gradientRemoved: false, iso: done.iso, shutter: done.shutter
        )
    }

    // MARK: Combining (sigma clipping)

    private static func combine(files: [URL], width: Int, height: Int, clip: Bool,
                                progress: (Double) -> Void) throws -> (data: [UInt16], rejected: Int) {
        let n = files.count
        let rowBytes = width * 4
        let budget = 48 * 1024 * 1024
        let rowsPerStrip = max(8, min(height, budget / max(1, n * rowBytes)))

        var out = [UInt16](repeating: 0, count: width * height * 4)
        var fds: [Int32] = []
        defer { for fd in fds { close(fd) } }
        for file in files {
            let fd = open(file.path, O_RDONLY)
            guard fd >= 0 else { throw AstroError.ioFailed }
            fds.append(fd)
        }

        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: n * rowsPerStrip * rowBytes)
        defer { buf.deallocate() }
        let lumas = UnsafeMutablePointer<Double>.allocate(capacity: n)
        lumas.initialize(repeating: 0, count: n)
        defer { lumas.deallocate() }
        let keep = UnsafeMutablePointer<Bool>.allocate(capacity: n)
        keep.initialize(repeating: true, count: n)
        defer { keep.deallocate() }

        let useClip = clip && n >= 5
        var rejected = 0
        var y0 = 0

        try out.withUnsafeMutableBufferPointer { dst in
            while y0 < height {
                try Task.checkCancellation()
                let rows = min(rowsPerStrip, height - y0)
                let stripBytes = rows * rowBytes
                for k in 0..<n {
                    var done = 0
                    while done < stripBytes {
                        let got = pread(fds[k], buf + k * stripBytes + done,
                                        stripBytes - done, off_t(y0 * rowBytes + done))
                        if got <= 0 { throw AstroError.ioFailed }
                        done += got
                    }
                }
                combineStrip(src: UnsafePointer(buf), n: n, pixels: rows * width, stripBytes: stripBytes,
                             dst: dst.baseAddress! + y0 * rowBytes, lumas: lumas, keep: keep,
                             clip: useClip, rejected: &rejected)
                y0 += rows
                progress(Double(y0) / Double(height))
            }
        }
        return (out, rejected)
    }

    /// Average over frames. In two passes, a frame whose brightness at this pixel differs too much from
    /// the others (aircraft, satellite, hot pixel) is left out.
    private static func combineStrip(src: UnsafePointer<UInt8>, n: Int, pixels: Int, stripBytes: Int,
                                     dst: UnsafeMutablePointer<UInt16>, lumas: UnsafeMutablePointer<Double>,
                                     keep: UnsafeMutablePointer<Bool>, clip: Bool, rejected: inout Int) {
        for p in 0..<pixels {
            let o = p * 4
            var low = Double.greatestFiniteMagnitude
            var high = 0.0
            for k in 0..<n {
                let q = src + k * stripBytes + o
                let l = Double(Int(q[0]) * 77 + Int(q[1]) * 150 + Int(q[2]) * 29) / 256.0
                lumas[k] = l
                keep[k] = true
                if l < low { low = l }
                if l > high { high = l }
            }
            // If the frames agree closely, no clipping can happen.
            if clip && (high - low) > 2.2 * (3.0 + 0.04 * low) {
                clipPass(lumas, keep, n, factor: 2.2)
                clipPass(lumas, keep, n, factor: 2.5)
            }

            var sr = 0
            var sg = 0
            var sb = 0
            var count = 0
            for k in 0..<n where keep[k] {
                let q = src + k * stripBytes + o
                sr += Int(q[0])
                sg += Int(q[1])
                sb += Int(q[2])
                count += 1
            }
            rejected += n - count
            if count == 0 {
                for k in 0..<n {
                    let q = src + k * stripBytes + o
                    sr += Int(q[0])
                    sg += Int(q[1])
                    sb += Int(q[2])
                }
                count = n
            }
            let c = UInt32(count)
            dst[o] = UInt16((UInt32(sr) * 257 + c / 2) / c)
            dst[o + 1] = UInt16((UInt32(sg) * 257 + c / 2) / c)
            dst[o + 2] = UInt16((UInt32(sb) * 257 + c / 2) / c)
            dst[o + 3] = 65535
        }
    }

    private static func clipPass(_ l: UnsafeMutablePointer<Double>, _ keep: UnsafeMutablePointer<Bool>,
                                 _ n: Int, factor: Double) {
        var sum = 0.0
        var sum2 = 0.0
        var m = 0.0
        for k in 0..<n where keep[k] {
            sum += l[k]
            sum2 += l[k] * l[k]
            m += 1
        }
        guard m >= 3 else { return }
        let mean = sum / m
        let spread = max(sum2 / m - mean * mean, 0).squareRoot()
        let sd = max(spread, 3.0 + 0.04 * mean)
        let limit = factor * sd
        var survivors = 0
        for k in 0..<n where keep[k] && abs(l[k] - mean) <= limit { survivors += 1 }
        guard survivors >= 2 else { return }
        for k in 0..<n where keep[k] && abs(l[k] - mean) > limit { keep[k] = false }
    }

    // MARK: Landscape ground

    private static func staticAverage(urls: [URL], crop: SkyCrop, imageWidth: Int, imageHeight: Int,
                                      divisor: Int) throws -> [UInt16]? {
        var sum = [UInt16](repeating: 0, count: crop.width * crop.height * 4)
        var count = 0
        let maxPixel: Int? = divisor > 1 ? max(imageWidth, imageHeight) / divisor : nil
        for url in urls {
            try Task.checkCancellation()
            autoreleasepool {
                guard let frame = decodeRGBA(url: url, maxPixel: maxPixel),
                      crop.x + crop.width <= frame.width, crop.y + crop.height <= frame.height else { return }
                frame.pixels.withUnsafeBufferPointer { src in
                    sum.withUnsafeMutableBufferPointer { dst in
                        for y in 0..<crop.height {
                            var s = ((crop.y + y) * frame.width + crop.x) * 4
                            var d = y * crop.width * 4
                            for _ in 0..<(crop.width * 4) {
                                dst[d] &+= UInt16(src[s])
                                d += 1
                                s += 1
                            }
                        }
                    }
                }
                count += 1
            }
        }
        guard count > 0 else { return nil }
        let c = UInt32(count)
        for i in 0..<sum.count {
            sum[i] = (i & 3) == 3 ? 65535 : UInt16((UInt32(sum[i]) * 257 + c / 2) / c)
        }
        return sum
    }

    private static func blendGround(sky: inout [UInt16], ground: [UInt16], crop: SkyCrop,
                                    imageHeight: Int, horizon: Double) {
        let feather = 0.04
        let rowCount = crop.width * 4
        for y in 0..<crop.height {
            let position = Double(crop.y + y) / Double(max(imageHeight, 1))
            var m = (position - (horizon - feather)) / (2 * feather)
            m = min(max(m, 0), 1)
            m = m * m * (3 - 2 * m)
            if m <= 0 { continue }
            let row = y * rowCount
            for i in 0..<rowCount where (i & 3) != 3 {
                let s = Double(sky[row + i])
                let g = Double(ground[row + i])
                sky[row + i] = UInt16(min(max(s + (g - s) * m, 0), 65535))
            }
        }
    }

    // MARK: Sky gradient removal

    private static func evalSurface(_ k: [Double], _ x: Double, _ y: Double) -> Double {
        k[0] + k[1] * x + k[2] * y + k[3] * x * x + k[4] * x * y + k[5] * y * y
    }

    private static func solveLinear(_ a: [Double], _ b: [Double], _ n: Int) -> [Double]? {
        var m = a
        var v = b
        for col in 0..<n {
            var pivot = col
            var best = abs(m[col * n + col])
            for r in (col + 1)..<n where abs(m[r * n + col]) > best {
                best = abs(m[r * n + col])
                pivot = r
            }
            if best < 1e-12 { return nil }
            if pivot != col {
                for c in 0..<n { m.swapAt(col * n + c, pivot * n + c) }
                v.swapAt(col, pivot)
            }
            for r in (col + 1)..<n {
                let f = m[r * n + col] / m[col * n + col]
                if f == 0 { continue }
                for c in col..<n { m[r * n + c] -= f * m[col * n + c] }
                v[r] -= f * v[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var sum = v[r]
            for c in (r + 1)..<n { sum -= m[r * n + c] * x[c] }
            x[r] = sum / m[r * n + r]
        }
        return x
    }

    /// Second-order surface through the darkest parts of the sky. Bright cells (stars, the Milky Way)
    /// are rejected over a few rounds, so the surface follows the glow and not the subject.
    private static func fitSurface(xs: [Double], ys: [Double], zs: [Double]) -> [Double]? {
        var keep = [Bool](repeating: true, count: zs.count)
        var coeff: [Double]?
        for _ in 0..<4 {
            var ata = [Double](repeating: 0, count: 36)
            var atb = [Double](repeating: 0, count: 6)
            var used = 0
            for i in 0..<zs.count where keep[i] {
                let x = xs[i]
                let y = ys[i]
                let basis = [1.0, x, y, x * x, x * y, y * y]
                for r in 0..<6 {
                    atb[r] += basis[r] * zs[i]
                    for c in 0..<6 { ata[r * 6 + c] += basis[r] * basis[c] }
                }
                used += 1
            }
            guard used >= 10, let sol = solveLinear(ata, atb, 6) else { return coeff }
            coeff = sol

            var residuals: [Double] = []
            for i in 0..<zs.count where keep[i] {
                residuals.append(zs[i] - evalSurface(sol, xs[i], ys[i]))
            }
            guard !residuals.isEmpty else { return coeff }
            let mean = residuals.reduce(0, +) / Double(residuals.count)
            var variance = 0.0
            for r in residuals { variance += (r - mean) * (r - mean) }
            variance /= Double(residuals.count)
            let sd = max(variance.squareRoot(), 50.0)
            for i in 0..<zs.count {
                let r = zs[i] - evalSurface(sol, xs[i], ys[i])
                keep[i] = r < sd && r > -2.5 * sd
            }
        }
        return coeff
    }

    /// Returns true when a correction was applied.
    private static func removeGradient(_ data: inout [UInt16], width: Int, height: Int,
                                       strength: Double, limitFraction: Double) -> Bool {
        let s = min(max(strength, 0), 1)
        guard s > 0.02, width >= 256, height >= 256 else { return false }
        let gx = max(6, min(24, width / 96))
        let gy = max(6, min(18, height / 96))
        let limitRow = limitFraction * Double(height)

        var xs: [Double] = []
        var ys: [Double] = []
        var levels: [[Double]] = [[], [], []]

        data.withUnsafeBufferPointer { p in
            for cy in 0..<gy {
                let y0 = cy * height / gy
                let y1 = (cy + 1) * height / gy
                let centerY = Double(y0 + y1) / 2.0
                if centerY > limitRow { continue }
                for cx in 0..<gx {
                    let x0 = cx * width / gx
                    let x1 = (cx + 1) * width / gx
                    var hists = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 3)
                    var n = 0
                    var y = y0
                    while y < y1 {
                        var x = x0
                        while x < x1 {
                            let i = (y * width + x) * 4
                            hists[0][Int(p[i] >> 8)] += 1
                            hists[1][Int(p[i + 1] >> 8)] += 1
                            hists[2][Int(p[i + 2] >> 8)] += 1
                            n += 1
                            x += 3
                        }
                        y += 3
                    }
                    guard n > 20 else { continue }
                    xs.append(Double(x0 + x1) / 2.0 / Double(width) * 2.0 - 1.0)
                    ys.append(centerY / Double(height) * 2.0 - 1.0)
                    for c in 0..<3 {
                        let target = Int(Double(n) * 0.3)
                        var acc = 0
                        var level = 255
                        for b in 0..<256 {
                            acc += hists[c][b]
                            if acc > target {
                                level = b
                                break
                            }
                        }
                        levels[c].append((Double(level) + 0.5) * 256.0)
                    }
                }
            }
        }
        guard xs.count >= 12 else { return false }

        var coeffs: [[Double]] = []
        var refs: [Double] = []
        for c in 0..<3 {
            guard let k = fitSurface(xs: xs, ys: ys, zs: levels[c]) else { return false }
            coeffs.append(k)
            var sum = 0.0
            for i in 0..<xs.count { sum += evalSurface(k, xs[i], ys[i]) }
            refs.append(sum / Double(xs.count))
        }

        data.withUnsafeMutableBufferPointer { p in
            for y in 0..<height {
                let ye = min(Double(y), limitRow)
                let yn = ye / Double(height) * 2.0 - 1.0
                for c in 0..<3 {
                    let k = coeffs[c]
                    let rowBase = k[0] + k[2] * yn + k[5] * yn * yn - refs[c]
                    let xCoeff = k[1] + k[4] * yn
                    var idx = y * width * 4 + c
                    for x in 0..<width {
                        let xn = Double(x) / Double(width) * 2.0 - 1.0
                        let delta = s * (rowBase + xCoeff * xn + k[3] * xn * xn)
                        let v = Double(p[idx]) - delta
                        p[idx] = UInt16(min(max(v, 0), 65535))
                        idx += 4
                    }
                }
            }
        }
        return true
    }

    // MARK: Stretch

    private static func percentile(_ hist: [Int], _ q: Double, total: Int) -> Double {
        let target = Int(Double(total) * q)
        var acc = 0
        for (i, c) in hist.enumerated() {
            acc += c
            if acc > target { return (Double(i) + 0.5) / Double(hist.count) }
        }
        return 1.0
    }

    /// Finds the asinh gain that lifts the sky background to a visible level.
    private static func asinhGain(median m: Double, target: Double, maxGain: Double) -> Double {
        if m >= target { return 0.0001 }
        var lo = 0.01
        var hi = max(maxGain, 1.0)
        for _ in 0..<40 {
            let mid = (lo * hi).squareRoot()
            let f = asinh(mid * m) / asinh(mid)
            if f < target { lo = mid } else { hi = mid }
        }
        return hi
    }

    /// Per-channel black point (removes the sky glow and color cast), a white point that keeps star cores,
    /// and an asinh curve that lifts faint detail without blowing out bright stars.
    private static func stretch(_ data: inout [UInt16], width: Int, height: Int,
                                strength: Double, colorBoost: Double) -> (lift: Double, saturation: Double) {
        let s = min(max(strength, 0), 1)
        guard s > 0.01 else { return (0, 1.0) }

        var red = [Int](repeating: 0, count: 1024)
        var green = [Int](repeating: 0, count: 1024)
        var blue = [Int](repeating: 0, count: 1024)
        var luma = [Int](repeating: 0, count: 1024)
        var samples = 0
        data.withUnsafeBufferPointer { p in
            var y = 0
            while y < height {
                var x = 0
                while x < width {
                    let i = (y * width + x) * 4
                    let r = Int(p[i])
                    let g = Int(p[i + 1])
                    let b = Int(p[i + 2])
                    red[r >> 6] += 1
                    green[g >> 6] += 1
                    blue[b >> 6] += 1
                    luma[min((r * 77 + g * 150 + b * 29) >> 14, 1023)] += 1
                    samples += 1
                    x += 4
                }
                y += 4
            }
        }
        guard samples > 0 else { return (0, 1.0) }

        let blacks = [percentile(red, 0.02, total: samples),
                      percentile(green, 0.02, total: samples),
                      percentile(blue, 0.02, total: samples)].map { $0 * 0.95 * s }
        let averageBlack = (blacks[0] + blacks[1] + blacks[2]) / 3.0

        var white = percentile(luma, 0.9995, total: samples)
        white = min(max(white, 0.25), 1.0)
        let w = 1.0 - (1.0 - white) * s

        let med = percentile(luma, 0.5, total: samples)
        let medN = min(max((med - averageBlack) / max(w - averageBlack, 0.05), 0.0005), 1.0)
        let target = 0.16 + 0.12 * s
        let gain = asinhGain(median: medN, target: target, maxGain: 800.0 * s)
        let norm = asinh(gain)

        var luts: [[UInt16]] = []
        for c in 0..<3 {
            var lut = [UInt16](repeating: 0, count: 65536)
            let b = blacks[c]
            for i in 0..<65536 {
                let x = Double(i) / 65535.0
                let t = min(max((x - b) / max(w - b, 0.05), 0), 1)
                let y = asinh(gain * t) / norm
                lut[i] = UInt16(min(max(y, 0), 1) * 65535.0 + 0.5)
            }
            luts.append(lut)
        }

        let pixelCount = data.count / 4
        data.withUnsafeMutableBufferPointer { p in
            luts[0].withUnsafeBufferPointer { l0 in
                luts[1].withUnsafeBufferPointer { l1 in
                    luts[2].withUnsafeBufferPointer { l2 in
                        var i = 0
                        for _ in 0..<pixelCount {
                            p[i] = l0[Int(p[i])]
                            p[i + 1] = l1[Int(p[i + 1])]
                            p[i + 2] = l2[Int(p[i + 2])]
                            i += 4
                        }
                    }
                }
            }
        }

        let medIndex = min(max(Int(med * 65535.0), 0), 65535)
        let mapped = Double(luts[1][medIndex]) / 65535.0
        let lift = log2(max(mapped, 0.0001) / max(med, 0.0001))
        let saturation = min(1.0 + 0.25 * s + colorBoost * s, 1.6)
        return (lift, saturation)
    }

    // MARK: Output

    private static func finishImage(data: inout [UInt16], width: Int, height: Int,
                                    properties props: [String: Any], options: AstroOptions,
                                    strength: Double, colorBoost: Double,
                                    gradient: Double, limitFraction: Double,
                                    progress: (Double, String) -> Void) throws -> FinishedImage {
        try Task.checkCancellation()
        progress(0.84, "Removing sky glow...")
        let removed = removeGradient(&data, width: width, height: height,
                                     strength: gradient, limitFraction: limitFraction)
        try Task.checkCancellation()

        progress(0.88, "Stretching brightness...")
        let tone = stretch(&data, width: width, height: height, strength: strength, colorBoost: colorBoost)
        try Task.checkCancellation()

        progress(0.92, "Finishing image...")
        let bytes = data.withUnsafeBufferPointer { Data(buffer: $0) }
        data.removeAll()

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { throw AstroError.renderFailed }
        let base = CIImage(bitmapData: bytes, bytesPerRow: width * 8,
                           size: CGSize(width: width, height: height),
                           format: .RGBA16, colorSpace: colorSpace)
        let finished = NoiseReducer.finish(base, shadowLift: 0,
                                           noiseReduction: options.noiseReduction,
                                           sharpness: 0.25, saturation: tone.saturation)
        let context = CIContext(options: [.cacheIntermediates: false])
        guard let cg = context.createCGImage(finished, from: base.extent,
                                             format: .RGBA8, colorSpace: colorSpace) else {
            throw AstroError.renderFailed
        }
        try Task.checkCancellation()
        progress(0.96, "Encoding JPEG...")

        var out: [String: Any] = [:]
        var iso: Double?
        var shutter: Double?
        if let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            var e = exif
            e[kCGImagePropertyExifPixelXDimension as String] = width
            e[kCGImagePropertyExifPixelYDimension as String] = height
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
            throw AstroError.renderFailed
        }
        CGImageDestinationAddImage(destination, cg, out as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw AstroError.renderFailed }
        return FinishedImage(jpeg: mutable as Data, lift: tone.lift, iso: iso, shutter: shutter,
                             gradientApplied: removed)
    }

    // MARK: Star check preview

    private static func oriented(_ u: Double, _ v: Double, orientation: Int) -> CGPoint {
        switch orientation {
        case 3: return CGPoint(x: 1.0 - u, y: 1.0 - v)
        case 6: return CGPoint(x: 1.0 - v, y: u)
        case 8: return CGPoint(x: v, y: 1.0 - u)
        default: return CGPoint(x: u, y: v)
        }
    }

    private static func uiOrientation(_ value: Int) -> UIImage.Orientation {
        switch value {
        case 3: return .down
        case 6: return .right
        case 8: return .left
        default: return .up
        }
    }

    /// Brightened gray preview (so faint stars are visible), shown with the right rotation.
    private static func makePreview(plane: SkyPlane, background: Double, orientation: Int) -> UIImage? {
        let step = plane.width > 1200 ? 2 : 1
        let w = plane.width / step
        let h = plane.height / step
        guard w > 8, h > 8 else { return nil }
        var out = [UInt8](repeating: 0, count: w * h)
        let lo = max(background * 0.85, 0)
        let range = 60.0
        let stride = plane.width
        plane.pixels.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { d in
                for y in 0..<h {
                    for x in 0..<w {
                        var sum = 0
                        for oy in 0..<step {
                            for ox in 0..<step {
                                sum += Int(s[(y * step + oy) * stride + x * step + ox])
                            }
                        }
                        let v = Double(sum) / Double(step * step)
                        let t = min(max((v - lo) / range, 0), 1)
                        d[y * w + x] = UInt8(pow(t, 0.5) * 255.0)
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(out) as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                               space: CGColorSpaceCreateDeviceGray(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true,
                               intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg, scale: 1, orientation: uiOrientation(orientation))
    }

    // MARK: Decoding helpers

    private static func availableBytes() -> Int64? {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    private static func frameProperties(_ url: URL) -> [String: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [:] }
        return (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
    }

    /// Mean gradient of the work plane. Used to pick the sharpest frame as an image reference.
    private static func sharpness(_ plane: SkyPlane) -> Double {
        let w = plane.width
        let h = plane.height
        var total = 0
        var count = 0
        plane.pixels.withUnsafeBufferPointer { p in
            var y = 1
            while y < h - 1 {
                var x = 1
                while x < w - 1 {
                    let i = y * w + x
                    total += abs(Int(p[i + 1]) - Int(p[i - 1])) + abs(Int(p[i + w]) - Int(p[i - w]))
                    count += 1
                    x += 3
                }
                y += 3
            }
        }
        return count > 0 ? Double(total) / Double(count) : 0
    }

    private static func loadGray(url: URL, maxPixel: Int) -> LoadedGray? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return loadGray(source: source, maxPixel: maxPixel)
    }

    /// Pixels in sensor orientation (the orientation tag is ignored), like the frames rendered later.
    private static func loadGray(source: CGImageSource, maxPixel: Int) -> LoadedGray? {
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        let fullW = (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? 0
        let fullH = (props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? 0
        guard fullW > 64, fullH > 64 else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: false,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: false
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let w = cg.width
        let h = cg.height
        guard w > 64, h > 64 else { return nil }

        var gray = [UInt8](repeating: 0, count: w * h)
        let ok = gray.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        let scale = Double(fullW) / Double(w)
        return LoadedGray(plane: SkyPlane(width: w, height: h, pixels: gray),
                          fullWidth: fullW, fullHeight: fullH, scale: scale, properties: props)
    }

    private static func decodeRGBA(url: URL, maxPixel: Int?) -> RGBAFrame? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        let image: CGImage?
        if let m = maxPixel {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: false,
                kCGImageSourceThumbnailMaxPixelSize: m,
                kCGImageSourceShouldCacheImmediately: false
            ]
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let cg = image else { return nil }
        let w = cg.width
        let h = cg.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? RGBAFrame(pixels: pixels, width: w, height: h, properties: props) : nil
    }
}
