import Foundation

/// One value in the top information bar.
struct InfoCell: Equatable {
    let label: String
    let value: String
    /// True when the value is set by hand, so it is easy to tell apart from automatic values.
    let manual: Bool
}

/// Builds the top bar from what the camera reports. Values come from the live readout
/// (what the camera is really doing), and the tags (M, LOCK) from the requested mode.
enum InfoBar {
    static func cells(config c: CameraConfiguration, live: LiveReadout,
                      aperture: Float, lensLabel: String?) -> [InfoCell] {
        let ready = live.iso > 0
        let exposureTag = c.exposureMode == .manual ? " M" : (c.exposureLocked ? " LOCK" : "")

        let focusValue: String
        if c.focusMode == .manual {
            focusValue = "MF " + String(format: "%.2f", live.lensPosition)
        } else {
            focusValue = c.focusLocked ? "AF LOCK" : "AF"
        }

        return [
            InfoCell(label: "ISO" + exposureTag,
                     value: ready ? "\(Int(live.iso.rounded()))" : "-",
                     manual: c.exposureMode == .manual),
            InfoCell(label: "SHUTTER" + exposureTag,
                     value: ready ? CameraFormat.shutter(live.shutter) : "-",
                     manual: c.exposureMode == .manual),
            InfoCell(label: "APERTURE",
                     value: aperture > 0 ? String(format: "f/%.1f", aperture) : "-",
                     manual: false),
            InfoCell(label: "FOCUS", value: focusValue, manual: c.focusMode == .manual),
            InfoCell(label: c.whiteBalanceMode == .manual ? "WB M" : "WB",
                     value: live.kelvin > 0 ? "\(Int(live.kelvin.rounded()))K" : "-",
                     manual: c.whiteBalanceMode == .manual),
            InfoCell(label: "LENS", value: lensLabel ?? "-", manual: false)
        ]
    }
}
