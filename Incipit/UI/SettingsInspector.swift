import SwiftUI

struct SettingsInspector: View {
    @Bindable var settings: Settings
    @State private var showAdvanced = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section("Creativity") {
                Picker("Creativity", selection: $settings.creativity) {
                    ForEach(Creativity.allCases) { Text($0.title).tag(Creativity?.some($0)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(settings.creativity?.explanation ?? "Custom: the values were set by hand under Advanced.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                // A whole-row button: the system disclosure only reacts to its triangle.
                Button {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.3)) { showAdvanced.toggle() }
                } label: {
                    HStack {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(showAdvanced ? 90 : 0))
                        Text("Advanced")
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(showAdvanced ? "Expanded" : "Collapsed")

                if showAdvanced {
                    slider("Temperature", $settings.parameters.temperature, 0...2, 0.05,
                           "Higher values pick unlikely words more often.")
                    slider("Top-p", $settings.parameters.topP, 0.05...1, 0.01,
                           "Only the most likely words that add up to this share are considered.")
                    number("Top-k", $settings.parameters.topK, 0...500,
                           "Only this many of the most likely words are considered. 0 means no limit.")
                    slider("Min-p", $settings.parameters.minP, 0...0.5, 0.01,
                           "Drops words far less likely than the best one.")
                    slider("Repetition penalty", $settings.parameters.repetitionPenalty, 1...1.5, 0.01,
                           "Above 1, recently used words become less likely.")
                    contextPicker
                    number("Max tokens", $settings.parameters.maxTokens, 1...2048,
                           "How much one Continue can write. A token is about three quarters of a word.")
                    seed
                    stopSequences
                }
            }

            Section("Text") {
                Picker("Font", selection: $settings.font) {
                    ForEach(EditorFont.allCases) { Text($0.title).tag($0) }
                }
                LabeledContent("Size") {
                    // Rounding here instead of `step:` avoids a row of tick marks.
                    Slider(value: Binding(
                        get: { settings.textSize },
                        set: { settings.textSize = $0.rounded() }
                    ), in: Settings.textSizeRange) {
                        Text("Text size")
                    }
                    .labelsHidden()
                    Text("\(Int(settings.textSize))").monospacedDigit().foregroundStyle(.secondary)
                }
            }

            Section {
                Button("Reset to Defaults") { settings.reset() }
            }
        }
        .formStyle(.grouped)
    }

    private func explained(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        _ step: Double, _ help: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                Spacer()
                Text(value.wrappedValue, format: .number.precision(.fractionLength(2)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            // Rounding here instead of `step:` avoids a row of tick marks.
            Slider(value: Binding(
                get: { value.wrappedValue },
                set: { value.wrappedValue = ($0 / step).rounded() * step }
            ), in: range) { Text(title) }
                .labelsHidden()
            explained(help)
        }
    }

    private func number(_ title: String, _ value: Binding<Int>, _ range: ClosedRange<Int>, _ help: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Stepper(value: value, in: range, step: title == "Top-k" ? 5 : 10) {
                HStack {
                    Text(title)
                    Spacer()
                    TextField(title, value: Binding(
                        get: { value.wrappedValue },
                        set: { value.wrappedValue = min(max($0, range.lowerBound), range.upperBound) }
                    ), format: .number.grouping(.never))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 64)
                }
            }
            explained(help)
        }
    }

    private var contextPicker: some View {
        VStack(alignment: .leading, spacing: 3) {
            Picker("Context", selection: $settings.contextLimit) {
                ForEach(Estimate.contextChoices, id: \.self) { Text(Format.context($0)).tag($0) }
            }
            explained("How much of the text the model can see, in tokens. More uses more memory. Models that allow less use their own maximum.")
        }
    }

    private var seed: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle("Fixed seed", isOn: Binding(
                get: { settings.parameters.seed != nil },
                set: { settings.parameters.seed = $0 ? 42 : nil }
            ))
            if let value = settings.parameters.seed {
                TextField("Seed", value: Binding(
                    get: { value },
                    set: { settings.parameters.seed = min(max($0, 0), Int(Int32.max)) }
                ), format: .number.grouping(.never))
            }
            explained("With a fixed seed, the same text and settings give the same continuation.")
        }
    }

    private var stopSequences: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Stop sequences")
            TextEditor(text: $settings.stopText)
                .font(.system(.body, design: .monospaced))
                .frame(height: 54)
                .scrollContentBackground(.hidden)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("Stop sequences")
            explained("Writing ends before any of these. One per line; type \\n for a line break.")
        }
    }
}
