import XCTest
@testable import AstroNight

final class ImageShiftTests: XCTestCase {
    private let width = 512
    private let height = 384

    /// A textured sky (many broad stars) rendered with a given offset.
    private func texture(offsetX: Double, offsetY: Double, seed: UInt64, noiseSeed: UInt64 = 77) -> SkyPlane {
        var layout = TestRandom(seed: seed)
        let stars = SyntheticSky.stars(count: 250, width: 640, height: 520, margin: 0,
                                       minSeparation: 0, random: &layout)
        let moved = stars.map { SyntheticStar(x: $0.x + offsetX, y: $0.y + offsetY, amplitude: $0.amplitude) }
        var noise = TestRandom(seed: seed &+ noiseSeed)
        return SyntheticSky.render(stars: moved, width: width, height: height, sigma: 2.2, noise: 3, random: &noise)
    }

    func testPyramidIsOrderedCoarseToFine() {
        let levels = ImageShift.pyramid(texture(offsetX: 0, offsetY: 0, seed: 1))
        // 512 x 384 -> 256 x 192 -> 128 x 96 -> 64 x 48 (halving stops once a side drops below 64).
        XCTAssertEqual(levels.count, 4)
        XCTAssertEqual(levels.last?.width, width)
        XCTAssertEqual(levels.last?.height, height)
        for i in 1..<levels.count {
            XCTAssertEqual(levels[i].width, levels[i - 1].width * 2)
        }
    }

    func testEstimatesKnownShift() {
        for seed in [1, 2, 3] as [UInt64] {
            // The frame shows the reference content moved by (-7, +4): frame(x, y) = reference(x + 7, y - 4).
            let reference = ImageShift.pyramid(texture(offsetX: 0, offsetY: 0, seed: seed))
            let frame = ImageShift.pyramid(texture(offsetX: -7, offsetY: 4, seed: seed, noiseSeed: 991))
            guard let e = ImageShift.estimate(reference: reference, frame: frame) else {
                XCTFail("seed \(seed): no estimate")
                continue
            }
            XCTAssertEqual(e.tx, 7, accuracy: 0.3, "seed \(seed)")
            XCTAssertEqual(e.ty, -4, accuracy: 0.3, "seed \(seed)")
            XCTAssertGreaterThan(e.confidence, 0.3, "seed \(seed)")
        }
    }

    func testIdenticalImagesGiveZeroShift() {
        let plane = texture(offsetX: 0, offsetY: 0, seed: 4)
        let levels = ImageShift.pyramid(plane)
        guard let e = ImageShift.estimate(reference: levels, frame: levels) else { return XCTFail("no estimate") }
        XCTAssertEqual(e.tx, 0, accuracy: 0.05)
        XCTAssertEqual(e.ty, 0, accuracy: 0.05)
    }

    func testMismatchedPyramidsGiveNoEstimate() {
        let big = ImageShift.pyramid(texture(offsetX: 0, offsetY: 0, seed: 5))
        let small = ImageShift.pyramid(SkyPlane(width: 128, height: 96, pixels: [UInt8](repeating: 20, count: 128 * 96)))
        XCTAssertNil(ImageShift.estimate(reference: big, frame: small))
    }
}
