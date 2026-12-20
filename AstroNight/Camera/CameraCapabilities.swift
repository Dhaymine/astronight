import AVFoundation
import CoreMedia

/// One entry of the lens selector. An entry can exist for a lens this iPhone does not have,
/// so the interface can show it as unavailable and say why.
struct LensInfo: Identifiable, Equatable {
    enum Kind: Int {
        case ultraWide, wide, telephoto
    }

    let id: String
    let kind: Kind
    let name: String
    /// "0.5x", "1x", "2x"... measured from the real field of view, "-" when the lens is missing.
    let label: String
    let deviceType: AVCaptureDevice.DeviceType?
    let isAvailable: Bool
    let unavailableReason: String?
}

/// What discovery reports about one physical back camera. Kept separate from AVCaptureDevice so the
/// lens list can be built and tested without hardware.
struct LensDescriptor: Equatable {
    let id: String
    let deviceType: AVCaptureDevice.DeviceType
    /// Horizontal field of view in degrees (0 when unknown).
    let fieldOfView: Float
}

enum LensCatalog {
    /// How much narrower than the Wide lens this lens sees, from the two fields of view.
    /// 2.0 means the lens shows half the width of the Wide lens. nil when a value is unusable.
    static func magnification(wideFieldOfView: Float, lensFieldOfView: Float) -> Double? {
        guard wideFieldOfView > 1, wideFieldOfView < 179,
              lensFieldOfView > 1, lensFieldOfView < 179 else { return nil }
        let wide = tan(Double(wideFieldOfView) * Double.pi / 360.0)
        let lens = tan(Double(lensFieldOfView) * Double.pi / 360.0)
        return wide / lens
    }

    static func roundedToHalf(_ value: Double) -> Double {
        (value * 2.0).rounded() / 2.0
    }

    static func label(for magnification: Double) -> String {
        if magnification == magnification.rounded() { return "\(Int(magnification))x" }
        return String(format: "%.1fx", magnification)
    }

    /// The selector entries, ordered from widest to narrowest. Wide and Telephoto are always listed;
    /// Ultra Wide only when this iPhone has one.
    static func build(from found: [LensDescriptor]) -> [LensInfo] {
        guard let wide = found.first(where: { $0.deviceType == .builtInWideAngleCamera }) else {
            return found.map { entry(for: $0, wide: nil) }
        }
        var result: [LensInfo] = []
        if let ultra = found.first(where: { $0.deviceType == .builtInUltraWideCamera }) {
            result.append(entry(for: ultra, wide: wide))
        }
        result.append(entry(for: wide, wide: wide))
        if let tele = found.first(where: { $0.deviceType == .builtInTelephotoCamera }) {
            result.append(entry(for: tele, wide: wide))
        } else {
            result.append(LensInfo(
                id: "unavailable.telephoto", kind: .telephoto, name: "Telephoto", label: "-",
                deviceType: nil, isAvailable: false,
                unavailableReason: "This iPhone has no telephoto camera."
            ))
        }
        return result
    }

    private static func entry(for d: LensDescriptor, wide: LensDescriptor?) -> LensInfo {
        let kind: LensInfo.Kind
        var nominal: Double
        switch d.deviceType {
        case .builtInUltraWideCamera: kind = .ultraWide; nominal = 0.5
        case .builtInTelephotoCamera: kind = .telephoto; nominal = 2.0
        default: kind = .wide; nominal = 1.0
        }
        var value = nominal
        if kind != .wide, let w = wide,
           let measured = magnification(wideFieldOfView: w.fieldOfView, lensFieldOfView: d.fieldOfView) {
            let rounded = roundedToHalf(measured)
            // Ignore readings that cannot belong to this kind of lens.
            let plausible: Bool = kind == .telephoto ? (rounded >= 1.5 && rounded <= 10) : (rounded >= 0.25 && rounded <= 0.75)
            if plausible { value = rounded }
        }
        nominal = value
        return LensInfo(
            id: d.id, kind: kind,
            name: CameraCapabilities.lensName(for: d.deviceType),
            label: label(for: nominal), deviceType: d.deviceType,
            isAvailable: true, unavailableReason: nil
        )
    }
}

/// Everything the current lens and format can really do, read from the hardware.
struct CameraCapabilities: Equatable {
    var lensName = "-"
    /// The system's own name for the active camera, for example "Back Telephoto Camera".
    var deviceName = "-"
    var deviceID = ""
    /// Fixed lens aperture (f-number). 0 when unknown.
    var aperture: Float = 0
    var minISO: Float = 0
    var maxISO: Float = 0
    var minShutter: Double = 0
    var maxShutter: Double = 0
    var minBias: Float = 0
    var maxBias: Float = 0
    var manualExposure = false
    var manualFocus = false
    var manualWhiteBalance = false
    var exposureLock = false
    var focusLock = false
    var formatDescription = "-"
    var activeDimensions: PhotoSize?
    var photoSizes: [PhotoSize] = []
    var maxFrameRate: Double = 0
    var rawAvailable = false
    var rawPixelFormat: OSType = 0
    var rawFormatCount = 0
    var heifAvailable = false
    var jpegAvailable = false

    init() {}

    init(device: AVCaptureDevice, photoOutput: AVCapturePhotoOutput) {
        let format = device.activeFormat
        lensName = CameraCapabilities.lensName(for: device.deviceType)
        deviceName = device.localizedName
        deviceID = device.uniqueID
        aperture = device.lensAperture
        minISO = format.minISO
        maxISO = format.maxISO
        minShutter = format.minExposureDuration.seconds
        maxShutter = format.maxExposureDuration.seconds
        minBias = device.minExposureTargetBias
        maxBias = device.maxExposureTargetBias
        manualExposure = device.isExposureModeSupported(.custom)
        manualFocus = device.isLockingFocusWithCustomLensPositionSupported
        manualWhiteBalance = device.isLockingWhiteBalanceWithCustomDeviceGainsSupported
        exposureLock = device.isExposureModeSupported(.locked)
        focusLock = device.isFocusModeSupported(.locked)

        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        formatDescription = "\(dims.width) x \(dims.height)"
        activeDimensions = PhotoSize(width: Int(dims.width), height: Int(dims.height))
        photoSizes = format.supportedMaxPhotoDimensions
            .map { PhotoSize(width: Int($0.width), height: Int($0.height)) }
            .sorted { $0.pixels < $1.pixels }
        maxFrameRate = format.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0

        let rawTypes = photoOutput.availableRawPhotoPixelFormatTypes
        rawFormatCount = rawTypes.count
        rawPixelFormat = rawTypes.first(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }) ?? 0
        rawAvailable = rawPixelFormat != 0

        let codecs = photoOutput.availablePhotoCodecTypes
        heifAvailable = codecs.contains(.hevc)
        jpegAvailable = codecs.contains(.jpeg)
    }

    static func lensName(for type: AVCaptureDevice.DeviceType) -> String {
        switch type {
        case .builtInWideAngleCamera: return "Wide"
        case .builtInUltraWideCamera: return "Ultra Wide"
        case .builtInTelephotoCamera: return "Telephoto"
        default: return "Camera"
        }
    }

    /// Physical back cameras this iPhone reports.
    static func backLensDescriptors() -> [LensDescriptor] {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera
        ]
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .back)
        return discovery.devices.map {
            LensDescriptor(id: $0.uniqueID, deviceType: $0.deviceType,
                           fieldOfView: $0.activeFormat.videoFieldOfView)
        }
    }

    /// Selector entries for this iPhone.
    static func backLenses() -> [LensInfo] {
        LensCatalog.build(from: backLensDescriptors())
    }
}
