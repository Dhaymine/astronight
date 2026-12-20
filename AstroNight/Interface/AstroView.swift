import SwiftUI

struct AstroView: View {
    @EnvironmentObject private var astro: AstroSettings

    let buttonTitle: String
    let action: () -> Void

    private var diskText: String {
        let frames = Double(astro.frameCount)
        let half = astro.halfSize || (astro.mode.aligns && astro.frameCount > 50)
        let divisor = half ? 4.0 : 1.0
        let jpegs = frames * 4_500_000
        let warped = astro.mode.aligns ? frames * 48_000_000.0 / divisor : 0
        return "About \(SizeEstimator.text(jpegs + warped)) of free space is used temporarily while processing (12 MP estimate). It is released afterwards."
    }

    var body: some View {
        ScreenContainer(title: "Astro", subtitle: "Align and stack stars") {
            modeCard
            framesCard
            stackingCard
            if astro.mode.aligns { detectionCard }
            if astro.mode == .landscape { horizonCard }
            honestyCard
            Button(buttonTitle) { action() }
                .buttonStyle(AccentButtonStyle())
                .padding(.bottom, 20)
        }
    }

    private var modeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("MODE")
            ForEach(AstroMode.allCases) { mode in
                Button {
                    astro.mode = mode
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: astro.mode == mode ? "largecircle.fill.circle" : "circle")
                            .foregroundColor(Theme.violet)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mode.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                            Text(mode.detail)
                                .font(.system(size: 11))
                                .foregroundColor(Theme.dim)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .card()
    }

    private var framesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("FRAMES")
            Picker("Frames", selection: $astro.frameCount) {
                ForEach(astro.mode.frameOptions, id: \.self) { count in
                    Text("\(count)").tag(count)
                }
            }
            .pickerStyle(.segmented)
            Text("Capture takes about \(Int(Double(astro.frameCount) * 1.6)) seconds or more. More frames reveal fainter stars and cut noise. \(diskText)")
                .font(.footnote)
                .foregroundColor(Theme.dim)

            if astro.mode.aligns {
                Toggle("Half-size output (faster, less storage)", isOn: $astro.halfSize)
                    .tint(Theme.violet)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
                Text(astro.frameCount > 50
                     ? "With more than 50 frames the result is always half size to keep processing safe."
                     : "Half size gives a 3 MP result. Full size gives the sensor's 12 MP.")
                    .font(.footnote)
                    .foregroundColor(Theme.dim)
            }
        }
        .card()
    }

    private var stackingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("EXPOSURE AND LOOK")

            Toggle("Astro exposure (auto mode)", isOn: $astro.autoExposure)
                .tint(Theme.violet)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white)
            Text("Uses the longest shutter this lens allows (up to 4 s) and focus near infinity. If you use Manual exposure or Manual focus, your own values are kept.")
                .font(.footnote)
                .foregroundColor(Theme.dim)

            if astro.autoExposure {
                Text("ISO")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Theme.dim)
                Picker("ISO", selection: $astro.isoLevel) {
                    ForEach(AstroSettings.isoOptions, id: \.self) { value in
                        Text("\(value)").tag(value)
                    }
                }
                .pickerStyle(.segmented)
            }

            if astro.mode.aligns {
                Toggle("Reject outliers (sigma clipping)", isOn: $astro.sigmaClip)
                    .tint(Theme.violet)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
                Text("Removes aircraft, satellites and hot pixels from the average. Needs at least 5 frames. Off means a plain average.")
                    .font(.footnote)
                    .foregroundColor(Theme.dim)

                ControlSlider(
                    title: "Sky glow removal",
                    valueText: "\(Int((astro.gradient * 100).rounded()))%",
                    value: $astro.gradient,
                    range: 0...1
                )
            }

            ControlSlider(
                title: "Brightness stretch",
                valueText: "\(Int((astro.stretch * 100).rounded()))%",
                value: $astro.stretch,
                range: 0...1
            )
            ControlSlider(
                title: "Noise reduction",
                valueText: "\(Int((astro.noiseReduction * 100).rounded()))%",
                value: $astro.noiseReduction,
                range: 0...1
            )
        }
        .card()
    }

    private var detectionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("STAR DETECTION")
            ControlSlider(
                title: "Sensitivity",
                valueText: "\(Int((astro.sensitivity * 100).rounded()))%",
                value: $astro.sensitivity,
                range: 0...1
            )
            Text("Higher finds fainter stars but also more noise. Use Star check to tune it: you want circles on real stars only. With fewer than 4 stars the frames are aligned on image details instead.")
                .font(.footnote)
                .foregroundColor(Theme.dim)
        }
        .card()
    }

    private var horizonCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("HORIZON")
            ControlSlider(
                title: "Horizon line (from the top)",
                valueText: "\(Int((astro.horizon * 100).rounded()))%",
                value: $astro.horizon,
                range: 0.2...0.95
            )
            Text("Everything below this line comes from a fixed average of the frames and stays sharp. Everything above it is aligned on the stars. Trees or buildings that cross the line will look soft there.")
                .font(.footnote)
                .foregroundColor(Theme.dim)
        }
        .card()
    }

    private var honestyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("WHAT TO EXPECT")
            Text("Put the phone on a tripod or a firm surface. Frames are aligned by the stars, so the sky can move between shots, but handheld shake inside a single frame cannot be fixed. Use Star check first.")
                .font(.footnote)
                .foregroundColor(.white.opacity(0.9))
            Text("Phone limits: the shutter is short, frames are 8-bit JPEG, and the lens is small. Stacking reduces noise and reveals fainter stars, but it does not turn a phone into a telescope. Deep Sky means many aligned frames, nothing more. This is not true astronomical tracking.")
                .font(.footnote)
                .foregroundColor(Theme.dim)
        }
        .card()
    }
}
