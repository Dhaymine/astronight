import SwiftUI

/// Common screen frame: black background, stars, scrolling content and a title.
struct ScreenContainer<Content: View>: View {
    let title: String
    let subtitle: String
    let content: Content

    init(title: String, subtitle: String = "", @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        ZStack {
            Theme.black.ignoresSafeArea()
            StarBackground().ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.system(size: 30, weight: .bold))
                            .foregroundColor(.white)
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.subheadline)
                                .foregroundColor(Theme.dim)
                        }
                    }
                    content
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct CardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.navy.opacity(0.85)))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.blue.opacity(0.18), lineWidth: 1))
    }
}

extension View {
    func card() -> some View { modifier(CardModifier()) }
}

struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .tracking(2)
            .foregroundColor(Theme.dim)
    }
}

struct InfoRow: View {
    let label: String
    let value: String
    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack {
            Text(label).foregroundColor(Theme.dim)
            Spacer()
            Text(value).foregroundColor(.white)
        }
        .font(.subheadline)
    }
}

struct GradientText: View {
    let text: String
    let size: CGFloat
    let tracking: CGFloat

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .heavy))
            .tracking(tracking)
            .foregroundColor(.clear)
            .overlay(
                Theme.accent.mask(
                    Text(text)
                        .font(.system(size: size, weight: .heavy))
                        .tracking(tracking)
                )
            )
    }
}

struct AccentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .background(Capsule().fill(Theme.accent))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct PhasePill: View {
    let phase: Int

    var body: some View {
        Text("PHASE \(phase)")
            .font(.system(size: 11, weight: .bold))
            .tracking(2)
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(Theme.accent))
    }
}

/// Honest placeholder for sections that are built in a later phase. It has no controls.
struct PhaseView: View {
    let title: String
    let subtitle: String
    let phase: Int
    let phaseName: String
    let features: [String]

    var body: some View {
        ScreenContainer(title: title, subtitle: subtitle) {
            VStack(alignment: .leading, spacing: 10) {
                PhasePill(phase: phase)
                Text(phaseName).font(.headline).foregroundColor(.white)
                Text("This section is built in a later development phase. Nothing here is active yet.")
                    .font(.footnote)
                    .foregroundColor(Theme.dim)
            }
            .card()

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel("PLANNED FOR THIS SECTION")
                ForEach(features, id: \.self) { feature in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "circle.dotted").foregroundColor(Theme.blue)
                        Text(feature)
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.9))
                    }
                }
            }
            .card()
        }
    }
}
