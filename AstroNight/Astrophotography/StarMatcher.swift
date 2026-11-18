import Foundation

/// Maps frame coordinates to reference coordinates:
/// x' = a*x - b*y + tx, y' = b*x + a*y + ty (rotation and translation, scale kept near 1).
struct SimilarityTransform: Equatable {
    var a: Double = 1
    var b: Double = 0
    var tx: Double = 0
    var ty: Double = 0

    static let identity = SimilarityTransform()

    func apply(x: Double, y: Double) -> (x: Double, y: Double) {
        (a * x - b * y + tx, b * x + a * y + ty)
    }

    var scale: Double { (a * a + b * b).squareRoot() }
    var rotationDegrees: Double { atan2(b, a) * 180.0 / Double.pi }
}

struct MatchResult {
    let transform: SimilarityTransform
    let inliers: Int
    let rms: Double
}

enum StarMatcher {
    typealias Pair = (f: Star, r: Star)

    /// Least-squares rotation and translation (plus a scale that must stay near 1).
    static func fit(_ pairs: [Pair]) -> SimilarityTransform? {
        guard pairs.count >= 2 else { return nil }
        let n = Double(pairs.count)
        var pcx = 0.0, pcy = 0.0, qcx = 0.0, qcy = 0.0
        for pr in pairs {
            pcx += pr.f.x; pcy += pr.f.y
            qcx += pr.r.x; qcy += pr.r.y
        }
        pcx /= n; pcy /= n; qcx /= n; qcy /= n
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
        return SimilarityTransform(a: a, b: b,
                                   tx: qcx - (a * pcx - b * pcy),
                                   ty: qcy - (b * pcx + a * pcy))
    }

    /// For every frame star, the nearest reference star within the tolerance.
    static func pairs(_ t: SimilarityTransform, frame: [Star], reference: [Star], tolerance: Double) -> [Pair] {
        let tol2 = tolerance * tolerance
        var result: [Pair] = []
        for f in frame {
            let m = t.apply(x: f.x, y: f.y)
            var best = tol2
            var found: Star?
            for r in reference {
                let dx = r.x - m.x
                let dy = r.y - m.y
                let d = dx * dx + dy * dy
                if d < best {
                    best = d
                    found = r
                }
            }
            if let r = found { result.append((f, r)) }
        }
        return result
    }

    static func rms(_ t: SimilarityTransform, _ pairs: [Pair]) -> Double {
        guard !pairs.isEmpty else { return 0 }
        var total = 0.0
        for pr in pairs {
            let m = t.apply(x: pr.f.x, y: pr.f.y)
            let dx = pr.r.x - m.x
            let dy = pr.r.y - m.y
            total += dx * dx + dy * dy
        }
        return (total / Double(pairs.count)).squareRoot()
    }

    /// Tries pairs of bright stars with equal distance in both images, and keeps the hypothesis
    /// that explains the most stars. Returns nil when no consistent match exists.
    static func match(reference: [Star], frame: [Star],
                      tolerance: Double = 3.0, minBaseline: Double = 100) -> MatchResult? {
        let R = Array(reference.prefix(30))
        let F = Array(frame.prefix(50))
        guard R.count >= 6, F.count >= 6 else { return nil }

        var best: [Pair] = []
        let early = Int(0.8 * Double(min(R.count, F.count)))

        outer: for i in 0..<R.count {
            for j in (i + 1)..<R.count {
                let rdx = R[j].x - R[i].x
                let rdy = R[j].y - R[i].y
                let rd = (rdx * rdx + rdy * rdy).squareRoot()
                if rd < minBaseline { continue }
                for k in 0..<F.count {
                    for l in 0..<F.count where l != k {
                        let fdx = F[l].x - F[k].x
                        let fdy = F[l].y - F[k].y
                        let fd = (fdx * fdx + fdy * fdy).squareRoot()
                        if abs(fd - rd) > 0.006 * rd + 1.5 { continue }
                        guard let t = fit([(F[k], R[i]), (F[l], R[j])]),
                              abs(t.rotationDegrees) <= 12 else { continue }
                        let found = pairs(t, frame: F, reference: R, tolerance: tolerance)
                        if found.count > best.count {
                            best = found
                            if best.count >= early { break outer }
                        }
                    }
                }
            }
        }

        let needed = max(6, Int(0.15 * Double(min(reference.count, frame.count))))
        guard best.count >= 6 else { return nil }

        // Refine on all stars, tightening the tolerance.
        var current = best
        var transform = SimilarityTransform.identity
        for round in 0..<3 {
            guard let t = fit(current) else { return nil }
            transform = t
            current = pairs(t, frame: frame, reference: reference, tolerance: round == 0 ? tolerance : 2.0)
            if current.count < 2 { return nil }
        }
        guard let finalTransform = fit(current) else { return nil }
        transform = finalTransform

        guard current.count >= needed, abs(transform.scale - 1.0) <= 0.01 else { return nil }
        return MatchResult(transform: transform, inliers: current.count, rms: rms(transform, current))
    }
}
