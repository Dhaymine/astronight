import AVFoundation
import XCTest
@testable import AstroNight

final class LensCatalogTests: XCTestCase {
    private let wide = LensDescriptor(id: "wide", deviceType: .builtInWideAngleCamera, fieldOfView: 63.4)

    /// A telephoto field of view that is exactly `factor` times narrower than the wide one.
    private func tele(_ factor: Double, id: String = "tele") -> LensDescriptor {
        let half = atan(tan(63.4 * Double.pi / 360.0) / factor)
        return LensDescriptor(id: id, deviceType: .builtInTelephotoCamera,
                              fieldOfView: Float(2.0 * half * 180.0 / Double.pi))
    }

    func testMagnificationFromFieldOfView() throws {
        let m = try XCTUnwrap(LensCatalog.magnification(wideFieldOfView: 63.4, lensFieldOfView: 34.0))
        XCTAssertEqual(m, 2.0, accuracy: 0.1)
        XCTAssertNil(LensCatalog.magnification(wideFieldOfView: 0, lensFieldOfView: 34))
        XCTAssertNil(LensCatalog.magnification(wideFieldOfView: 63.4, lensFieldOfView: 0))
        XCTAssertNil(LensCatalog.magnification(wideFieldOfView: 63.4, lensFieldOfView: 180))
    }

    func testLabels() {
        XCTAssertEqual(LensCatalog.label(for: 1), "1x")
        XCTAssertEqual(LensCatalog.label(for: 2), "2x")
        XCTAssertEqual(LensCatalog.label(for: 0.5), "0.5x")
        XCTAssertEqual(LensCatalog.label(for: 2.5), "2.5x")
        XCTAssertEqual(LensCatalog.roundedToHalf(2.02), 2.0)
        XCTAssertEqual(LensCatalog.roundedToHalf(2.68), 2.5)
        XCTAssertEqual(LensCatalog.roundedToHalf(0.465), 0.5)
    }

    func testWideAndTelephotoIphone() {
        let lenses = LensCatalog.build(from: [wide, tele(2.0)])
        XCTAssertEqual(lenses.map { $0.kind }, [.wide, .telephoto])
        XCTAssertEqual(lenses.map { $0.label }, ["1x", "2x"])
        XCTAssertEqual(lenses.map { $0.name }, ["Wide", "Telephoto"])
        XCTAssertTrue(lenses.allSatisfy { $0.isAvailable })
        XCTAssertEqual(lenses[1].id, "tele")
    }

    func testTelephotoLabelFollowsTheRealLens() {
        XCTAssertEqual(LensCatalog.build(from: [wide, tele(3.0)])[1].label, "3x")
        XCTAssertEqual(LensCatalog.build(from: [wide, tele(2.5)])[1].label, "2.5x")
        XCTAssertEqual(LensCatalog.build(from: [wide, tele(5.0)])[1].label, "5x")
    }

    func testIphoneWithoutTelephotoShowsItAsUnavailableWithAReason() {
        let lenses = LensCatalog.build(from: [wide])
        XCTAssertEqual(lenses.count, 2)
        XCTAssertTrue(lenses[0].isAvailable)
        XCTAssertFalse(lenses[1].isAvailable)
        XCTAssertEqual(lenses[1].kind, .telephoto)
        XCTAssertNotNil(lenses[1].unavailableReason)
        XCTAssertNil(lenses[1].deviceType)
        XCTAssertEqual(lenses[1].label, "-")
    }

    func testUltraWideIsListedOnlyWhenPresent() {
        let ultra = LensDescriptor(id: "ultra", deviceType: .builtInUltraWideCamera, fieldOfView: 106.2)
        let lenses = LensCatalog.build(from: [wide, tele(3.0), ultra])
        XCTAssertEqual(lenses.map { $0.kind }, [.ultraWide, .wide, .telephoto])
        XCTAssertEqual(lenses.map { $0.label }, ["0.5x", "1x", "3x"])
        XCTAssertFalse(LensCatalog.build(from: [wide]).contains { $0.kind == .ultraWide })
    }

    func testImplausibleFieldOfViewFallsBackToTheNominalFactor() {
        // A telephoto that reports the same field of view as the wide lens cannot be 1x.
        let broken = LensDescriptor(id: "tele", deviceType: .builtInTelephotoCamera, fieldOfView: 63.4)
        XCTAssertEqual(LensCatalog.build(from: [wide, broken])[1].label, "2x")
        let unknown = LensDescriptor(id: "tele", deviceType: .builtInTelephotoCamera, fieldOfView: 0)
        XCTAssertEqual(LensCatalog.build(from: [wide, unknown])[1].label, "2x")
    }

    func testNoCamerasGivesNoLenses() {
        XCTAssertTrue(LensCatalog.build(from: []).isEmpty)
    }
}
