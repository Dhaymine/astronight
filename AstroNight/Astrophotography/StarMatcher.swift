import Foundation

/// Maps frame coordinates to reference coordinates:
/// x' = a*x - b*y + tx, y' = b*x + a*y + ty (rotation and shift, scale kept near 1).
struct SkyTransform: Equatable {
    var a: Double = 1
    var b: Double = 0
    var tx: Double = 0
    var ty: Double = 0

    static let identity = SkyTransform()

    func apply(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        (a * x - b * y + tx, b * x + a * y + ty)
    }

    var scale: Double { (a * a + b * b).squareRoot() }
    var rotationDegrees: Double { atan2(b, a) * 180.0 / Double.pi }
}

struct SkyMatch {
    let transform: SkyTransform
    let inliers: Int
    let rms: Double
}

enum StarMatcher {
    typealias Pair = (f: SkyStar, r: SkyStar)

    // MARK: Entry point

    /// Finds the transform that maps the frame's stars onto the reference's stars.
    /// Returns nil when no consistent match exists.
    static func match(reference: [SkyStar], frame: [SkyStar], width: Int, height: Int) -> SkyMatch? {
        guard reference.count >= 3, frame.count >= 3 else { return nil }
        let maxShift = 0.15 * Double(max(width, height))
        var best: SkyMatch?

        if reference.count >= 6 && frame.count >= 6 {
            let needed = max(6, min(20, Int(0.25 * Double(min(reference.count, frame.count)))))
            let starts = translationCandidates(reference: reference, frame: frame, maxShift: maxShift, minScore: 4)
            for start in starts {
                if let m = refine(start: start, reference: reference, frame: frame),
                   isAcceptable(m, needed: needed) {
                    if best == nil || m.inliers > best!.inliers { best = m }
                }
            }
            if best == nil {
                for start in pairHypotheses(reference: reference, frame: frame) {
                    if let m = refine(start: start, reference: reference, frame: frame),
                       isAcceptable(m, needed: needed) {
                        if best == nil || m.inliers > best!.inliers { best = m }
                    }
                }
            }
            if let b = best { return b }
        }

        // Very few stars: accept a pure shift supported by at least half of the stars (3 at least).
        // With many stars, three coincidences are easy to find by chance, so this is not used then.
        let fewest = min(reference.count, frame.count)
        guard fewest <= 12 else { return nil }
        let sparseNeeded = max(3, (fewest + 1) / 2)
        let sparse = translationCandidates(reference: reference, frame: frame, maxShift: maxShift, minScore: 3)
        for start in sparse {
            let found = nearestPairs(start, frame: frame, reference: reference, tolerance: 3.0)
            if found.count < sparseNeeded { continue }
            var sx = 0.0
            var sy = 0.0
            for p in found {
                sx += p.r.x - p.f.x
                sy += p.r.y - p.f.y
            }
            let t = SkyTransform(a: 1, b: 0, tx: sx / Double(found.count), ty: sy / Double(found.count))
            let again = nearestPairs(t, frame: frame, reference: reference, tolerance: 2.0)
            if again.count >= sparseNeeded {
                let m = SkyMatch(transform: t, inliers: again.count, rms: rms(t, again))
                if m.rms <= 1.6 { return m }
            }
        }
        return nil
    }

    private static func isAcceptable(_ m: SkyMatch, needed: Int) -> Bool {
        m.inliers >= needed && m.rms <= 1.6
    }

    // MARK: Least squares

    static func fit(_ pairs: [Pair]) -> SkyTransform? {
        guard pairs.count >= 2 else { return nil }
        let n = Double(pairs.count)
        var pcx = 0.0, pcy = 0.0, qcx = 0.0, qcy = 0.0
        for pr in pairs {
            pcx += pr.f.x
            pcy += pr.f.y
            qcx += pr.r.x
            qcy += pr.r.y
        }
        pcx /= n
        pcy /= n
        qcx /= n
        qcy /= n
        var re = 0.0, im = 0.0, den = 0.0
        for pr in pairs {
            let px = pr.f.x - pcx
            let py = pr.f.y - pcy
            let qx = pr.r.x - qcx
            let qy = pr.r.y - qcy
            re += qx * px + qy * py
            im += qy * px - qx * py
            den += px * px + py * py
        }
        guard den > 1e-9 else { return nil }
        let a = re / den
        let b = im / den
        return SkyTransform(a: a, b: b,
                            tx: qcx - (a * pcx - b * pcy),
                            ty: qcy - (b * pcx + a * pcy))
    }

    static func nearestPairs(_ t: SkyTransform, frame: [SkyStar], reference: [SkyStar],
                             tolerance: Double) -> [Pair] {
        let tol2 = tolerance * tolerance
        var result: [Pair] = []
        for f in frame {
            let m = t.apply(f.x, f.y)
            var best = tol2
            var found: SkyStar?
            for r in reference {
                let dx = r.x - m.x
                let dy = r.y - m.y
                let d = dx * dx + dy * dy
                if d < best {
                    best = d
                    found = r
                }
            }
            if let r = found { result.append((f: f, r: r)) }
        }
        return result
    }

    static func rms(_ t: SkyTransform, _ pairs: [Pair]) -> Double {
        guard !pairs.isEmpty else { return 0 }
        var total = 0.0
        for pr in pairs {
            let m = t.apply(pr.f.x, pr.f.y)
            let dx = pr.r.x - m.x
            let dy = pr.r.y - m.y
            total += dx * dx + dy * dy
        }
        return (total / Double(pairs.count)).squareRoot()
    }

    // MARK: Refinement

    /// Repeats "pair up, fit, tighten the tolerance" starting from a rough transform.
    static func refine(start: SkyTransform, reference: [SkyStar], frame: [SkyStar]) -> SkyMatch? {
        var t = start
        for tolerance in [5.0, 3.5, 2.5, 2.0, 1.5] {
            let found = nearestPairs(t, frame: frame, reference: reference, tolerance: tolerance)
            guard found.count >= 4, let next = fit(found) else { return nil }
            if abs(next.scale - 1.0) > 0.01 { return nil }
            t = next
        }
        let finalPairs = nearestPairs(t, frame: frame, reference: reference, tolerance: 1.5)
        guard finalPairs.count >= 4 else { return nil }
        return SkyMatch(transform: t, inliers: finalPairs.count, rms: rms(t, finalPairs))
    }

    // MARK: Candidate shifts by voting

    /// Every frame star votes for the shift that would put it on every reference star.
    /// The true shift collects many votes in one bin.
    private static func translationCandidates(reference: [SkyStar], frame: [SkyStar],
                                              maxShift: Double, minScore: Int) -> [SkyTransform] {
        let R = Array(reference.prefix(120))
        let F = Array(frame.prefix(120))
        let bin = 3.0
        let half = Int((maxShift / bin).rounded(.up))
        let side = half * 2 + 1
        guard side >= 5 else { return [] }

        var votes = [UInt16](repeating: 0, count: side * side)
        for f in F {
            for r in R {
                let dx = r.x - f.x
                let dy = r.y - f.y
                if abs(dx) > maxShift || abs(dy) > maxShift { continue }
                let ix = Int((dx / bin).rounded()) + half
                let iy = Int((dy / bin).rounded()) + half
                if ix < 0 || iy < 0 || ix >= side || iy >= side { continue }
                votes[iy * side + ix] &+= 1
            }
        }

        var scored: [(score: Int, ix: Int, iy: Int)] = []
        for iy in 1..<(side - 1) {
            for ix in 1..<(side - 1) {
                var sum = 0
                for oy in -1...1 {
                    for ox in -1...1 {
                        sum += Int(votes[(iy + oy) * side + ix + ox])
                    }
                }
                if sum >= minScore { scored.append((score: sum, ix: ix, iy: iy)) }
            }
        }
        scored.sort { $0.score > $1.score }

        var result: [SkyTransform] = []
        var used: [(Int, Int)] = []
        for item in scored {
            if result.count >= 4 { break }
            if used.contains(where: { abs($0.0 - item.ix) <= 2 && abs($0.1 - item.iy) <= 2 }) { continue }
            used.append((item.ix, item.iy))

            let cx = Double(item.ix - half) * bin
            let cy = Double(item.iy - half) * bin
            var sx = 0.0
            var sy = 0.0
            var n = 0.0
            for f in F {
                for r in R {
                    let dx = r.x - f.x
                    let dy = r.y - f.y
                    if abs(dx - cx) <= bin * 1.5 && abs(dy - cy) <= bin * 1.5 {
                        sx += dx
                        sy += dy
                        n += 1
                    }
                }
            }
            if n > 0 { result.append(SkyTransform(a: 1, b: 0, tx: sx / n, ty: sy / n)) }
        }
        return result
    }

    // MARK: Candidate transforms from star pairs (handles larger rotations)

    private static func pairHypotheses(reference: [SkyStar], frame: [SkyStar]) -> [SkyTransform] {
        let R = Array(reference.prefix(25))
        let F = Array(frame.prefix(40))
        var top: [(count: Int, t: SkyTransform)] = []

        for i in 0..<R.count {
            for j in (i + 1)..<R.count {
                let rdx = R[j].x - R[i].x
                let rdy = R[j].y - R[i].y
                let rd = (rdx * rdx + rdy * rdy).squareRoot()
                if rd < 150 { continue }
                for k in 0..<F.count {
                    for l in 0..<F.count where l != k {
                        let fdx = F[l].x - F[k].x
                        let fdy = F[l].y - F[k].y
                        let fd = (fdx * fdx + fdy * fdy).squareRoot()
                        if abs(fd - rd) > 0.004 * rd + 2.0 { continue }
                        let two: [Pair] = [(f: F[k], r: R[i]), (f: F[l], r: R[j])]
                        guard let t = fit(two), abs(t.rotationDegrees) <= 15 else { continue }
                        let n = nearestPairs(t, frame: F, reference: R, tolerance: 3.0).count
                        if n >= 5 && top.count < 3000 { top.append((count: n, t: t)) }
                    }
                }
            }
        }
        top.sort { $0.count > $1.count }
        return top.prefix(3).map { $0.t }
    }
}
