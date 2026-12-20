import CoreMotion
import SwiftUI

enum StabilityLevel {
    case unknown, steady, slight, moving

    var label: String {
        switch self {
        case .unknown: return "Stability: n/a"
        case .steady: return "Steady"
        case .slight: return "Slight movement"
        case .moving: return "Moving"
        }
    }

    var shortLabel: String {
        switch self {
        case .unknown: return "No data"
        case .steady: return "Steady"
        case .slight: return "Slight"
        case .moving: return "Moving"
        }
    }

    var color: Color {
        switch self {
        case .unknown: return Theme.dim
        case .steady: return Theme.success
        case .slight: return Color(red: 0.95, green: 0.8, blue: 0.35)
        case .moving: return Color(red: 1.0, green: 0.45, blue: 0.5)
        }
    }
}

/// Heuristic camera-shake indicator from rotation rate and user acceleration.
/// It tells you whether the phone is being held still. It does not measure image sharpness.
final class StabilityMonitor: ObservableObject {
    @Published private(set) var level: StabilityLevel = .unknown

    private let motion = CMMotionManager()
    private var smoothed = 0.0

    func start() {
        guard motion.isDeviceMotionAvailable else {
            if level != .unknown { level = .unknown }
            return
        }
        guard !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 20.0
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self = self, let data = data else { return }
            let r = data.rotationRate
            let rotation = (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot()
            let a = data.userAcceleration
            let acceleration = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
            let metric = rotation + acceleration * 2.0
            self.smoothed = self.smoothed * 0.85 + metric * 0.15
            let newLevel: StabilityLevel
            if self.smoothed < 0.02 {
                newLevel = .steady
            } else if self.smoothed < 0.08 {
                newLevel = .slight
            } else {
                newLevel = .moving
            }
            if newLevel != self.level { self.level = newLevel }
        }
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
    }
}
