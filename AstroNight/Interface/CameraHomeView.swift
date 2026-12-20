import SwiftUI

struct CameraHomeView: View {
    var body: some View {
        ScreenContainer(title: "Camera", subtitle: "Capture the Night. Reveal the Universe.") {
            VStack(alignment: .leading, spacing: 10) {
                Text("ASTRONIGHT")
                    .font(.system(size: 30, weight: .heavy))
                    .tracking(6)
                    .foregroundColor(.white)
                PhasePill(phase: 1)
                Text("Foundation build")
                    .font(.headline)
                    .foregroundColor(.white)
                Text("The camera engine (live preview, manual ISO, shutter and focus) is built in Phase 2. Nothing on this screen captures photos yet.")
                    .font(.footnote)
                    .foregroundColor(Theme.dim)
            }
            .card()

            VStack(alignment: .leading, spacing: 14) {
                SectionLabel("PERMISSIONS")
                PermissionsSection()
            }
            .card()
        }
    }
}
