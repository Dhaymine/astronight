import SwiftUI

/// Common screen frame: black background, scrolling content and a title.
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
            .background(RoundedRectangle(cornerRadius: Metrics.cornerRadius).fill(Theme.surface))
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

/// Primary action: solid blue fill.
struct AccentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 18)
            .frame(minHeight: Metrics.touch)
            .background(Capsule().fill(Theme.blue))
            .brightness(configuration.isPressed ? -0.12 : 0)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Secondary action: subtle outline, no fill.
struct OutlineButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 18)
            .frame(minHeight: Metrics.touch)
            .background(Capsule().stroke(Theme.line, lineWidth: 1.5))
            .brightness(configuration.isPressed ? -0.15 : 0)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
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
            .background(Capsule().fill(Theme.blue))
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
                        Image(systemName: "circle.dotted").foregroundColor(Theme.blueText)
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

/// Press feedback for the shutter: the button shrinks slightly and darkens while pressed.
struct ShutterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .brightness(configuration.isPressed ? -0.12 : 0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
