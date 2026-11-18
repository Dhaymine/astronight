import SwiftUI

struct NightOptionsView: View {
    @EnvironmentObject private var nightSettings: NightSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Theme.black.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Night mode")
                        .font(.title3.weight(.bold))
                        .foregroundColor(.white)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Frames")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(Theme.dim)
                        Picker("Frames", selection: $nightSettings.frameCount) {
                            ForEach(NightSettings.frameOptions, id: \.self) { count in
                                Text("\(count)").tag(count)
                            }
                        }
                        .pickerStyle(.segmented)
                        Text("More frames means less noise but a longer capture. Noise falls roughly with the square root of the frame count.")
                            .font(.footnote)
                            .foregroundColor(Theme.dim)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Stability")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(Theme.dim)
                        Picker("Stability", selection: $nightSettings.tripod) {
                            Text("Handheld").tag(false)
                            Text("Tripod").tag(true)
                        }
                        .pickerStyle(.segmented)
                        Text("Handheld limits each frame to about 1/15 s. On a tripod each frame can be up to 1 s (or the longest shutter this lens allows), which gives the cleanest and brightest result.")
                            .font(.footnote)
                            .foregroundColor(Theme.dim)
                    }

                    Toggle("Night exposure (auto mode)", isOn: $nightSettings.autoExposure)
                        .tint(Theme.blue)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                    Text("In auto exposure, uses a longer shutter and a lower ISO for the same brightness. If you use Manual exposure, your own ISO and shutter are used instead.")
                        .font(.footnote)
                        .foregroundColor(Theme.dim)

                    ControlSlider(
                        title: "Brightness (automatic)",
                        valueText: "\(Int((nightSettings.brightness * 100).rounded()))%",
                        value: $nightSettings.brightness,
                        range: 0...1
                    )
                    ControlSlider(
                        title: "Shadow detail",
                        valueText: "\(Int((nightSettings.shadowLift * 100).rounded()))%",
                        value: $nightSettings.shadowLift,
                        range: 0...1
                    )
                    ControlSlider(
                        title: "Noise reduction",
                        valueText: "\(Int((nightSettings.noiseReduction * 100).rounded()))%",
                        value: $nightSettings.noiseReduction,
                        range: 0...1
                    )
                    ControlSlider(
                        title: "Sharpness",
                        valueText: "\(Int((nightSettings.sharpness * 100).rounded()))%",
                        value: $nightSettings.sharpness,
                        range: 0...1
                    )

                    Text("Blurry frames are skipped and the sharpest frame is the reference. Moving subjects are taken from one frame to avoid ghosting. The result keeps the sensor's full photo size: stacking reduces noise, it does not add pixels. Night mode saves a processed JPEG and does not use RAW. Hold the phone steady or rest it on something.")
                        .font(.footnote)
                        .foregroundColor(Theme.dim)

                    HStack(spacing: 10) {
                        Button("Reset to recommended") { nightSettings.resetToRecommended() }
                            .buttonStyle(AccentButtonStyle())
                        Button("Done") { dismiss() }
                            .buttonStyle(AccentButtonStyle())
                    }
                }
                .padding(20)
            }
        }
    }
}
