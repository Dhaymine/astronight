import Foundation

enum AstroMode: String, CaseIterable, Identifiable {
    case starField, milkyWay, deepSky, landscape, trails

    var id: String { rawValue }

    var title: String {
        switch self {
        case .starField: return "Star Field"
        case .milkyWay: return "Milky Way"
        case .deepSky: return "Deep Sky"
        case .landscape: return "Night Landscape"
        case .trails: return "Star Trails"
        }
    }

    var detail: String {
        switch self {
        case .starField: return "Wide sky. Frames are aligned on the stars, outliers rejected."
        case .milkyWay: return "Same alignment, with stronger color and stretch for the Milky Way band."
        case .deepSky: return "Many aligned frames. A phone shows only the brightest objects, not telescope-style nebulae."
        case .landscape: return "Sky aligned on the stars, ground kept sharp from a fixed average. You set the horizon."
        case .trails: return "No alignment. Frames are blended with a lighten blend so stars draw lines."
        }
    }

    var aligns: Bool { self != .trails }

    var frameOptions: [Int] { self == .trails ? [30, 60, 120, 240] : [10, 20, 30, 50, 100] }

    var defaultFrames: Int {
        switch self {
        case .starField: return 30
        case .milkyWay: return 50
        case .deepSky: return 100
        case .landscape: return 30
        case .trails: return 60
        }
    }

    /// Extra color saturation added after the stretch.
    var colorBoost: Double {
        switch self {
        case .milkyWay: return 0.25
        case .deepSky: return 0.15
        default: return 0.08
        }
    }

    /// Sky gradient removal is gentler for the Milky Way, whose band is real brightness variation.
    var gradientFactor: Double {
        switch self {
        case .milkyWay: return 0.5
        case .trails: return 0.0
        default: return 1.0
        }
    }
}

final class AstroSettings: ObservableObject {
    static let isoOptions = [800, 1600, 3200]

    private let defaults = UserDefaults.standard

    @Published var isOn: Bool {
        didSet { defaults.set(isOn, forKey: "astroOn") }
    }
    @Published var mode: AstroMode {
        didSet {
            defaults.set(mode.rawValue, forKey: "astroMode")
            if !mode.frameOptions.contains(frameCount) { frameCount = mode.defaultFrames }
        }
    }
    @Published var frameCount: Int {
        didSet { defaults.set(frameCount, forKey: "astroFrames") }
    }
    @Published var sigmaClip: Bool {
        didSet { defaults.set(sigmaClip, forKey: "astroClip") }
    }
    @Published var stretch: Double {
        didSet { defaults.set(stretch, forKey: "astroStretch") }
    }
    @Published var noiseReduction: Double {
        didSet { defaults.set(noiseReduction, forKey: "astroNR") }
    }
    @Published var gradient: Double {
        didSet { defaults.set(gradient, forKey: "astroGradient") }
    }
    @Published var sensitivity: Double {
        didSet { defaults.set(sensitivity, forKey: "astroSens") }
    }
    @Published var halfSize: Bool {
        didSet { defaults.set(halfSize, forKey: "astroHalf") }
    }
    @Published var horizon: Double {
        didSet { defaults.set(horizon, forKey: "astroHorizon") }
    }
    @Published var autoExposure: Bool {
        didSet { defaults.set(autoExposure, forKey: "astroAutoExp") }
    }
    @Published var isoLevel: Int {
        didSet { defaults.set(isoLevel, forKey: "astroISO") }
    }

    /// Detection threshold in noise sigmas. Lower finds fainter stars and more false ones.
    var starSigma: Double { 6.0 - 2.5 * sensitivity }

    init() {
        let m = AstroMode(rawValue: defaults.string(forKey: "astroMode") ?? "") ?? .starField
        mode = m
        isOn = defaults.bool(forKey: "astroOn")
        let saved = defaults.integer(forKey: "astroFrames")
        frameCount = m.frameOptions.contains(saved) ? saved : m.defaultFrames
        sigmaClip = defaults.object(forKey: "astroClip") as? Bool ?? true
        stretch = defaults.object(forKey: "astroStretch") as? Double ?? 0.7
        noiseReduction = defaults.object(forKey: "astroNR") as? Double ?? 0.3
        gradient = defaults.object(forKey: "astroGradient") as? Double ?? 0.5
        sensitivity = defaults.object(forKey: "astroSens") as? Double ?? 0.6
        halfSize = defaults.object(forKey: "astroHalf") as? Bool ?? false
        horizon = defaults.object(forKey: "astroHorizon") as? Double ?? 0.65
        autoExposure = defaults.object(forKey: "astroAutoExp") as? Bool ?? true
        let iso = defaults.integer(forKey: "astroISO")
        isoLevel = AstroSettings.isoOptions.contains(iso) ? iso : 1600
    }
}
