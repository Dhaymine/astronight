import Foundation

/// 8-bit grayscale image. Coordinates: x to the right, y downward, pixel centers at integers.
struct SkyPlane {
    let width: Int
    let height: Int
    let pixels: [UInt8]
}

struct SkyStar: Hashable {
    /// Full-resolution coordinates.
    let x: Double
    let y: Double
    let flux: Double
    let peak: Double
}

struct StarScan {
    let stars: [SkyStar]
    let noise: Double
    let background: Double
    let width: Int
    let height: Int
}

/// Finds point-like bright objects. Works on a smoothed copy, estimates the noise per block,
/// and refines each star's position with a weighted centroid.
enum StarDetector {
    private static let blockSize = 48

    /// `scale` converts plane coordinates to full-resolution pixels.
    static func detect(_ plane: SkyPlane, scale: Double, fullWidth: Int, fullHeight: Int,
                       maxStars: Int = 200, sigma: Double = 4.5) -> StarScan {
        let w = plane.width
        let h = plane.height
        let empty = StarScan(stars: [], noise: 0, background: 0, width: fullWidth, height: fullHeight)
        guard w > 64, h > 64, plane.pixels.count >= w * h else { return empty }

        let smooth = smoothed(plane)
        let bs = blockSize
        let bw = (w + bs - 1) / bs
        let bh = (h + bs - 1) / bs
        var blockMean = [Double](repeating: 0, count: bw * bh)
        var thresholds = [Int](repeating: Int.max, count: bw * bh)
        var sds: [Double] = []
        var means: [Double] = []

        smooth.withUnsafeBufferPointer { s in
            for by in 0..<bh {
                for bx in 0..<bw {
                    let x0 = bx * bs
                    let y0 = by * bs
                    let x1 = min(x0 + bs, w)
                    let y1 = min(y0 + bs, h)
                    guard let st = blockStats(s, width: w, x0, y0, x1, y1) else { continue }
                    let index = by * bw + bx
                    blockMean[index] = st.mean
                    let t = st.mean + max(sigma * st.sd, 20.0)
                    thresholds[index] = Int(t.rounded(.up))
                    sds.append(st.sd)
                    means.append(st.mean)
                }
            }
        }
        guard !sds.isEmpty else { return empty }

        var candidates: [SkyStar] = []
        plane.pixels.withUnsafeBufferPointer { p in
            smooth.withUnsafeBufferPointer { s in
                for y in 3..<(h - 3) {
                    let by = y / bs
                    for x in 3..<(w - 3) {
                        let i = y * w + x
                        let bi = by * bw + x / bs
                        let v = Int(s[i])
                        if v < thresholds[bi] { continue }
                        if v <= Int(s[i - 1]) || v <= Int(s[i - w - 1]) || v <= Int(s[i - w]) || v <= Int(s[i - w + 1]) { continue }
                        if v < Int(s[i + 1]) || v < Int(s[i + w - 1]) || v < Int(s[i + w]) || v < Int(s[i + w + 1]) { continue }
                        if candidates.count >= 5000 { continue }
                        if let star = evaluate(p, s, width: w, x: x, y: y,
                                               background: blockMean[bi] / 16.0, scale: scale) {
                            candidates.append(star)
                        }
                    }
                }
            }
        }

        candidates.sort { $0.flux > $1.flux }
        var kept: [SkyStar] = []
        let minSeparation = 4.0 * scale
        let minSeparation2 = minSeparation * minSeparation
        for c in candidates {
            if kept.count >= maxStars { break }
            var ok = true
            for k in kept {
                let dx = k.x - c.x
                let dy = k.y - c.y
                if dx * dx + dy * dy < minSeparation2 {
                    ok = false
                    break
                }
            }
            if ok { kept.append(c) }
        }

        let sortedSd = sds.sorted()
        let sortedMean = means.sorted()
        return StarScan(stars: kept,
                        noise: sortedSd[sortedSd.count / 2] / 16.0,
                        background: sortedMean[sortedMean.count / 2] / 16.0,
                        width: fullWidth, height: fullHeight)
    }

    // MARK: Helpers

    /// [1 2 1] x [1 2 1] smoothing. The result is scaled by 16.
    private static func smoothed(_ plane: SkyPlane) -> [UInt16] {
        let w = plane.width
        let h = plane.height
        var horizontal = [UInt16](repeating: 0, count: w * h)
        var result = [UInt16](repeating: 0, count: w * h)

        plane.pixels.withUnsafeBufferPointer { src in
            horizontal.withUnsafeMutableBufferPointer { t in
                for y in 0..<h {
                    let row = y * w
                    t[row] = UInt16(src[row]) * 4
                    t[row + w - 1] = UInt16(src[row + w - 1]) * 4
                    for x in 1..<(w - 1) {
                        let left = UInt16(src[row + x - 1])
                        let mid = UInt16(src[row + x])
                        let right = UInt16(src[row + x + 1])
                        t[row + x] = left + 2 * mid + right
                    }
                }
            }
        }
        horizontal.withUnsafeBufferPointer { t in
            result.withUnsafeMutableBufferPointer { r in
                for y in 0..<h {
                    let up = max(y - 1, 0) * w
                    let mid = y * w
                    let down = min(y + 1, h - 1) * w
                    for x in 0..<w {
                        let a = t[up + x]
                        let b = t[mid + x]
                        let c = t[down + x]
                        r[mid + x] = a + 2 * b + c
                    }
                }
            }
        }
        return result
    }

    /// Mean and spread of the sky in a block, ignoring bright pixels on a second pass.
    private static func blockStats(_ s: UnsafeBufferPointer<UInt16>, width w: Int,
                                   _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> (mean: Double, sd: Double)? {
        func pass(_ cut: Double) -> (mean: Double, sd: Double, n: Int) {
            var n = 0
            var sum = 0.0
            var sum2 = 0.0
            var y = y0
            while y < y1 {
                var x = x0
                while x < x1 {
                    let v = Double(s[y * w + x])
                    if v <= cut {
                        sum += v
                        sum2 += v * v
                        n += 1
                    }
                    x += 2
                }
                y += 2
            }
            guard n > 0 else { return (0, 0, 0) }
            let mean = sum / Double(n)
            let variance = max(sum2 / Double(n) - mean * mean, 0)
            return (mean, variance.squareRoot(), n)
        }

        let first = pass(Double.greatestFiniteMagnitude)
        guard first.n > 8 else { return nil }
        let second = pass(first.mean + 2.5 * first.sd)
        if second.n > 8 { return (second.mean, max(second.sd, 1.0)) }
        return (first.mean, max(first.sd, 1.0))
    }

    private static func evaluate(_ p: UnsafeBufferPointer<UInt8>, _ s: UnsafeBufferPointer<UInt16>,
                                 width w: Int, x: Int, y: Int, background: Double, scale: Double) -> SkyStar? {
        let i = y * w + x
        let peak = Double(s[i]) / 16.0 - background
        guard peak > 0.5 else { return nil }

        // A single hot pixel has dark neighbors. A star spreads into them.
        // This test must use the raw pixels: the smoothed copy spreads a hot pixel into its
        // neighbors and would let it through.
        let rawPeak = Double(p[i]) - background
        if rawPeak > 0 {
            let around = Double(p[i - 1]) + Double(p[i + 1]) + Double(p[i - w]) + Double(p[i + w])
            if around / 4.0 - background < 0.3 * rawPeak { return nil }
        }

        let r = 2
        var flux = 0.0
        var sx = 0.0
        var sy = 0.0
        var ring = 0.0
        var ringCount = 0.0
        for dy in -r...r {
            let row = (y + dy) * w + x
            for dx in -r...r {
                let e = max(Double(p[row + dx]) - background, 0)
                flux += e
                sx += e * Double(dx)
                sy += e * Double(dy)
                if abs(dx) == r || abs(dy) == r {
                    ring += e
                    ringCount += 1
                }
            }
        }
        guard flux > 0 else { return nil }
        // Extended objects (the moon, street lights) stay bright toward the window edge.
        if ring / ringCount > 0.5 * peak { return nil }

        let cx = Double(x) + sx / flux
        let cy = Double(y) + sy / flux
        return SkyStar(x: (cx + 0.5) * scale - 0.5, y: (cy + 0.5) * scale - 0.5, flux: flux, peak: peak)
    }
}
