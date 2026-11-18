import CoreGraphics
import CoreImage
import Darwin
import Foundation
import ImageIO

struct AstroOptions {
    var mode: AstroMode
    var sigmaClip: Bool
    var stretch: Double
    var noiseReduction: Double
    var horizon: Double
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
    let referenceStars: Int
    let medianInliers: Int
    let rmsPixels: Double
    let maxRotation: Double
    let clippedPercent: Double
    let liftEV: Double
    let iso: Double?
    let shutter: Double?
}

struct StarReport {
    let count: Int
    let medianPeak: Double
    let width: Int
    let height: Int
}

enum AstroError: LocalizedError {
    case noFrames, decodeFailed, cropTooSmall, renderFailed, ioFailed
    case notEnoughStars(Int)
    case alignmentFailed(Int)
    case notEnoughStorage(Int64)

    var errorDescription: String? {
        switch self {
        case .noFrames: return "No frames were captured."
        case .decodeFailed: return "A frame could not be read."
        case .cropTooSmall: return "The frames moved too much relative to each other, so almost nothing overlaps."
        case .renderFailed: return "The stacked image could not be rendered."
        case .ioFailed: return "A temporary file could not be read or written."
        case .notEnoughStars(let n):
            return "Only \(n) star(s) were found in the best frame (at least 8 are needed). Aim at a darker sky, raise ISO or shutter, and focus at infinity."
        case .alignmentFailed(let n):
            return "The frames could not be matched to each other (reference had \(n) stars). Keep the phone steady and use Star check first."
        case .notEnoughStorage(let bytes):
            return "Not enough free storage. Processing needs about \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) temporarily."
        }
    }
}

enum AstroProcessor {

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

    /// Star check for one test frame.
    static func analyze(data: Data) -> StarReport? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let plane = decodeGray(source: source) else { return nil }
        let stars = StarDetector.detect(plane)
        let peaks = stars.map { $0.peak }.sorted()
        let median = peaks.isEmpty ? 0 : peaks[peaks.count / 2]
        return StarReport(count: stars.count, medianPeak: median, width: plane.width, height: plane.height)
    }

    // MARK: Aligned stacking

    private static func processAligned(urls: [URL], options: AstroOptions,
                                       progress: (Double, String) -> Void) throws -> AstroResult {
        let n = urls.count

        // 1. Stars in every frame.
        var starLists: [[Star]] = []
        var width = 0
        var height = 0
        for (i, url) in urls.enumerated() {
            try Task.checkCancellation()
            progress(0.25 * Double(i) / Double(n), "Finding stars in frame \(i + 1) of \(n)...")
            let stars: [Star] = autoreleasepool { () -> [Star] in
                guard let plane = decodeGray(url: url) else { return [] }
                if width == 0 {
                    width = plane.width
                    height = plane.height
                }
                guard plane.width == width, plane.height == height else { return [] }
                return StarDetector.detect(plane)
            }
            starLists.append(stars)
        }

        // 2. Reference frame: the one with the most stars.
        let counts = starLists.map { $0.count }
        guard let refIndex = counts.indices.max(by: { counts[$0] < counts[$1] }),
              counts[refIndex] >= 8 else {
            throw AstroError.notEnoughStars(counts.max() ?? 0)
        }
        let median = counts.sorted()[n / 2]
        let minCount = max(8, median / 2)
        let reference = starLists[refIndex]

        // 3. Match every other frame to the reference.
        progress(0.25, "Matching stars between frames...")
        var used: [(index: Int, transform: SimilarityTransform)] = []
        used.append((index: refIndex, transform: SimilarityTransform.identity))
        var inlierCounts: [Int] = []
        var worstRms = 0.0
        var maxRotation = 0.0
        var lowStars = 0
        var matchFailed = 0
        for i in 0..<n where i != refIndex {
            try Task.checkCancellation()
            if counts[i] < minCount {
                lowStars += 1
                continue
            }
            guard let m = StarMatcher.match(reference: reference, frame: starLists[i]) else {
                matchFailed += 1
                continue
            }
            used.append((index: i, transform: m.transform))
            inlierCounts.append(m.inliers)
            worstRms = max(worstRms, m.rms)
            maxRotation = max(maxRotation, abs(m.transform.rotationDegrees))
        }
        guard used.count >= 2 else { throw AstroError.alignmentFailed(reference.count) }
        used.sort { $0.index < $1.index }

        // 4. Crop to the common area and check storage.
        guard let crop = StarAlignment.validCrop(transforms: used.map { $0.transform },
                                                 width: width, height: height) else {
            throw AstroError.cropTooSmall
        }
        let frameBytes = Int64(crop.width) * Int64(crop.height) * 4
        let needed = frameBytes * Int64(used.count)
        if let available = availableBytes(), available < needed + 300_000_000 {
            throw AstroError.notEnoughStorage(needed)
        }

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("AstroWork-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        // 5. Warp every used frame into the reference geometry and park it on disk.
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { throw AstroError.renderFailed }
        let context = CIContext(options: [.cacheIntermediates: false])
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(frameBytes), alignment: 16)
        defer { buffer.deallocate() }
        var files: [URL] = []
        for (k, item) in used.enumerated() {
            try Task.checkCancellation()
            progress(0.30 + 0.30 * Double(k) / Double(used.count), "Aligning frame \(k + 1) of \(used.count)...")
            try autoreleasepool {
                try StarAlignment.render(url: urls[item.index], transform: item.transform, crop: crop,
                                         imageHeight: height, context: context, colorSpace: srgb, into: buffer)
                let file = work.appendingPathComponent(String(format: "w%03d.raw", k))
                let data = Data(bytesNoCopy: buffer, count: Int(frameBytes), deallocator: .none)
                try data.write(to: file)
                files.append(file)
            }
        }

        // 6. Combine in horizontal strips.
        let combined = try combine(files: files, width: crop.width, height: crop.height,
                                   clip: options.sigmaClip) { fraction in
            progress(0.60 + 0.20 * fraction, "Stacking frames...")
        }
        var data16 = combined.data

        // 7. Night Landscape: ground from a fixed average of all frames.
        if options.mode == .landscape {
            progress(0.80, "Averaging the ground...")
            if let ground = try staticAverage(urls: urls, crop: crop, imageWidth: width, imageHeight: height) {
                blendGround(sky: &data16, ground: ground, crop: crop, imageHeight: height, horizon: options.horizon)
            }
        }

        let props = properties(of: urls[refIndex])
        let done = try finish(data16: data16, width: crop.width, height: crop.height, properties: props,
                              strength: options.stretch, colorBoost: options.mode.colorBoost,
                              options: options, progress: progress)

        let sortedInliers = inlierCounts.sorted()
        let samples = Double(crop.width) * Double(crop.height) * Double(files.count)
        return AstroResult(
            jpeg: done.jpeg, width: crop.width, height: crop.height,
            framesUsed: files.count, framesTotal: n,
            lowStars: lowStars, matchFailed: matchFailed,
            referenceStars: reference.count,
            medianInliers: sortedInliers.isEmpty ? 0 : sortedInliers[sortedInliers.count / 2],
            rmsPixels: worstRms, maxRotation: maxRotation,
            clippedPercent: samples > 0 ? 100.0 * Double(combined.rejected) / samples : 0,
            liftEV: done.lift, iso: done.iso, shutter: done.shutter
        )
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

        for (i, url) in urls.enumerated() {
            try Task.checkCancellation()
            progress(0.8 * Double(i) / Double(n), "Blending frame \(i + 1) of \(n)...")
            autoreleasepool {
                guard let frame = decodeRGBA(url: url) else {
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
        let done = try finish(data16: data16, width: w, height: h, properties: props,
                              strength: options.stretch * 0.5, colorBoost: 0.0,
                              options: options, progress: progress)
        data16.removeAll()

        return AstroResult(
            jpeg: done.jpeg, width: w, height: h, framesUsed: used, framesTotal: n,
            lowStars: 0, matchFailed: skipped, referenceStars: 0, medianInliers: 0,
            rmsPixels: 0, maxRotation: 0, clippedPercent: 0,
            liftEV: done.lift, iso: done.iso, shutter: done.shutter
        )
    }

    // MARK: Combining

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
        let lumas = UnsafeMutablePointer<Int32>.allocate(capacity: n)
        defer { lumas.deallocate() }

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
                             dst: dst.baseAddress! + y0 * rowBytes, lumas: lumas,
                             clip: useClip, rejected: &rejected)
                y0 += rows
                progress(Double(y0) / Double(height))
            }
        }
        return (out, rejected)
    }

    /// Per pixel: average over frames, optionally skipping frames whose brightness differs
    /// too much from the others (aircraft, satellites, hot pixels).
    private static func combineStrip(src: UnsafePointer<UInt8>, n: Int, pixels: Int, stripBytes: Int,
                                     dst: UnsafeMutablePointer<UInt16>, lumas: UnsafeMutablePointer<Int32>,
                                     clip: Bool, rejected: inout Int) {
        for p in 0..<pixels {
            let o = p * 4
            var sr: Int32 = 0
            var sg: Int32 = 0
            var sb: Int32 = 0
            var count: Int32 = 0

            if clip {
                var sum = 0
                var sum2 = 0
                for k in 0..<n {
                    let q = src + k * stripBytes + o
                    let l = (Int32(q[0]) * 77 + Int32(q[1]) * 150 + Int32(q[2]) * 29) >> 8
                    lumas[k] = l
                    sum += Int(l)
                    sum2 += Int(l) * Int(l)
                }
                let mean = Double(sum) / Double(n)
                let variance = max(Double(sum2) / Double(n) - mean * mean, 0)
                let sd = max(variance.squareRoot(), 3.0 + 0.04 * mean)
                let limit = 2.8 * sd
                for k in 0..<n where abs(Double(lumas[k]) - mean) <= limit {
                    let q = src + k * stripBytes + o
                    sr += Int32(q[0])
                    sg += Int32(q[1])
                    sb += Int32(q[2])
                    count += 1
                }
                rejected += n - Int(count)
            }
            if count == 0 {
                for k in 0..<n {
                    let q = src + k * stripBytes + o
                    sr += Int32(q[0])
                    sg += Int32(q[1])
                    sb += Int32(q[2])
                }
                count = Int32(n)
            }
            let c = UInt32(count)
            dst[o] = UInt16((UInt32(sr) * 257 + c / 2) / c)
            dst[o + 1] = UInt16((UInt32(sg) * 257 + c / 2) / c)
            dst[o + 2] = UInt16((UInt32(sb) * 257 + c / 2) / c)
            dst[o + 3] = 65535
        }
    }

    // MARK: Landscape ground

    private static func staticAverage(urls: [URL], crop: CropRect,
                                      imageWidth: Int, imageHeight: Int) throws -> [UInt16]? {
        var sum = [UInt16](repeating: 0, count: crop.width * crop.height * 4)
        var count = 0
        for url in urls {
            try Task.checkCancellation()
            autoreleasepool {
                guard let frame = decodeRGBA(url: url),
                      frame.width == imageWidth, frame.height == imageHeight else { return }
                frame.pixels.withUnsafeBufferPointer { src in
                    sum.withUnsafeMutableBufferPointer { dst in
                        for y in 0..<crop.height {
                            var s = ((crop.y + y) * imageWidth + crop.x) * 4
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

    private static func blendGround(sky: inout [UInt16], ground: [UInt16], crop: CropRect,
                                    imageHeight: Int, horizon: Double) {
        let feather = 0.04
        let rowCount = crop.width * 4
        for y in 0..<crop.height {
            let position = Double(crop.y + y) / Double(imageHeight)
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

    // MARK: Stretch and output

    private static func percentile(_ hist: [Int], _ q: Double, total: Int) -> Double {
        let target = Int(Double(total) * q)
        var acc = 0
        for (i, c) in hist.enumerated() {
            acc += c
            if acc > target { return (Double(i) + 0.5) / Double(hist.count) }
        }
        return 1.0
    }

    /// Per-channel black point (removes the sky glow and color cast), a white point that keeps stars,
    /// and a gamma that brings the sky background up to a visible level.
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
                    luma[(r * 77 + g * 150 + b * 29) >> 14] += 1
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
        let medN = min(max((med - averageBlack) / max(w - averageBlack, 0.05), 0.002), 1.0)
        let target = 0.16 + 0.12 * s
        var gamma = 1.0
        if medN < target { gamma = max(log(target) / log(medN), 0.4) }
        let g = 1.0 - (1.0 - gamma) * min(1.0, s * 1.25)

        var luts: [[UInt16]] = []
        for c in 0..<3 {
            var lut = [UInt16](repeating: 0, count: 65536)
            let b = blacks[c]
            for i in 0..<65536 {
                let x = Double(i) / 65535.0
                var y = min(max((x - b) / max(w - b, 0.05), 0), 1)
                y = pow(y, g)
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
        let saturation = 1.0 + min(0.3, (1.0 - g) * 0.5) + colorBoost * s
        return (lift, saturation)
    }

    private static func finish(data16: [UInt16], width: Int, height: Int, properties props: [String: Any],
                               strength: Double, colorBoost: Double, options: AstroOptions,
                               progress: (Double, String) -> Void) throws
        -> (jpeg: Data, lift: Double, iso: Double?, shutter: Double?) {

        try Task.checkCancellation()
        progress(0.84, "Stretching brightness...")
        var data = data16
        let tone = stretch(&data, width: width, height: height, strength: strength, colorBoost: colorBoost)
        try Task.checkCancellation()

        progress(0.90, "Finishing image...")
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
        return (mutable as Data, tone.lift, iso, shutter)
    }

    // MARK: Decoding helpers

    private static func availableBytes() -> Int64? {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    private static func properties(of url: URL) -> [String: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [:] }
        return (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
    }

    private static func decodeGray(url: URL) -> GrayPlane? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return decodeGray(source: source)
    }

    /// Pixels in sensor orientation (the orientation tag is ignored), like the frames rendered later.
    private static func decodeGray(source: CGImageSource) -> GrayPlane? {
        guard let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let w = cg.width
        let h = cg.height
        var gray = [UInt8](repeating: 0, count: w * h)
        let ok = gray.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? GrayPlane(width: w, height: h, pixels: gray) : nil
    }

    private struct RGBAFrame {
        let pixels: [UInt8]
        let width: Int
        let height: Int
        let properties: [String: Any]
    }

    private static func decodeRGBA(url: URL) -> RGBAFrame? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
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
