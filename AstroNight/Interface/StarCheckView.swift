import SwiftUI

/// Shows the test frame brightened, with a circle on every object the app detected as a star.
struct StarCheckView: View {
    let check: StarCheck
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Theme.black.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Star check")
                            .font(.title3.weight(.bold))
                            .foregroundColor(.white)
                        Spacer()
                        Button("Close") { dismiss() }
                            .buttonStyle(AccentButtonStyle())
                    }

                    preview

                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel("RESULT")
                        InfoRow("Stars found", "\(check.count)")
                        InfoRow("Sky noise", String(format: "%.1f levels", check.noise))
                        InfoRow("Sky brightness", String(format: "%.0f of 255", check.background))
                        InfoRow("Median star peak", String(format: "+%.0f above the sky", check.medianPeak))
                    }
                    .card()

                    if !check.note.isEmpty {
                        Text(check.note)
                            .font(.subheadline)
                            .foregroundColor(.white)
                            .card()
                    }

                    Text("Circles mark what the app detected as stars. The preview is brightened so faint stars are visible, and your photo is not changed. If circles sit on noise, lower Sensitivity. If real stars have no circle, raise it.")
                        .font(.footnote)
                        .foregroundColor(Theme.dim)
                        .padding(.bottom, 20)
                }
                .padding(20)
            }
        }
    }

    private var preview: some View {
        Image(uiImage: check.image)
            .resizable()
            .scaledToFit()
            .overlay(
                GeometryReader { geo in
                    ForEach(Array(check.points.prefix(250).enumerated()), id: \.offset) { item in
                        Circle()
                            .stroke(Theme.blue, lineWidth: 1.5)
                            .frame(width: 14, height: 14)
                            .position(x: item.element.x * geo.size.width,
                                      y: item.element.y * geo.size.height)
                    }
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.blue.opacity(0.25), lineWidth: 1))
    }
}
