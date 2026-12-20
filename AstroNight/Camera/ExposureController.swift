import AVFoundation

private func clamp<T: Comparable>(_ value: T, _ low: T, _ high: T) -> T {
    min(max(value, low), high)
}

/// Applies a CameraConfiguration to a real capture device, respecting hardware limits.
enum ExposureController {
    static func apply(_ c: CameraConfiguration, to device: AVCaptureDevice) throws {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }

        // Exposure
        if c.exposureMode == .manual && device.isExposureModeSupported(.custom) {
            let format = device.activeFormat
            let iso = clamp(c.iso, format.minISO, format.maxISO)
            let seconds = clamp(c.shutterSeconds,
                                format.minExposureDuration.seconds,
                                format.maxExposureDuration.seconds)
            let duration = CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)
            device.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
        } else {
            let bias = clamp(c.exposureBias, device.minExposureTargetBias, device.maxExposureTargetBias)
            if c.exposureLocked && device.isExposureModeSupported(.locked) {
                device.exposureMode = .locked
            } else if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            device.setExposureTargetBias(bias, completionHandler: nil)
        }

        // Focus
        if c.focusMode == .manual && device.isLockingFocusWithCustomLensPositionSupported {
            device.setFocusModeLocked(lensPosition: clamp(c.lensPosition, 0, 1), completionHandler: nil)
        } else if c.focusLocked && device.isFocusModeSupported(.locked) {
            device.focusMode = .locked
        } else if device.isFocusModeSupported(.continuousAutoFocus) {
            device.focusMode = .continuousAutoFocus
        }

        // White balance
        if c.whiteBalanceMode == .manual && device.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
            let values = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                temperature: clamp(c.temperature, 2000, 10000),
                tint: clamp(c.tint, -150, 150)
            )
            let gains = clampGains(device.deviceWhiteBalanceGains(for: values), max: device.maxWhiteBalanceGain)
            device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
        } else if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
            device.whiteBalanceMode = .continuousAutoWhiteBalance
        }
    }

    /// The color temperature the camera is using right now, in Kelvin, from its current gains.
    /// The gains are clamped first: converting out-of-range gains raises an exception Swift cannot catch.
    static func currentTemperature(of device: AVCaptureDevice) -> Float {
        let gains = clampGains(device.deviceWhiteBalanceGains, max: device.maxWhiteBalanceGain)
        return device.temperatureAndTintValues(for: gains).temperature
    }

    private static func clampGains(_ g: AVCaptureDevice.WhiteBalanceGains,
                                   max maxGain: Float) -> AVCaptureDevice.WhiteBalanceGains {
        var out = g
        out.redGain = min(max(g.redGain, 1.0), maxGain)
        out.greenGain = min(max(g.greenGain, 1.0), maxGain)
        out.blueGain = min(max(g.blueGain, 1.0), maxGain)
        return out
    }
}
