import Foundation

struct ShiftLevel {
    let width: Int
    let height: Int
    let data: [Int16]
}

struct SkyShiftEstimate {
    let tx: Double
    let ty: Double
    /// 0 means no clear match, closer to 1 means a clear match.
    let confidence: Double
}

/// Fallback when there are too few stars: estimates the shift between two frames from image detail
/// (gradient maps on a pyramid, coarse to fine, with sub-pixel refinement).
enum ImageShift {
    /// Index 0 is the coarsest level.
    static func pyramid(_ plane: SkyPlane, levels: Int = 5) -> [ShiftLevel] {
        var planes: [SkyPlane] = [plane]
        for _ in 1..<levels {
            guard let last = planes.last, last.width >= 64, last.height >= 64 else { break }
            planes.append(halve(last))
        }
        return planes.reversed().map { gradient($0) }
    }

    /// A frame point (x, y) corresponds to the reference point (x + tx, y + ty).
    static func estimate(reference: [ShiftLevel], frame: [ShiftLevel],
                         searchFraction: Double = 0.12) -> SkyShiftEstimate? {
        guard reference.count == frame.count,
              let coarseRef = reference.first, let coarseFrame = frame.first,
              coarseRef.width == coarseFrame.width, coarseRef.height == coarseFrame.height,
              coarseRef.width >= 16, coarseRef.height >= 16 else { return nil }

        let range = max(2, Int((Double(coarseRef.width) * searchFraction).rounded(.up)))
        var bestDX = 0
        var bestDY = 0
        var bestSAD = Double.greatestFiniteMagnitude
        var total = 0.0
        var tested = 0.0
        for dy in -range...range {
            for dx in -range...range {
                let s = sad(coarseRef, coarseFrame, dx: dx, dy: dy, step: 1)
                if s < 0 { continue }
                total += s
                tested += 1
                if s < bestSAD {
                    bestSAD = s
                    bestDX = dx
                    bestDY = dy
                }
            }
        }
        guard tested > 0, total > 0 else { return nil }
        let confidence = 1.0 - bestSAD / (total / tested)

        var cx = bestDX
        var cy = bestDY
        if reference.count > 1 {
            for level in 1..<reference.count {
                cx *= 2
                cy *= 2
                let step = reference[level].width > 700 ? 2 : 1
                var localBest = Double.greatestFiniteMagnitude
                var nx = cx
                var ny = cy
                for dy in (cy - 2)...(cy + 2) {
                    for dx in (cx - 2)...(cx + 2) {
                        let s = sad(reference[level], frame[level], dx: dx, dy: dy, step: step)
                        if s >= 0 && s < localBest {
                            localBest = s
                            nx = dx
                            ny = dy
                        }
                    }
                }
                cx = nx
                cy = ny
            }
        }

        let last = reference.count - 1
        let step = reference[last].width > 700 ? 2 : 1
        let s0 = sad(reference[last], frame[last], dx: cx, dy: cy, step: step)
        let sxm = sad(reference[last], frame[last], dx: cx - 1, dy: cy, step: step)
        let sxp = sad(reference[last], frame[last], dx: cx + 1, dy: cy, step: step)
        let sym = sad(reference[last], frame[last], dx: cx, dy: cy - 1, step: step)
        let syp = sad(reference[last], frame[last], dx: cx, dy: cy + 1, step: step)
        let fx = Double(cx) + parabola(sxm, s0, sxp)
        let fy = Double(cy) + parabola(sym, s0, syp)
        return SkyShiftEstimate(tx: fx, ty: fy, confidence: confidence)
    }

    // MARK: Helpers

    private static func halve(_ p: SkyPlane) -> SkyPlane {
        let w = p.width / 2
        let h = p.height / 2
        var out = [UInt8](repeating: 0, count: w * h)
        let stride = p.width
        p.pixels.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { d in
                for y in 0..<h {
                    for x in 0..<w {
                        let i = (2 * y) * stride + 2 * x
                        let sum = Int(s[i]) + Int(s[i + 1]) + Int(s[i + stride]) + Int(s[i + stride + 1])
                        d[y * w + x] = UInt8((sum + 2) / 4)
                    }
                }
            }
        }
        return SkyPlane(width: w, height: h, pixels: out)
    }

    private static func gradient(_ p: SkyPlane) -> ShiftLevel {
        let w = p.width
        let h = p.height
        var out = [Int16](repeating: 0, count: w * h)
        if w > 2 && h > 2 {
            p.pixels.withUnsafeBufferPointer { s in
                out.withUnsafeMutableBufferPointer { d in
                    for y in 1..<(h - 1) {
                        for x in 1..<(w - 1) {
                            let i = y * w + x
                            let gx = Int(s[i + 1]) - Int(s[i - 1])
                            let gy = Int(s[i + w]) - Int(s[i - w])
                            d[i] = Int16(min(abs(gx) + abs(gy), 255))
                        }
                    }
                }
            }
        }
        return ShiftLevel(width: w, height: h, data: out)
    }

    /// Mean absolute difference between the reference at (x + dx, y + dy) and the frame at (x, y).
    private static func sad(_ r: ShiftLevel, _ f: ShiftLevel, dx: Int, dy: Int, step: Int) -> Double {
        let w = r.width
        let h = r.height
        let x0 = max(0, -dx)
        let x1 = min(w, w - dx)
        let y0 = max(0, -dy)
        let y1 = min(h, h - dy)
        guard x1 - x0 > w / 2, y1 - y0 > h / 2 else { return -1 }
        var total = 0
        var count = 0
        r.data.withUnsafeBufferPointer { rp in
            f.data.withUnsafeBufferPointer { fp in
                var y = y0
                while y < y1 {
                    let frameRow = y * w
                    let refRow = (y + dy) * w + dx
                    var x = x0
                    while x < x1 {
                        total += abs(Int(fp[frameRow + x]) - Int(rp[refRow + x]))
                        count += 1
                        x += step
                    }
                    y += step
                }
            }
        }
        return count > 0 ? Double(total) / Double(count) : -1
    }

    private static func parabola(_ a: Double, _ b: Double, _ c: Double) -> Double {
        guard a >= 0, b >= 0, c >= 0 else { return 0 }
        let denominator = a - 2 * b + c
        guard denominator > 1e-9 else { return 0 }
        return min(max(0.5 * (a - c) / denominator, -0.5), 0.5)
    }
}
