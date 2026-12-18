import XCTest
@testable import AstroNight

final class StarMatcherTests: XCTestCase {
    private let width = 640
    private let height = 480

    private func referenceStars(seed: UInt64, count: Int, random: inout TestRandom) -> [SkyStar] {
        let stars = SyntheticSky.stars(count: count, width: width, height: height, margin: 60,
                                       minSeparation: 0, random: &random)
        return SyntheticSky.skyStars(stars)
    }

    private func assertMatch(truth: SkyTransform, seeds: [UInt64], count: Int = 60,
                             tolerance: Double = 0.6,
                             file: StaticString = #filePath, line: UInt = #line) {
        for seed in seeds {
            var random = TestRandom(seed: seed)
            let reference = referenceStars(seed: seed, count: count, random: &random)
            let frame = SyntheticSky.frameStars(reference: reference, truth: truth, drop: 0.1, extra: 8,
                                                jitter: 0.2, width: width, height: height, random: &random)
            guard let m = StarMatcher.match(reference: reference, frame: frame, width: width, height: height) else {
                XCTFail("seed \(seed): no match found", file: file, line: line)
                continue
            }
            let error = SyntheticSky.maxError(m.transform, truth, width: width, height: height)
            XCTAssertLessThan(error, tolerance, "seed \(seed): alignment error \(error) px", file: file, line: line)
            XCTAssertGreaterThanOrEqual(m.inliers, 30, "seed \(seed): too few inliers", file: file, line: line)
        }
    }

    // MARK: Transform basics

    func testTransformReadouts() {
        let t = SkyTransform.rotation(degrees: 2, aboutX: 0, y: 0)
        XCTAssertEqual(t.rotationDegrees, 2, accuracy: 1e-9)
        XCTAssertEqual(t.scale, 1, accuracy: 1e-12)
        XCTAssertEqual(SkyTransform.identity.rotationDegrees, 0, accuracy: 1e-12)
        let p = SkyTransform(a: 1, b: 0, tx: 5, ty: -3).apply(10, 20)
        XCTAssertEqual(p.x, 15, accuracy: 1e-12)
        XCTAssertEqual(p.y, 17, accuracy: 1e-12)
    }

    func testInverseUndoesTransform() {
        let t = SkyTransform.rotation(degrees: 3, aboutX: 320, y: 240, shiftX: 12, shiftY: -9)
        let p = t.apply(100, 50)
        let back = t.inverted().apply(p.x, p.y)
        XCTAssertEqual(back.x, 100, accuracy: 1e-9)
        XCTAssertEqual(back.y, 50, accuracy: 1e-9)
    }

    // MARK: Least squares

    func testFitRecoversExactTransform() {
        var random = TestRandom(seed: 3)
        let reference = referenceStars(seed: 3, count: 10, random: &random)
        let truth = SkyTransform.rotation(degrees: 2, aboutX: 320, y: 240, shiftX: 5, shiftY: -3)
        let inverse = truth.inverted()
        let pairs: [StarMatcher.Pair] = reference.map { r in
            let p = inverse.apply(r.x, r.y)
            return (f: SkyStar(x: p.x, y: p.y, flux: r.flux, peak: r.peak), r: r)
        }
        guard let fit = StarMatcher.fit(pairs) else { return XCTFail("fit failed") }
        XCTAssertEqual(fit.a, truth.a, accuracy: 1e-9)
        XCTAssertEqual(fit.b, truth.b, accuracy: 1e-9)
        XCTAssertEqual(fit.tx, truth.tx, accuracy: 1e-6)
        XCTAssertEqual(fit.ty, truth.ty, accuracy: 1e-6)
        XCTAssertEqual(StarMatcher.rms(fit, pairs), 0, accuracy: 1e-6)
    }

    func testFitNeedsTwoPairs() {
        let star = SkyStar(x: 1, y: 1, flux: 1, peak: 1)
        XCTAssertNil(StarMatcher.fit([]))
        XCTAssertNil(StarMatcher.fit([(f: star, r: star)]))
    }

    // MARK: Matching

    func testMatchesPureShiftWithMissingAndExtraStars() {
        assertMatch(truth: SkyTransform(a: 1, b: 0, tx: 23.4, ty: -17.8), seeds: [11, 12, 13, 14, 15])
    }

    func testMatchesLargeShift() {
        assertMatch(truth: SkyTransform(a: 1, b: 0, tx: -70, ty: 60), seeds: [21, 22, 23])
    }

    func testMatchesSmallRotation() {
        let truth = SkyTransform.rotation(degrees: 1.5, aboutX: 320, y: 240, shiftX: 10, shiftY: -6)
        assertMatch(truth: truth, seeds: [31, 32, 33, 34, 35])
    }

    func testIdenticalStarListsGiveIdentity() {
        var random = TestRandom(seed: 41)
        let stars = referenceStars(seed: 41, count: 40, random: &random)
        guard let m = StarMatcher.match(reference: stars, frame: stars, width: width, height: height) else {
            return XCTFail("identical lists must match")
        }
        XCTAssertLessThan(SyntheticSky.maxError(m.transform, .identity, width: width, height: height), 0.05)
        XCTAssertEqual(m.inliers, stars.count)
    }

    func testUnrelatedStarFieldsDoNotMatch() {
        for seed in UInt64(100)..<UInt64(120) {
            var random = TestRandom(seed: seed)
            let a = referenceStars(seed: seed, count: 50, random: &random)
            let b = referenceStars(seed: seed + 1000, count: 50, random: &random)
            XCTAssertNil(StarMatcher.match(reference: a, frame: b, width: width, height: height),
                         "seed \(seed): two unrelated star fields were matched")
        }
    }

    func testSparseFieldMatchesPureShift() {
        for seed in UInt64(200)..<UInt64(210) {
            var random = TestRandom(seed: seed)
            let reference = referenceStars(seed: seed, count: 4, random: &random)
            let truth = SkyTransform(a: 1, b: 0, tx: 15.5, ty: -9.25)
            let frame = SyntheticSky.frameStars(reference: reference, truth: truth, drop: 0, extra: 0,
                                                jitter: 0, width: width, height: height, random: &random)
            guard let m = StarMatcher.match(reference: reference, frame: frame, width: width, height: height) else {
                XCTFail("seed \(seed): sparse match failed")
                continue
            }
            XCTAssertEqual(m.transform.tx, 15.5, accuracy: 0.3)
            XCTAssertEqual(m.transform.ty, -9.25, accuracy: 0.3)
        }
    }

    func testTooFewStarsGiveNoMatch() {
        let two = [SkyStar(x: 10, y: 10, flux: 1, peak: 1), SkyStar(x: 50, y: 60, flux: 1, peak: 1)]
        XCTAssertNil(StarMatcher.match(reference: two, frame: two, width: width, height: height))
        XCTAssertNil(StarMatcher.match(reference: [], frame: [], width: width, height: height))
    }

    // MARK: Detection + matching together

    func testRenderedFramesAreDetectedAndAligned() {
        let truth = SkyTransform.rotation(degrees: 1.0, aboutX: 320, y: 240, shiftX: 13.3, shiftY: -8.1)
        let inverse = truth.inverted()
        for seed in [301, 302, 303] as [UInt64] {
            var random = TestRandom(seed: seed)
            // A sky larger than the frame, so stars move in and out at the borders.
            let sky = SyntheticSky.stars(count: 70, width: width + 200, height: height + 200,
                                         margin: 30, random: &random)
            let referenceSky = sky.map { SyntheticStar(x: $0.x - 100, y: $0.y - 100, amplitude: $0.amplitude) }
            let frameSky: [SyntheticStar] = referenceSky.map { s in
                let p = inverse.apply(s.x, s.y)
                return SyntheticStar(x: p.x, y: p.y, amplitude: s.amplitude)
            }
            let referencePlane = SyntheticSky.render(stars: referenceSky, width: width, height: height, random: &random)
            let framePlane = SyntheticSky.render(stars: frameSky, width: width, height: height, random: &random)

            let referenceScan = StarDetector.detect(referencePlane, scale: 1, fullWidth: width, fullHeight: height)
            let frameScan = StarDetector.detect(framePlane, scale: 1, fullWidth: width, fullHeight: height)
            guard let m = StarMatcher.match(reference: referenceScan.stars, frame: frameScan.stars,
                                            width: width, height: height) else {
                XCTFail("seed \(seed): rendered frames did not match")
                continue
            }
            let error = SyntheticSky.maxError(m.transform, truth, width: width, height: height)
            XCTAssertLessThan(error, 0.5, "seed \(seed): alignment error \(error) px")
        }
    }
}
