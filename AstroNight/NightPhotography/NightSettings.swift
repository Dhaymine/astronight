import Foundation

final class NightSettings: ObservableObject {
    static let frameOptions = [4, 6, 8, 12, 16]

    private let defaults = UserDefaults.standard

    @Published var nightMode: Bool {
        didSet { defaults.set(nightMode, forKey: "nightMode") }
    }
    @Published var frameCount: Int {
        didSet { defaults.set(frameCount, forKey: "nightFrames") }
    }
    /// Tripod allows much longer exposures per frame than handheld.
    @Published var tripod: Bool {
        didSet { defaults.set(tripod, forKey: "nightTripod") }
    }
    /// In auto exposure, use a longer shutter and lower ISO for the same brightness.
    @Published var autoExposure: Bool {
        didSet { defaults.set(autoExposure, forKey: "nightAutoExp") }
    }
    @Published var brightness: Double {
        didSet { defaults.set(brightness, forKey: "nightBright") }
    }
    @Published var shadowLift: Double {
        didSet { defaults.set(shadowLift, forKey: "nightShadow") }
    }
    @Published var sharpness: Double {
        didSet { defaults.set(sharpness, forKey: "nightSharp") }
    }
    @Published var noiseReduction: Double {
        didSet { defaults.set(noiseReduction, forKey: "nightNR") }
    }

    init() {
        nightMode = defaults.bool(forKey: "nightMode")
        let saved = defaults.integer(forKey: "nightFrames")
        frameCount = NightSettings.frameOptions.contains(saved) ? saved : 8
        tripod = defaults.bool(forKey: "nightTripod")
        autoExposure = defaults.object(forKey: "nightAutoExp") as? Bool ?? true
        brightness = defaults.object(forKey: "nightBright") as? Double ?? 0.7
        shadowLift = defaults.object(forKey: "nightShadow") as? Double ?? 0.25
        sharpness = defaults.object(forKey: "nightSharp") as? Double ?? 0.5
        noiseReduction = defaults.object(forKey: "nightNR") as? Double ?? 0.4
    }

    func resetToRecommended() {
        frameCount = 8
        autoExposure = true
        brightness = 0.7
        shadowLift = 0.25
        sharpness = 0.5
        noiseReduction = 0.4
    }
}
