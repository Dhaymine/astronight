import SwiftUI

struct ControlSlider: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).foregroundColor(Theme.dim)
                Spacer()
                Text(valueText).foregroundColor(.white)
            }
            .font(.system(size: 13, weight: .medium))
            Slider(value: $value, in: range)
                .tint(Theme.blue)
        }
    }
}

struct ManualControlsView: View {
    @ObservedObject var camera: CameraManager
    @State private var tab: PanelTab = .exposure

    enum PanelTab: String, CaseIterable {
        case exposure = "Exposure"
        case focus = "Focus"
        case balance = "WB"
        case hardware = "Hardware"
    }

    var body: some View {
        VStack(spacing: 10) {
            Picker("Panel", selection: $tab) {
                ForEach(PanelTab.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    if let caps = camera.capabilities {
                        switch tab {
                        case .exposure: exposurePanel(caps)
                        case .focus: focusPanel(caps)
                        case .balance: balancePanel(caps)
                        case .hardware: hardwarePanel(caps)
                        }
                    } else {
                        Text("Waiting for the camera...")
                            .font(.footnote)
                            .foregroundColor(Theme.dim)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 190)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.navy.opacity(0.93)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.blue.opacity(0.2), lineWidth: 1))
        .padding(.horizontal, 10)
    }

    // MARK: Exposure

    @ViewBuilder
    private func exposurePanel(_ caps: CameraCapabilities) -> some View {
        Picker("Exposure", selection: Binding(
            get: { camera.config.exposureMode },
            set: { camera.setExposureMode($0) }
        )) {
            Text("Auto").tag(ExposureMode.auto)
            if caps.manualExposure {
                Text("Manual").tag(ExposureMode.manual)
            }
        }
        .pickerStyle(.segmented)

        if camera.config.exposureMode == .manual && caps.maxISO > caps.minISO && caps.minShutter > 0 && caps.maxShutter > caps.minShutter {
            ControlSlider(
                title: "ISO",
                valueText: "\(Int(camera.config.iso.rounded()))",
                value: Binding(
                    get: { log(Double(camera.config.iso)) },
                    set: { v in camera.update { $0.iso = Float(exp(v)) } }
                ),
                range: log(Double(caps.minISO))...log(Double(caps.maxISO))
            )
            ControlSlider(
                title: "Shutter",
                valueText: CameraFormat.shutter(camera.config.shutterSeconds),
                value: Binding(
                    get: { log(camera.config.shutterSeconds) },
                    set: { v in camera.update { $0.shutterSeconds = exp(v) } }
                ),
                range: log(caps.minShutter)...log(caps.maxShutter)
            )
            Text("Meter offset: \(String(format: "%+.1f", camera.live.exposureOffset)) EV (0 matches the camera's metered exposure)")
                .font(.footnote)
                .foregroundColor(Theme.dim)
        } else {
            if caps.maxBias > caps.minBias {
                ControlSlider(
                    title: "Exposure compensation",
                    valueText: CameraFormat.ev(camera.config.exposureBias),
                    value: Binding(
                        get: { Double(camera.config.exposureBias) },
                        set: { v in camera.update { $0.exposureBias = Float(v) } }
                    ),
                    range: Double(caps.minBias)...Double(caps.maxBias)
                )
            }
            Toggle("Lock exposure (AE lock)", isOn: Binding(
                get: { camera.config.exposureLocked },
                set: { v in camera.update { $0.exposureLocked = v } }
            ))
            .disabled(!caps.exposureLock)
            .tint(Theme.blue)
            .font(.system(size: 13, weight: .medium))
            .foregroundColor(.white)
        }

        if !caps.manualExposure {
            Text("Manual exposure is not supported by this lens and format.")
                .font(.footnote)
                .foregroundColor(Theme.dim)
        }

        Button("Reset exposure") { camera.resetExposure() }
            .buttonStyle(AccentButtonStyle())
    }

    // MARK: Focus

    @ViewBuilder
    private func focusPanel(_ caps: CameraCapabilities) -> some View {
        Picker("Focus", selection: Binding(
            get: { camera.config.focusMode },
            set: { camera.setFocusMode($0) }
        )) {
            Text("Auto").tag(FocusMode.auto)
            if caps.manualFocus {
                Text("Manual").tag(FocusMode.manual)
            }
        }
        .pickerStyle(.segmented)

        if camera.config.focusMode == .manual {
            ControlSlider(
                title: "Focus distance (near 0, far 1)",
                valueText: String(format: "%.2f", camera.config.lensPosition),
                value: Binding(
                    get: { Double(camera.config.lensPosition) },
                    set: { v in camera.update { $0.lensPosition = Float(v) } }
                ),
                range: 0...1
            )
            HStack(spacing: 10) {
                Button("Near") { camera.update { $0.lensPosition = 0 } }
                    .buttonStyle(AccentButtonStyle())
                Button("Far (about infinity)") { camera.update { $0.lensPosition = 1 } }
                    .buttonStyle(AccentButtonStyle())
            }
            Text("1.00 is the farthest focus this lens can reach. It is not a calibrated infinity mark, so check the stars on screen.")
                .font(.footnote)
                .foregroundColor(Theme.dim)
        } else {
            Toggle("Lock focus (AF lock)", isOn: Binding(
                get: { camera.config.focusLocked },
                set: { v in camera.update { $0.focusLocked = v } }
            ))
            .disabled(!caps.focusLock)
            .tint(Theme.blue)
            .font(.system(size: 13, weight: .medium))
            .foregroundColor(.white)
        }

        if !caps.manualFocus {
            Text("Manual focus is not supported by this lens.")
                .font(.footnote)
                .foregroundColor(Theme.dim)
        }

        Button("Reset focus") { camera.resetFocus() }
            .buttonStyle(AccentButtonStyle())
    }

    // MARK: White balance

    @ViewBuilder
    private func balancePanel(_ caps: CameraCapabilities) -> some View {
        Picker("White balance", selection: Binding(
            get: { camera.config.whiteBalanceMode },
            set: { mode in camera.update { $0.whiteBalanceMode = mode } }
        )) {
            Text("Auto").tag(WhiteBalanceMode.auto)
            if caps.manualWhiteBalance {
                Text("Manual").tag(WhiteBalanceMode.manual)
            }
        }
        .pickerStyle(.segmented)

        if camera.config.whiteBalanceMode == .manual {
            ControlSlider(
                title: "Temperature",
                valueText: "\(Int(camera.config.temperature.rounded())) K",
                value: Binding(
                    get: { Double(camera.config.temperature) },
                    set: { v in camera.update { $0.temperature = Float(v) } }
                ),
                range: 2000...10000
            )
            ControlSlider(
                title: "Tint (green to magenta)",
                valueText: "\(Int(camera.config.tint.rounded()))",
                value: Binding(
                    get: { Double(camera.config.tint) },
                    set: { v in camera.update { $0.tint = Float(v) } }
                ),
                range: -150...150
            )
        } else {
            Text("Automatic white balance is active.")
                .font(.footnote)
                .foregroundColor(Theme.dim)
        }

        if !caps.manualWhiteBalance {
            Text("Manual white balance is not supported by this lens.")
                .font(.footnote)
                .foregroundColor(Theme.dim)
        }

        Button("Reset white balance") { camera.resetWhiteBalance() }
            .buttonStyle(AccentButtonStyle())
    }

    // MARK: Hardware

    @ViewBuilder
    private func hardwarePanel(_ caps: CameraCapabilities) -> some View {
        InfoRow("Lens", caps.lensName)
        InfoRow("Photo size", caps.formatDescription)
        InfoRow("ISO range", "\(Int(caps.minISO.rounded())) to \(Int(caps.maxISO.rounded()))")
        InfoRow("Shutter range", "\(CameraFormat.shutter(caps.minShutter)) to \(CameraFormat.shutter(caps.maxShutter))")
        InfoRow("Exposure comp.", "\(CameraFormat.ev(caps.minBias)) to \(CameraFormat.ev(caps.maxBias))")
        InfoRow("Manual exposure", caps.manualExposure ? "Yes" : "No")
        InfoRow("Manual focus", caps.manualFocus ? "Yes" : "No")
        InfoRow("Manual white balance", caps.manualWhiteBalance ? "Yes" : "No")
        InfoRow("JPEG capture", caps.jpegAvailable ? "Yes" : "No")
        InfoRow("HEIF capture", caps.heifAvailable ? "Yes" : "No")
        InfoRow("RAW capture", caps.rawAvailable ? "Reported (\(caps.rawFormatCount) format)" : "Not reported")
        Text("RAW availability is reported by the camera output for this lens. It is verified again in Phase 3 before any RAW capture is offered.")
            .font(.footnote)
            .foregroundColor(Theme.dim)
    }
}
