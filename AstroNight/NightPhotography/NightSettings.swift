import Foundation

final class NightSettings: ObservableObject {
    static let frameOptions = [4, 6, 8, 12]

    private let defaults = UserDefaults.standard

    @Published var nightMode: Bool {
        didSet { defaults.set(nightMode, forKey: "nightMode") }
    }
    @Published var frameCount: Int {
        didSet { defaults.set(frameCount, forKey: "nightFrames") }
    }
    @Published var shadowLift: Double {
        didSet { defaults.set(shadowLift, forKey: "nightShadow") }
    }
    @Published var denoise: Bool {
        didSet { defaults.set(denoise, forKey: "nightDenoise") }
    }

    init() {
        nightMode = defaults.bool(forKey: "nightMode")
        let saved = defaults.integer(forKey: "nightFrames")
        frameCount = NightSettings.frameOptions.contains(saved) ? saved : 6
        shadowLift = defaults.object(forKey: "nightShadow") as? Double ?? 0.3
        denoise = defaults.bool(forKey: "nightDenoise")
    }
}
