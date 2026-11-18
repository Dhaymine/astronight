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

                    ControlSlider(
                        title: "Shadow lift",
                        valueText: "\(Int((nightSettings.shadowLift * 100).rounded()))%",
                        value: $nightSettings.shadowLift,
                        range: 0...1
                    )

                    Toggle("Extra noise reduction", isOn: $nightSettings.denoise)
                        .tint(Theme.blue)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                    Text("Applies a light denoise after stacking. It can soften faint stars, so it is off by default.")
                        .font(.footnote)
                        .foregroundColor(Theme.dim)

                    Text("Hold the phone steady or rest it on something. Frames are aligned by shifting only (no rotation yet) and averaged. Moving subjects will blur or ghost. Night mode always saves a processed JPEG and does not use RAW. The shutter and ISO you set in the controls are used for every frame.")
                        .font(.footnote)
                        .foregroundColor(Theme.dim)

                    Button("Done") { dismiss() }
                        .buttonStyle(AccentButtonStyle())
                }
                .padding(20)
            }
        }
    }
}
