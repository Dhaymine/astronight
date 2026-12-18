import XCTest
@testable import AstroNight

final class StarDetectorTests: XCTestCase {
    private let width = 640
    private let height = 480

    private func nearestDistance(to star: SyntheticStar, in found: [SkyStar]) -> Double {
        found.map { hypot($0.x - star.x, $0.y - star.y) }.min() ?? Double.greatestFiniteMagnitude
    }

    func testFindsSyntheticStarsWithSubPixelAccuracy() {
        for seed in [1, 2, 3] {
            var random = TestRandom(seed: UInt64(seed))
            let stars = SyntheticSky.stars(count: 40, width: width, height: height, margin: 20, random: &random)
            let plane = SyntheticSky.render(stars: stars, width: width, height: height, random: &random)
            let scan = StarDetector.detect(plane, scale: 1, fullWidth: width, fullHeight: height)

            let located = stars.filter { nearestDistance(to: $0, in: scan.stars) < 0.6 }.count
            XCTAssertGreaterThanOrEqual(located, 36, "seed \(seed): only \(located) of 40 stars located")
            XCTAssertLessThanOrEqual(scan.stars.count, stars.count + 8, "seed \(seed): too many false stars")
        }
    }

    func testResultsAreSortedByBrightness() {
        var random = TestRandom(seed: 5)
        let stars = SyntheticSky.stars(count: 30, width: width, height: height, margin: 20, random: &random)
        let plane = SyntheticSky.render(stars: stars, width: width, height: height, random: &random)
        let scan = StarDetector.detect(plane, scale: 1, fullWidth: width, fullHeight: height)
        guard scan.stars.count > 1 else { return XCTFail("Expected several stars") }
        for i in 1..<scan.stars.count {
            XCTAssertGreaterThanOrEqual(scan.stars[i - 1].flux, scan.stars[i].flux)
        }
    }

    func testRespectsMaximumStarCount() {
        var random = TestRandom(seed: 6)
        let stars = SyntheticSky.stars(count: 80, width: width, height: height, margin: 20, random: &random)
        let plane = SyntheticSky.render(stars: stars, width: width, height: height, random: &random)
        let scan = StarDetector.detect(plane, scale: 1, fullWidth: width, fullHeight: height, maxStars: 25)
        XCTAssertEqual(scan.stars.count, 25)
    }

    func testRejectsSingleHotPixels() {
        var random = TestRandom(seed: 7)
        var plane = SyntheticSky.render(stars: [], width: width, height: height, random: &random)
        var pixels = plane.pixels
        var hot: [(Int, Int)] = []
        for _ in 0..<20 {
            let x = 10 + Int(random.uniform(0, Double(width - 20)))
            let y = 10 + Int(random.uniform(0, Double(height - 20)))
            pixels[y * width + x] = 255
            hot.append((x, y))
        }
        plane = SkyPlane(width: width, height: height, pixels: pixels)
        let scan = StarDetector.detect(plane, scale: 1, fullWidth: width, fullHeight: height)

        for (x, y) in hot {
            for s in scan.stars {
                XCTAssertGreaterThan(hypot(s.x - Double(x), s.y - Double(y)), 1.5,
                                     "A hot pixel at (\(x), \(y)) was reported as a star")
            }
        }
        XCTAssertLessThanOrEqual(scan.stars.count, 6, "A noisy empty sky should give almost no stars")
    }

    func testRejectsExtendedObjects() {
        var random = TestRandom(seed: 8)
        let moon = [SyntheticStar(x: 320, y: 240, amplitude: 200)]
        let plane = SyntheticSky.render(stars: moon, width: width, height: height, sigma: 9, random: &random)
        let scan = StarDetector.detect(plane, scale: 1, fullWidth: width, fullHeight: height)
        for s in scan.stars {
            XCTAssertGreaterThan(hypot(s.x - 320, s.y - 240), 20, "A large bright blob was reported as a star")
        }
    }

    func testEmptySkyReportsNoiseAndBackground() {
        var random = TestRandom(seed: 9)
        let plane = SyntheticSky.render(stars: [], width: width, height: height,
                                        noise: 2.5, background: 18, random: &random)
        let scan = StarDetector.detect(plane, scale: 1, fullWidth: width, fullHeight: height)
        XCTAssertLessThanOrEqual(scan.stars.count, 6)
        XCTAssertEqual(scan.background, 18, accuracy: 1.0)
        XCTAssertGreaterThan(scan.noise, 0.4)
        XCTAssertLessThan(scan.noise, 1.6)
    }

    func testTinyImageGivesNoStars() {
        let plane = SkyPlane(width: 32, height: 32, pixels: [UInt8](repeating: 10, count: 32 * 32))
        let scan = StarDetector.detect(plane, scale: 1, fullWidth: 32, fullHeight: 32)
        XCTAssertTrue(scan.stars.isEmpty)
    }

    func testScaleConvertsToFullResolutionCoordinates() {
        var random = TestRandom(seed: 10)
        let star = SyntheticStar(x: 100, y: 80, amplitude: 200)
        let plane = SyntheticSky.render(stars: [star], width: 320, height: 240, random: &random)
        let scan = StarDetector.detect(plane, scale: 2, fullWidth: 640, fullHeight: 480)
        // A plane pixel (x, y) covers full-resolution pixels 2x and 2x + 1: its center is 2x + 0.5.
        let expectedX = (100.0 + 0.5) * 2.0 - 0.5
        let expectedY = (80.0 + 0.5) * 2.0 - 0.5
        let nearest = scan.stars.min { hypot($0.x - expectedX, $0.y - expectedY) < hypot($1.x - expectedX, $1.y - expectedY) }
        XCTAssertNotNil(nearest)
        if let n = nearest {
            XCTAssertEqual(n.x, expectedX, accuracy: 0.5)
            XCTAssertEqual(n.y, expectedY, accuracy: 0.5)
        }
        XCTAssertEqual(scan.width, 640)
        XCTAssertEqual(scan.height, 480)
    }
}
