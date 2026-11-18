import Foundation

struct GrayPlane {
    let width: Int
    let height: Int
    var pixels: [UInt8]
}

struct ShiftEstimate {
    let dx: Int
    let dy: Int
    let confidence: Double
    let reliable: Bool
}

/// Translation-only alignment. Convention: reference(x, y) matches frame(x + dx, y + dy).
enum FrameAligner {
    static let levels = 5

    static func gray(fromRGBA rgba: [UInt8], width: Int, height: Int) -> GrayPlane {
        var out = [UInt8](repeating: 0, count: width * height)
        rgba.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                var s = 0
                for i in 0..<(width * height) {
                    let r = Int(src[s])
                    let g = Int(src[s + 1])
                    let b = Int(src[s + 2])
                    dst[i] = UInt8((r * 77 + g * 150 + b * 29) >> 8)
                    s += 4
                }
            }
        }
        return GrayPlane(width: width, height: height, pixels: out)
    }

    static func halved(_ p: GrayPlane) -> GrayPlane {
        let w = p.width / 2
        let h = p.height / 2
        var out = [UInt8](repeating: 0, count: w * h)
        let stride = p.width
        p.pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<h {
                    let r0 = (2 * y) * stride
                    let r1 = r0 + stride
                    for x in 0..<w {
                        let a = Int(src[r0 + 2 * x]) + Int(src[r0 + 2 * x + 1])
                            + Int(src[r1 + 2 * x]) + Int(src[r1 + 2 * x + 1])
                        dst[y * w + x] = UInt8((a + 2) >> 2)
                    }
                }
            }
        }
        return GrayPlane(width: w, height: h, pixels: out)
    }

    /// Index 0 is full size; each next level is half the size of the previous one.
    static func pyramid(_ base: GrayPlane) -> [GrayPlane] {
        var result = [base]
        while result.count < levels, let last = result.last, min(last.width, last.height) / 2 >= 64 {
            result.append(halved(last))
        }
        return result
    }

    static func estimate(reference: [GrayPlane], frame: [GrayPlane]) -> ShiftEstimate {
        let failed = ShiftEstimate(dx: 0, dy: 0, confidence: 0, reliable: false)
        let top = min(reference.count, frame.count) - 1
        guard top >= 0 else { return failed }

        var bestDX = 0
        var bestDY = 0
        var bound = 0
        var confidence = 0.0

        for level in stride(from: top, through: 0, by: -1) {
            let r = reference[level]
            let f = frame[level]
            guard r.width == f.width, r.height == f.height else { return failed }

            let radius: Int
            let centerX: Int
            let centerY: Int
            if level == top {
                radius = 8
                centerX = 0
                centerY = 0
                bound = 8
            } else {
                radius = 2
                centerX = bestDX * 2
                centerY = bestDY * 2
                bound = bound * 2 + 2
            }

            let ww = min(512, r.width - 2 * bound - 2)
            let wh = min(512, r.height - 2 * bound - 2)
            guard ww >= 24, wh >= 24 else { return failed }
            let x0 = (r.width - ww) / 2
            let y0 = (r.height - wh) / 2

            var minCost = Int.max
            var sumCost = 0
            var count = 0
            var candX = centerX
            var candY = centerY

            r.pixels.withUnsafeBufferPointer { rp in
                f.pixels.withUnsafeBufferPointer { fp in
                    for dy in (centerY - radius)...(centerY + radius) {
                        for dx in (centerX - radius)...(centerX + radius) {
                            let cost = sad(rp, fp, width: r.width, x0: x0, y0: y0,
                                           ww: ww, wh: wh, dx: dx, dy: dy)
                            sumCost += cost
                            count += 1
                            if cost < minCost {
                                minCost = cost
                                candX = dx
                                candY = dy
                            }
                        }
                    }
                }
            }

            bestDX = candX
            bestDY = candY

            if level == top {
                // A best match on the edge of the search area means the real shift is probably larger.
                if abs(bestDX) == radius || abs(bestDY) == radius { return failed }
                if sumCost > 0, count > 0 {
                    confidence = 1.0 - Double(minCost) / (Double(sumCost) / Double(count))
                }
            }
        }

        return ShiftEstimate(dx: bestDX, dy: bestDY, confidence: confidence, reliable: true)
    }

    private static func sad(_ rp: UnsafeBufferPointer<UInt8>, _ fp: UnsafeBufferPointer<UInt8>,
                            width: Int, x0: Int, y0: Int, ww: Int, wh: Int,
                            dx: Int, dy: Int) -> Int {
        var total = 0
        for y in y0..<(y0 + wh) {
            let rRow = y * width + x0
            let fRow = (y + dy) * width + x0 + dx
            for x in 0..<ww {
                let d = Int(rp[rRow + x]) - Int(fp[fRow + x])
                total += d < 0 ? -d : d
            }
        }
        return total
    }
}
