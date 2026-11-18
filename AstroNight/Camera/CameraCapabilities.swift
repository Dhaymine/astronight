import AVFoundation
import CoreMedia

struct LensInfo: Identifiable, Equatable {
    let id: String
    let name: String
    let deviceType: AVCaptureDevice.DeviceType
}

/// Everything the current lens and format can really do, read from the hardware.
struct CameraCapabilities: Equatable {
    var lensName = "-"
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

    /// Physical back lenses available on this iPhone.
    static func backLenses() -> [LensInfo] {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera
        ]
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .back)
        return discovery.devices.map {
            LensInfo(id: $0.uniqueID, name: lensName(for: $0.deviceType), deviceType: $0.deviceType)
        }
    }
}
