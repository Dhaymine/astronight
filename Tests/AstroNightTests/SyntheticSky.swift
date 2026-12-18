import Foundation
@testable import AstroNight

/// Small deterministic random generator (SplitMix64) so every test run sees the same sky.
struct TestRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    mutating func uniform() -> Double {
        Double(next() >> 11) / 9_007_199_254_740_992.0
    }

    mutating func uniform(_ low: Double, _ high: Double) -> Double {
        low + (high - low) * uniform()
    }

    mutating func gaussian() -> Double {
        let u1 = max(uniform(), 1e-12)
        let u2 = uniform()
        return (-2.0 * log(u1)).squareRoot() * cos(2.0 * Double.pi * u2)
    }
}

struct SyntheticStar {
    let x: Double
    let y: Double
    let amplitude: Double
}

extension SkyTransform {
    /// The transform that undoes this one.
    func inverted() -> SkyTransform {
        let d = a * a + b * b
        let ia = a / d
        let ib = -b / d
        return SkyTransform(a: ia, b: ib,
                            tx: -(ia * tx - ib * ty),
                            ty: -(ib * tx + ia * ty))
    }

    /// Rotation about (cx, cy), followed by a shift.
    static func rotation(degrees: Double, aboutX cx: Double, y cy: Double,
                         shiftX: Double = 0, shiftY: Double = 0) -> SkyTransform {
        let theta = degrees * Double.pi / 180.0
        let a = cos(theta)
        let b = sin(theta)
        return SkyTransform(a: a, b: b,
                            tx: cx - (a * cx - b * cy) + shiftX,
                            ty: cy - (b * cx + a * cy) + shiftY)
    }
}

enum SyntheticSky {
    /// Random star positions, brightest first, kept apart from each other.
    static func stars(count: Int, width: Int, height: Int, margin: Double,
                      minSeparation: Double = 10, random: inout TestRandom) -> [SyntheticStar] {
        var result: [SyntheticStar] = []
        var attempts = 0
        while result.count < count && attempts < count * 300 {
            attempts += 1
            let x = random.uniform(margin, Double(width) - margin)
            let y = random.uniform(margin, Double(height) - margin)
            if minSeparation > 0 {
                var tooClose = false
                for s in result where hypot(s.x - x, s.y - y) < minSeparation {
                    tooClose = true
                    break
                }
                if tooClose { continue }
            }
            result.append(SyntheticStar(x: x, y: y, amplitude: random.uniform(60, 220)))
        }
        return result.sorted { $0.amplitude > $1.amplitude }
    }

    /// Gaussian stars on a flat background with Gaussian noise.
    static func render(stars: [SyntheticStar], width: Int, height: Int, sigma: Double = 1.3,
                       noise: Double = 2.5, background: Double = 18,
                       random: inout TestRandom) -> SkyPlane {
        var values = [Double](repeating: background, count: width * height)
        let radius = Int((sigma * 5.0).rounded(.up))
        let twoSigma2 = 2.0 * sigma * sigma
        for s in stars {
            let cx = Int(s.x.rounded(.down))
            let cy = Int(s.y.rounded(.down))
            let x0 = max(cx - radius, 0)
            let x1 = min(cx + radius, width - 1)
            let y0 = max(cy - radius, 0)
            let y1 = min(cy + radius, height - 1)
            if x0 > x1 || y0 > y1 { continue }
            for y in y0...y1 {
                let dy = Double(y) - s.y
                for x in x0...x1 {
                    let dx = Double(x) - s.x
                    values[y * width + x] += s.amplitude * exp(-(dx * dx + dy * dy) / twoSigma2)
                }
            }
        }
        var pixels = [UInt8](repeating: 0, count: width * height)
        for i in 0..<pixels.count {
            let v = values[i] + noise * random.gaussian()
            pixels[i] = UInt8(max(0.0, min(255.0, v.rounded())))
        }
        return SkyPlane(width: width, height: height, pixels: pixels)
    }

    static func skyStars(_ stars: [SyntheticStar]) -> [SkyStar] {
        stars.map { SkyStar(x: $0.x, y: $0.y, flux: $0.amplitude, peak: $0.amplitude) }
    }

    /// The stars a second frame would show if `truth` maps that frame onto the reference.
    /// Some stars are missing, some extra ones appear, and positions carry a small error.
    static func frameStars(reference: [SkyStar], truth: SkyTransform, drop: Double, extra: Int,
                           jitter: Double, width: Int, height: Int,
                           random: inout TestRandom) -> [SkyStar] {
        let inverse = truth.inverted()
        var frame: [SkyStar] = []
        for r in reference {
            if random.uniform() < drop { continue }
            let p = inverse.apply(r.x, r.y)
            frame.append(SkyStar(x: p.x + jitter * random.gaussian(),
                                 y: p.y + jitter * random.gaussian(),
                                 flux: r.flux, peak: r.peak))
        }
        for _ in 0..<extra {
            frame.append(SkyStar(x: random.uniform(0, Double(width)),
                                 y: random.uniform(0, Double(height)),
                                 flux: 30, peak: 30))
        }
        return frame.sorted { $0.flux > $1.flux }
    }

    /// Largest position difference between two transforms over the frame corners and center.
    static func maxError(_ a: SkyTransform, _ b: SkyTransform, width: Int, height: Int) -> Double {
        let w = Double(width)
        let h = Double(height)
        var worst = 0.0
        for p in [(0.0, 0.0), (w, 0.0), (0.0, h), (w, h), (w / 2, h / 2)] {
            let pa = a.apply(p.0, p.1)
            let pb = b.apply(p.0, p.1)
            worst = max(worst, hypot(pa.x - pb.x, pa.y - pb.y))
        }
        return worst
    }
}
