import Foundation

struct Star: Hashable {
    let x: Double
    let y: Double
    let flux: Double
    let peak: Double
}

/// Finds point-like bright objects on a grayscale image (x to the right, y downward, pixel centers at integers).
enum StarDetector {
    private static let blockShift = 6

    static func detect(_ plane: GrayPlane, maxStars: Int = 150, sigmaFactor: Double = 5.0) -> [Star] {
        let w = plane.width
        let h = plane.height
        guard w > 32, h > 32, plane.pixels.count >= w * h else { return [] }

        let bs = 1 << blockShift
        let bw = (w + bs - 1) / bs
        let bh = (h + bs - 1) / bs
        var background = [Int](repeating: 0, count: bw * bh)
        var threshold = [Int](repeating: 255, count: bw * bh)
        var candidates: [Star] = []

        plane.pixels.withUnsafeBufferPointer { p in
            // 1. Sky background and noise per block, ignoring bright pixels on a second pass.
            func stats(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, cut: Int) -> (mean: Double, sd: Double, n: Int) {
                var n = 0
                var sum = 0
                var sum2 = 0
                var y = y0
                while y < y1 {
                    var x = x0
                    while x < x1 {
                        let v = Int(p[y * w + x])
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
                let mean = Double(sum) / Double(n)
                let variance = max(Double(sum2) / Double(n) - mean * mean, 0)
                return (mean, variance.squareRoot(), n)
            }

            for by in 0..<bh {
                for bx in 0..<bw {
                    let x0 = bx * bs
                    let y0 = by * bs
                    let x1 = min(x0 + bs, w)
                    let y1 = min(y0 + bs, h)
                    let first = stats(x0, y0, x1, y1, cut: 255)
                    guard first.n > 0 else { continue }
                    var mean = first.mean
                    var sd = first.sd
                    let second = stats(x0, y0, x1, y1, cut: Int(mean + 2.5 * sd))
                    if second.n > 8 {
                        mean = second.mean
                        sd = second.sd
                    }
                    sd = max(sd, 1.5)
                    background[by * bw + bx] = Int(mean.rounded())
                    threshold[by * bw + bx] = min(254, Int((mean + max(sigmaFactor * sd, 10)).rounded()))
                }
            }

            // 2. Local maxima above the threshold.
            let margin = 4
            for y in margin..<(h - margin) {
                let by = y >> blockShift
                let rowBase = y * w
                for x in margin..<(w - margin) {
                    let i = rowBase + x
                    let v = Int(p[i])
                    let bi = by * bw + (x >> blockShift)
                    if v < threshold[bi] { continue }
                    if v <= Int(p[i - 1]) || v <= Int(p[i - w - 1]) || v <= Int(p[i - w]) || v <= Int(p[i - w + 1]) { continue }
                    if v < Int(p[i + 1]) || v < Int(p[i + w - 1]) || v < Int(p[i + w]) || v < Int(p[i + w + 1]) { continue }
                    if candidates.count < 20000,
                       let star = evaluate(p, width: w, x: x, y: y, background: background[bi]) {
                        candidates.append(star)
                    }
                }
            }
        }

        // 3. Brightest first, with a minimum separation so one blob counts once.
        candidates.sort { $0.flux > $1.flux }
        var kept: [Star] = []
        for s in candidates.prefix(600) {
            if kept.count >= maxStars { break }
            var ok = true
            for k in kept {
                let dx = k.x - s.x
                let dy = k.y - s.y
                if dx * dx + dy * dy < 36 { ok = false; break }
            }
            if ok { kept.append(s) }
        }
        return kept
    }

    private static func evaluate(_ p: UnsafeBufferPointer<UInt8>, width w: Int,
                                 x: Int, y: Int, background: Int) -> Star? {
        let r = 3
        var flux = 0.0
        var sx = 0.0
        var sy = 0.0
        var ring = 0.0
        var ringCount = 0.0
        for dy in -r...r {
            let row = (y + dy) * w + x
            for dx in -r...r {
                let e = Double(max(Int(p[row + dx]) - background, 0))
                flux += e
                sx += e * Double(dx)
                sy += e * Double(dy)
                if abs(dx) == r || abs(dy) == r {
                    ring += e
                    ringCount += 1
                }
            }
        }
        let i = y * w + x
        let peak = Double(Int(p[i]) - background)
        guard flux > 0, peak > 0 else { return nil }

        // Extended objects (moon, lights) stay bright toward the window edge.
        if ring / ringCount > 0.3 * peak { return nil }

        // A real star has a profile. A single hot pixel has dark neighbors.
        let neighbors = max(Int(p[i - 1]) - background, 0) + max(Int(p[i + 1]) - background, 0)
            + max(Int(p[i - w]) - background, 0) + max(Int(p[i + w]) - background, 0)
        if Double(neighbors) / 4.0 < 0.12 * peak { return nil }

        return Star(x: Double(x) + sx / flux, y: Double(y) + sy / flux, flux: flux, peak: peak)
    }
}
