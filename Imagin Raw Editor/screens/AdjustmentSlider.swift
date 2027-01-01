import SwiftUI

/// A labelled slider with its value. Double-click the label to reset.
struct AdjustmentSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var defaultValue: Double = 0
    let format: (Double) -> String
    /// When set, a checkbox that previews the areas the slider affects.
    var showsMask: Binding<Bool>?

    init(title: String, value: Binding<Double>, range: ClosedRange<Double>, defaultValue: Double = 0,
         showsMask: Binding<Bool>? = nil, format: @escaping (Double) -> String) {
        self.title = title
        _value = value
        self.range = range
        self.defaultValue = defaultValue
        self.format = format
        self.showsMask = showsMask
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                if let showsMask {
                    Toggle("Show affected areas", isOn: showsMask)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .labelsHidden()
                        .help("Show the areas \(title) affects")
                }
                Spacer()
                Text(format(value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { value = defaultValue }
            .help("Double-click to reset")

            Slider(value: $value, in: range)
                .controlSize(.small)
        }
    }
}
