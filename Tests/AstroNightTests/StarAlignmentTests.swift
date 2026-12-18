import CoreGraphics
import CoreImage
import ImageIO
import XCTest
@testable import AstroNight

final class StarAlignmentTests: XCTestCase {
    private let width = 640
    private let height = 480

    // MARK: Valid crop

    func testIdentityCropOnlyRemovesTheSafetyMargin() {
        let crop = StarAlignment.validCrop(transforms: [.identity], width: width, height: height, divisor: 1)
        XCTAssertEqual(crop, SkyCrop(x: 3, y: 3, width: width - 6, height: height - 6))
    }

    func testCropExcludesAreasNotCoveredByShiftedFrames() {
        let shifted = SkyTransform(a: 1, b: 0, tx: 20, ty: -10)
        let crop = StarAlignment.validCrop(transforms: [.identity, shifted], width: width, height: height, divisor: 1)
        // The shifted frame covers x from 20 to w + 20 and y from -10 to h - 10.
        XCTAssertEqual(crop, SkyCrop(x: 23, y: 3, width: width - 26, height: height - 16))
    }

    func testCropOfRotatedFramesStaysInsideEveryFrame() {
        let transforms = [
            SkyTransform.identity,
            SkyTransform.rotation(degrees: 1.2, aboutX: 320, y: 240, shiftX: 9, shiftY: -5),
            SkyTransform.rotation(degrees: -0.8, aboutX: 320, y: 240, shiftX: -14, shiftY: 11)
        ]
        guard let crop = StarAlignment.validCrop(transforms: transforms, width: width, height: height, divisor: 1) else {
            return XCTFail("a small rotation must leave a usable crop")
        }
        let corners = [(crop.x, crop.y), (crop.x + crop.width, crop.y),
                       (crop.x, crop.y + crop.height), (crop.x + crop.width, crop.y + crop.height)]
        for t in transforms {
            let inverse = t.inverted()
            for c in corners {
                let p = inverse.apply(Double(c.0), Double(c.1))
                XCTAssertGreaterThanOrEqual(p.x, -0.001)
                XCTAssertGreaterThanOrEqual(p.y, -0.001)
                XCTAssertLessThanOrEqual(p.x, Double(width) + 0.001)
                XCTAssertLessThanOrEqual(p.y, Double(height) + 0.001)
            }
        }
    }

    func testCropShrinksWithDivisor() {
        let full = StarAlignment.validCrop(transforms: [.identity], width: width, height: height, divisor: 1)
        let half = StarAlignment.validCrop(transforms: [.identity], width: width, height: height, divisor: 2)
        XCTAssertNotNil(full)
        XCTAssertNotNil(half)
        if let f = full, let h = half {
            XCTAssertEqual(Double(h.width), Double(f.width) / 2, accuracy: 2)
            XCTAssertEqual(Double(h.height), Double(f.height) / 2, accuracy: 2)
        }
    }

    func testCropIsNilWhenFramesBarelyOverlap() {
        let far = SkyTransform(a: 1, b: 0, tx: 600, ty: 0)
        XCTAssertNil(StarAlignment.validCrop(transforms: [.identity, far], width: width, height: height, divisor: 1))
    }

    // MARK: Core Image conversion

    func testCoreImageTransformMatchesStarCoordinates() {
        let t = SkyTransform.rotation(degrees: 3, aboutX: 320, y: 240, shiftX: 12, shiftY: -7)
        let h = 480.0
        let ci = StarAlignment.ciTransform(t, height: height)
        for p in [(40.0, 30.0), (600.0, 450.0), (320.0, 240.0)] {
            let expected = t.apply(p.0, p.1)
            // Star coordinates have y pointing down, Core Image has y pointing up.
            let moved = CGPoint(x: p.0, y: h - p.1).applying(ci)
            XCTAssertEqual(Double(moved.x), expected.x, accuracy: 1e-6)
            XCTAssertEqual(Double(moved.y), h - expected.y, accuracy: 1e-6)
        }
    }

    // MARK: Rendering

    /// Writes a black PNG with a white 5 x 5 square centered on (cx, cy), top-left coordinates.
    private func writeDotImage(width w: Int, height h: Int, cx: Int, cy: Int) throws -> URL {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw XCTSkip("Cannot create a bitmap context")
        }
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        // CGContext has its origin at the bottom-left.
        ctx.fill(CGRect(x: cx - 2, y: h - (cy + 3), width: 5, height: 5))
        guard let image = ctx.makeImage() else { throw XCTSkip("Cannot create an image") }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("astronight-dot-\(UUID().uuidString).png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw XCTSkip("Cannot create a PNG destination")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw XCTSkip("Cannot write the PNG") }
        return url
    }

    /// Brightness-weighted center of the buffer, in buffer pixels (top-left origin).
    private func brightnessCenter(_ buffer: [UInt8], width w: Int, height h: Int) -> (x: Double, y: Double, total: Double) {
        var sum = 0.0
        var sx = 0.0
        var sy = 0.0
        for y in 0..<h {
            for x in 0..<w {
                let v = Double(buffer[(y * w + x) * 4])
                sum += v
                sx += v * Double(x)
                sy += v * Double(y)
            }
        }
        guard sum > 0 else { return (0, 0, 0) }
        return (sx / sum, sy / sum, sum)
    }

    private func render(url: URL, transform: SkyTransform, crop: SkyCrop, imageHeight: Int, divisor: Int) throws -> [UInt8] {
        let context = CIContext()
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var buffer = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        try buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            try StarAlignment.render(url: url, transform: transform, crop: crop, imageHeight: imageHeight,
                                     divisor: divisor, context: context, colorSpace: space, into: base)
        }
        return buffer
    }

    func testRenderMovesStarsToTheirReferencePosition() throws {
        let url = try writeDotImage(width: 200, height: 150, cx: 100, cy: 40)
        defer { try? FileManager.default.removeItem(at: url) }

        // The frame is moved by (+10, -6): the dot lands on (110, 34). The crop starts at (20, 10).
        let crop = SkyCrop(x: 20, y: 10, width: 150, height: 100)
        let buffer = try render(url: url, transform: SkyTransform(a: 1, b: 0, tx: 10, ty: -6),
                                crop: crop, imageHeight: 150, divisor: 1)
        let c = brightnessCenter(buffer, width: crop.width, height: crop.height)
        XCTAssertGreaterThan(c.total, 0, "nothing was rendered")
        XCTAssertEqual(c.x, 110 - 20, accuracy: 0.75)
        XCTAssertEqual(c.y, 34 - 10, accuracy: 0.75)
    }

    func testRenderAtHalfSize() throws {
        let url = try writeDotImage(width: 200, height: 150, cx: 100, cy: 40)
        defer { try? FileManager.default.removeItem(at: url) }

        let crop = SkyCrop(x: 10, y: 5, width: 75, height: 50)
        let buffer = try render(url: url, transform: SkyTransform(a: 1, b: 0, tx: 10, ty: -6),
                                crop: crop, imageHeight: 150, divisor: 2)
        let c = brightnessCenter(buffer, width: crop.width, height: crop.height)
        XCTAssertGreaterThan(c.total, 0, "nothing was rendered")
        XCTAssertEqual(c.x, 55 - 10, accuracy: 1.0)
        XCTAssertEqual(c.y, 17 - 5, accuracy: 1.0)
    }

    func testRenderThrowsForMissingFile() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("astronight-missing.png")
        XCTAssertThrowsError(try render(url: missing, transform: .identity,
                                        crop: SkyCrop(x: 0, y: 0, width: 80, height: 80),
                                        imageHeight: 100, divisor: 1))
    }
}
