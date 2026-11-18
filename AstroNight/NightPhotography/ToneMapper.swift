import Foundation

struct ToneCurve {
    let lut: [UInt16]
    let saturation: Double
    let liftEV: Double
    let isIdentity: Bool
}

/// Automatic levels and shadow lift, computed from the stacked image itself.
/// Scenes that are already bright are left almost untouched.
enum ToneMapper {
    static func makeCurve(data: [UInt16], width: Int, height: Int,
                          frames: Int, strength: Double) -> ToneCurve {
        let identity = ToneCurve(lut: [], saturation: 1.0, liftEV: 0, isIdentity: true)
        let s = min(max(strength, 0), 1)
        guard s > 0.01, width > 8, height > 8 else { return identity }

        var hist = [Int](repeating: 0, count: 1024)
        var samples = 0
        data.withUnsafeBufferPointer { p in
            var y = 0
            while y < height {
                var x = 0
                while x < width {
                    let i = (y * width + x) * 4
                    let luma = (UInt32(p[i]) * 77 + UInt32(p[i + 1]) * 150 + UInt32(p[i + 2]) * 29) >> 8
                    hist[Int(luma >> 6)] += 1
                    samples += 1
                    x += 4
                }
                y += 4
            }
        }
        guard samples > 0 else { return identity }

        func percentile(_ q: Double) -> Double {
            let target = Int(Double(samples) * q)
            var acc = 0
            for (i, c) in hist.enumerated() {
                acc += c
                if acc > target { return (Double(i) + 0.5) / 1024.0 }
            }
            return 1.0
        }

        let lo = percentile(0.002)
        let hi = percentile(0.998)
        let med = percentile(0.5)

        // More stacked frames means cleaner shadows, so a stronger lift is allowed.
        let maxGain = min(4.0, max(1.6, Double(frames).squareRoot() * 1.1))
        let black = min(lo * 0.9, 0.08)
        var white = max(hi, 1.0 / maxGain)
        white = min(max(white, black + 0.2), 1.0)

        let medN = min(max((med - black) / (white - black), 0.001), 1.0)
        let target = 0.26 + 0.10 * s
        var gamma = 1.0
        if medN < target {
            gamma = max(log(target) / log(medN), 0.55)
        }

        let b = black * s
        let w = 1.0 - (1.0 - white) * s
        let g = 1.0 - (1.0 - gamma) * s
        let shape = 0.12 * s

        var lut = [UInt16](repeating: 0, count: 65536)
        for i in 0..<65536 {
            let x = Double(i) / 65535.0
            var y = min(max((x - b) / (w - b), 0), 1)
            y = pow(y, g)
            y = y + shape * (y * y * (3 - 2 * y) - y)
            lut[i] = UInt16(min(max(y, 0), 1) * 65535.0 + 0.5)
        }

        let medIndex = min(max(Int(med * 65535.0), 0), 65535)
        let mapped = Double(lut[medIndex]) / 65535.0
        let liftEV = log2(max(mapped, 0.0001) / max(med, 0.0001))
        let saturation = 1.0 + min(0.25, (1.0 - g) * 0.5 + 0.05 * s)

        return ToneCurve(lut: lut, saturation: saturation, liftEV: liftEV, isIdentity: false)
    }

    static func apply(_ curve: ToneCurve, to data: inout [UInt16]) {
        guard !curve.isIdentity else { return }
        let lut = curve.lut
        let pixels = data.count / 4
        data.withUnsafeMutableBufferPointer { p in
            lut.withUnsafeBufferPointer { t in
                var i = 0
                for _ in 0..<pixels {
                    p[i] = t[Int(p[i])]
                    p[i + 1] = t[Int(p[i + 1])]
                    p[i + 2] = t[Int(p[i + 2])]
                    i += 4
                }
            }
        }
    }
}
