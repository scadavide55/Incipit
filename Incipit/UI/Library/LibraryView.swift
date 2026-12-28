import SwiftUI
import AppKit

enum LibrarySort: String, CaseIterable, Identifiable {
    case group, smallest, largest, fastest, name

    var id: String { rawValue }
    var title: String {
        switch self {
        case .group: "By group"
        case .smallest: "Smallest first"
        case .largest: "Largest first"
        case .fastest: "Fastest first"
        case .name: "Name"
        }
    }
}

struct LibraryView: View {
    static let windowID = "library"

    private enum Tab: String, CaseIterable {
        case discover = "Discover"
        case installed = "Installed"
    }

    @Bindable var model: AppModel
    @State private var tab = Tab.discover
    @State private var sort = LibrarySort.group
    @State private var onlyRunnable = false
    @State private var dropTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                switch tab {
                case .discover: discover
                case .installed: InstalledList(model: model)
                }
            }
            .transition(.opacity)
        }
        .frame(minWidth: 620, minHeight: 440)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(4)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.addModel(from: url, reportingIn: .library)
            tab = .installed
            return true
        } isTargeted: { dropTargeted = $0 }
        .importProblemAlert(model, host: .library)
    }

    private var header: some View {
        VStack(spacing: 10) {
            Picker("Section", selection: $tab.animation(reduceMotion ? nil : .spring(duration: 0.25))) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)

            if tab == .discover {
                HStack(spacing: 16) {
                    Text("\(model.hardware.chip) · \(Format.memory(model.hardware.memory)) memory")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Toggle("Runs on this Mac", isOn: $onlyRunnable.animation(reduceMotion ? nil : .spring(duration: 0.3)))
                        .toggleStyle(.checkbox)
                    Picker("Context", selection: Bindable(model.settings).contextLimit) {
                        ForEach(Estimate.contextChoices, id: \.self) { Text(Format.context($0)).tag($0) }
                    }
                    .fixedSize()
                    .help("How much text a model can see at once. More uses more memory.")
                    Picker("Sort", selection: $sort.animation(reduceMotion ? nil : .spring(duration: 0.3))) {
                        ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
                    }
                    .fixedSize()
                }
                .font(.callout)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var entries: [CatalogModel] {
        let all = model.catalog.visible.filter { entry in
            !onlyRunnable || entry.variants.contains { fit(entry, $0) != .tooBig }
        }
        switch sort {
        case .group: return all
        case .smallest: return all.sorted { $0.variants[0].size < $1.variants[0].size }
        case .largest: return all.sorted { $0.variants[0].size > $1.variants[0].size }
        case .fastest: return all.sorted { speed($0) > speed($1) }
        case .name: return all.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    private func fit(_ entry: CatalogModel, _ variant: ModelVariant) -> Fit {
        let required = Estimate.memory(weights: variant.size, traits: entry.traits,
                                       contextLimit: model.settings.contextLimit)
        return Estimate.fit(required: required, hardware: model.hardware)
    }

    private func speed(_ entry: CatalogModel) -> Double {
        let variant = entry.variants[0]
        let key = model.store.model(entry, variant)?.id ?? entry.key(for: variant)
        if let measured = model.store.measuredSpeeds[key] { return measured }
        if fit(entry, variant) == .tooBig { return 0 }
        return Estimate.speed(weights: variant.size, activeFraction: entry.activeFraction,
                              hardware: model.hardware) ?? 0
    }

    private var discover: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                let entries = entries
                if sort == .group {
                    ForEach(ModelGroup.allCases) { group in
                        let members = entries.filter { $0.group == group }
                        if !members.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.title).font(.title3.weight(.semibold))
                                Text(group.explanation).font(.callout).foregroundStyle(.secondary)
                            }
                            .padding(.top, 20)
                            .padding(.bottom, 4)
                            .accessibilityAddTraits(.isHeader)
                            ForEach(members) { row($0) }
                        }
                    }
                } else {
                    ForEach(entries) { row($0) }
                }
                if entries.isEmpty {
                    Text("No model in this list fits this Mac with a context of \(Format.context(model.settings.contextLimit)). Choose a smaller context.")
                        .foregroundStyle(.secondary)
                        .padding(.top, 40)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
    }

    private func row(_ entry: CatalogModel) -> some View {
        VStack(spacing: 0) {
            ModelRow(model: model, entry: entry)
            Divider()
        }
        .transition(.opacity)
    }
}

/// Fit and speed, shown the same way everywhere.
struct CompatibilityLine: View {
    let model: AppModel
    let key: String
    let size: Int64
    let traits: ModelTraits

    var body: some View {
        let required = Estimate.memory(weights: size, traits: traits, contextLimit: model.settings.contextLimit)
        let fit = Estimate.fit(required: required, hardware: model.hardware)
        HStack(spacing: 12) {
            Label {
                Text(fit.title)
            } icon: {
                Image(systemName: fit.symbol)
            }
            .foregroundStyle(fit.color)
            .help("Needs about \(Format.memory(required)) of memory with a context of \(Format.context(Estimate.context(limit: model.settings.contextLimit, modelMaximum: traits.contextLength)))")
            .contentTransition(.opacity)

            if let measured = model.store.measuredSpeeds[key] {
                Text("\(Int(measured.rounded())) tokens/s measured")
                    .help("The speed of the last text this model wrote on this Mac")
            } else if fit != .tooBig,
                      let estimate = Estimate.speed(weights: size, activeFraction: traits.activeFraction,
                                                    hardware: model.hardware) {
                Text("~\(Int(estimate.rounded())) tokens/s")
                    .help("An estimate for this Mac. A token is about three quarters of a word.")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

extension Fit {
    var color: Color {
        switch self {
        case .great: .green
        case .tight: .orange
        case .tooBig: .red
        }
    }
}

extension View {
    func importProblemAlert(_ model: AppModel, host: AppModel.ImportHost) -> some View {
        alert("That model cannot be used", isPresented: Binding(
            get: { model.importProblem != nil && model.importProblemHost == host },
            set: { if !$0 { model.importProblem = nil } }
        )) {
            Button("OK") { model.importProblem = nil }
        } message: {
            Text(model.importProblem ?? "")
        }
    }
}
