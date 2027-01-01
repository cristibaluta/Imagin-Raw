import SwiftUI
import SwiftXMP

struct AdjustmentsPanel: View {
    let model: EditorModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                whiteBalance
                Divider()
                section("Light") {
                    AdjustmentSlider(title: "Exposure", value: exposure, range: -5...5, format: Self.exposureText)
                    intSlider("Contrast", \.contrast)
                    intSlider("Highlights", \.highlights, mask: .highlights)
                    intSlider("Shadows", \.shadows, mask: .shadows)
                    intSlider("Whites", \.whites)
                    intSlider("Blacks", \.blacks)
                }
                Divider()
                section("Presence") {
                    intSlider("Vibrance", \.vibrance)
                    intSlider("Saturation", \.saturation)
                }
                Divider()
                section("Curve") {
                    intSlider("Highlights", \.parametricHighlights)
                    intSlider("Lights", \.parametricLights)
                    intSlider("Darks", \.parametricDarks)
                    intSlider("Shadows", \.parametricShadows)
                    if hasPointCurve {
                        Text("Point curve from the sidecar is applied.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let look = model.look {
                    Divider()
                    lookSection(look)
                }
                if !model.unsupportedKeys.isEmpty {
                    Divider()
                    unsupported
                }
            }
            .padding()
        }
        .disabled(model.currentURL == nil)
    }

    // MARK: - Sections

    private var whiteBalance: some View {
        section("White Balance") {
            HStack {
                Text(whiteBalanceName)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("As Shot") { model.resetWhiteBalance() }
                    .controlSize(.small)
                    .disabled(!model.isCustomWhiteBalance)
            }
            if model.isJPEG {
                AdjustmentSlider(title: "Temperature", value: relativeTemperature, range: -100...100,
                                 format: Self.signedText)
            } else {
                AdjustmentSlider(title: "Temperature", value: temperature, range: log(2000)...log(50000),
                                 defaultValue: log(Double(model.asShotTemperature))) { "\(Int(exp($0).rounded()))" }
            }
            AdjustmentSlider(title: "Tint", value: tint, range: model.isJPEG ? -100...100 : -150...150,
                             defaultValue: Double(model.isJPEG ? 0 : model.asShotTint), format: Self.signedText)
        }
    }

    private var whiteBalanceName: String {
        guard model.isCustomWhiteBalance else { return "As Shot" }
        return model.isJPEG ? "Custom" : model.settings.whiteBalance ?? "Custom"
    }

    private func lookSection(_ look: Look) -> some View {
        section("Look") {
            HStack {
                Text(look.name ?? "Unnamed")
                Spacer()
                Text("\(Int((look.amount * 100).rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if let group = look.group {
                Text(group)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Remove Look") { model.removeLook() }
                .controlSize(.small)
            if model.isLookTableMissing {
                Label("The look's color table is missing from the sidecars.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var unsupported: some View {
        section("Not Rendered") {
            Text(model.unsupportedKeys.joined(separator: ", "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text("These settings are kept in the sidecar but the preview doesn't show them.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
    }

    private var hasPointCurve: Bool {
        let s = model.settings
        return [s.toneCurve, s.toneCurveRed, s.toneCurveGreen, s.toneCurveBlue]
            .contains { $0.map { !$0.isLinear } ?? false }
    }

    // MARK: - Bindings

    private func intSlider(_ title: String, _ path: WritableKeyPath<DevelopSettings, Int?>,
                           mask: ToneMasks? = nil) -> some View {
        let showsMask = mask.map { mask in
            Binding {
                model.masks.contains(mask)
            } set: { isOn in
                if isOn { model.masks.insert(mask) } else { model.masks.remove(mask) }
            }
        }
        return AdjustmentSlider(title: title, value: Binding {
            Double(model.settings[keyPath: path] ?? 0)
        } set: { value in
            let rounded = Int(value.rounded())
            guard rounded != model.settings[keyPath: path] ?? 0 else { return }
            model.update { $0[keyPath: path] = rounded }
        }, range: -100...100, showsMask: showsMask, format: Self.signedText)
    }

    private var exposure: Binding<Double> {
        Binding {
            model.settings.exposure ?? 0
        } set: { value in
            let rounded = (value * 100).rounded() / 100
            guard rounded != model.settings.exposure ?? 0 else { return }
            model.update { $0.exposure = rounded }
        }
    }

    /// Log scale, like Camera Raw's Temperature slider.
    private var temperature: Binding<Double> {
        Binding {
            log(Double(model.temperature))
        } set: { value in
            let kelvin = Int((exp(value) / 50).rounded() * 50)
            guard kelvin != model.temperature || !model.isCustomWhiteBalance else { return }
            model.setWhiteBalance(temperature: kelvin, tint: model.tint)
        }
    }

    private var relativeTemperature: Binding<Double> {
        Binding {
            Double(model.temperature)
        } set: { value in
            model.setWhiteBalance(temperature: Int(value.rounded()), tint: model.tint)
        }
    }

    private var tint: Binding<Double> {
        Binding {
            Double(model.tint)
        } set: { value in
            let rounded = Int(value.rounded())
            guard rounded != model.tint || !(model.isCustomWhiteBalance || model.isJPEG) else { return }
            model.setWhiteBalance(temperature: model.temperature, tint: rounded)
        }
    }

    private static func signedText(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return rounded > 0 ? "+\(rounded)" : "\(rounded)"
    }

    private static func exposureText(_ value: Double) -> String {
        let text = String(format: "%.2f", value)
        return value > 0.004 ? "+\(text)" : text
    }
}
