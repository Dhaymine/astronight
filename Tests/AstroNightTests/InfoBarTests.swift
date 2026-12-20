import XCTest
@testable import AstroNight

final class InfoBarTests: XCTestCase {
    private func live(iso: Float = 100, shutter: Double = 1.0 / 60.0, focus: Float = 0.5, kelvin: Float = 5234) -> LiveReadout {
        var l = LiveReadout()
        l.iso = iso
        l.shutter = shutter
        l.lensPosition = focus
        l.kelvin = kelvin
        return l
    }

    private func cells(_ config: CameraConfiguration = CameraConfiguration(), live: LiveReadout? = nil,
                       aperture: Float = 1.8, lens: String? = "1x") -> [InfoCell] {
        InfoBar.cells(config: config, live: live ?? self.live(), aperture: aperture, lensLabel: lens)
    }

    func testAutomaticValuesComeFromTheLiveReadout() {
        let c = cells()
        XCTAssertEqual(c.map { $0.label }, ["ISO", "SHUTTER", "APERTURE", "FOCUS", "WB", "LENS"])
        XCTAssertEqual(c.map { $0.value }, ["100", "1/60", "f/1.8", "AF", "5234K", "1x"])
        XCTAssertTrue(c.allSatisfy { !$0.manual })
    }

    func testManualExposureIsMarked() {
        var config = CameraConfiguration()
        config.exposureMode = .manual
        let c = cells(config)
        XCTAssertEqual(c[0].label, "ISO M")
        XCTAssertEqual(c[1].label, "SHUTTER M")
        XCTAssertTrue(c[0].manual)
        XCTAssertTrue(c[1].manual)
        XCTAssertFalse(c[3].manual)
    }

    func testExposureLockIsMarked() {
        var config = CameraConfiguration()
        config.exposureLocked = true
        XCTAssertEqual(cells(config)[0].label, "ISO LOCK")
        XCTAssertFalse(cells(config)[0].manual)
    }

    func testManualFocusShowsTheRealFocusPosition() {
        var config = CameraConfiguration()
        config.focusMode = .manual
        let c = cells(config, live: live(focus: 0.4567))
        XCTAssertEqual(c[3].value, "MF 0.46")
        XCTAssertTrue(c[3].manual)
    }

    func testFocusLock() {
        var config = CameraConfiguration()
        config.focusLocked = true
        XCTAssertEqual(cells(config)[3].value, "AF LOCK")
    }

    func testManualWhiteBalanceIsMarked() {
        var config = CameraConfiguration()
        config.whiteBalanceMode = .manual
        let c = cells(config, live: live(kelvin: 3200))
        XCTAssertEqual(c[4].label, "WB M")
        XCTAssertEqual(c[4].value, "3200K")
        XCTAssertTrue(c[4].manual)
    }

    func testNothingIsInventedBeforeTheCameraReports() {
        let c = cells(live: LiveReadout(), aperture: 0, lens: nil)
        XCTAssertEqual(c.map { $0.value }, ["-", "-", "-", "AF", "-", "-"])
    }

    func testLongShutterIsFormattedInSeconds() {
        XCTAssertEqual(cells(live: live(shutter: 2.0))[1].value, "2.0 s")
    }
}
