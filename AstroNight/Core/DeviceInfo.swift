import UIKit
import CoreMotion

/// Read-only facts about the device this app is running on.
@MainActor
enum DeviceInfo {
    static var modelIdentifier: String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return sim
        }
        var info = utsname()
        uname(&info)
        var id = ""
        for child in Mirror(reflecting: info.machine).children {
            guard let v = child.value as? Int8, v != 0 else { break }
            id.append(Character(UnicodeScalar(UInt8(bitPattern: v))))
        }
        return id
    }

    static var friendlyModel: String {
        let names: [String: String] = [
            "iPhone8,4": "iPhone SE (1st gen)",
            "iPhone9,1": "iPhone 7", "iPhone9,3": "iPhone 7",
            "iPhone9,2": "iPhone 7 Plus", "iPhone9,4": "iPhone 7 Plus",
            "iPhone10,1": "iPhone 8", "iPhone10,4": "iPhone 8",
            "iPhone10,2": "iPhone 8 Plus", "iPhone10,5": "iPhone 8 Plus",
            "iPhone10,3": "iPhone X", "iPhone10,6": "iPhone X",
            "iPhone11,2": "iPhone XS", "iPhone11,4": "iPhone XS Max", "iPhone11,6": "iPhone XS Max",
            "iPhone11,8": "iPhone XR",
            "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max",
            "iPhone12,8": "iPhone SE (2nd gen)"
        ]
        return names[modelIdentifier] ?? modelIdentifier
    }

    static var systemVersion: String { UIDevice.current.systemVersion }

    static var hasGyroscope: Bool { CMMotionManager().isGyroAvailable }
    static var hasAccelerometer: Bool { CMMotionManager().isAccelerometerAvailable }
    static var hasMagnetometer: Bool { CMMotionManager().isMagnetometerAvailable }
    static var hasDeviceMotion: Bool { CMMotionManager().isDeviceMotionAvailable }
}
