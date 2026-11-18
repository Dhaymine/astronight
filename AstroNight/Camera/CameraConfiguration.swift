import Foundation

enum ExposureMode: String, CaseIterable {
    case auto, manual
}

enum FocusMode: String, CaseIterable {
    case auto, manual
}

enum WhiteBalanceMode: String, CaseIterable {
    case auto, manual
}

/// What the user asked the camera to do. Values are clamped to the real hardware limits when applied.
struct CameraConfiguration: Equatable {
    var exposureMode: ExposureMode = .auto
    var iso: Float = 100
    var shutterSeconds: Double = 1.0 / 30.0
    var exposureBias: Float = 0
    var exposureLocked = false

    var focusMode: FocusMode = .auto
    /// 0 = nearest focus, 1 = farthest focus this lens can reach.
    var lensPosition: Float = 1.0
    var focusLocked = false

    var whiteBalanceMode: WhiteBalanceMode = .auto
    var temperature: Float = 5500
    var tint: Float = 0
}

enum CameraFormat {
    static func shutter(_ seconds: Double) -> String {
        guard seconds > 0 else { return "-" }
        if seconds >= 0.5 { return String(format: "%.1f s", seconds) }
        return "1/\(Int((1.0 / seconds).rounded()))"
    }

    static func iso(_ value: Float) -> String {
        "ISO \(Int(value.rounded()))"
    }

    static func ev(_ value: Float) -> String {
        String(format: "%+.1f EV", value)
    }
}
