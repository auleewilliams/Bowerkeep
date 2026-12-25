import SwiftUI

extension CardFinish {
    var label: String {
        switch self {
        case .nonfoil: "Non-foil"
        case .foil: "Foil"
        case .etched: "Etched"
        }
    }
}

extension CardCondition {
    var label: String {
        switch self {
        case .nearMint: "Near Mint"
        case .played: "Played"
        case .damaged: "Damaged"
        }
    }

    var shortLabel: String {
        switch self {
        case .nearMint: "NM"
        case .played: "PL"
        case .damaged: "DMG"
        }
    }
}

extension CardPrinting {
    var printingLabel: String { "\(setCode.uppercased()) · \(collectorNumber) · \(language.uppercased())" }
    var orderedFinishes: [CardFinish] { CardFinish.allCases.filter(finishes.contains) }

    var editionDescription: String? {
        var parts: [String] = []
        if let releaseYear { parts.append(String(releaseYear)) }
        if let frame, !frame.isEmpty { parts.append("Frame \(frame)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var confirmedEdition: String {
        [editionDescription, "ID \(id.uuidString.prefix(8))"].compactMap { $0 }.joined(separator: " · ")
    }

    /// A set and collector number do not always identify a single edition.
    func variantDescription(in variants: [CardPrinting]) -> String? {
        guard variants.count > 1, let index = variants.firstIndex(where: { $0.id == id }) else { return nil }
        var parts = ["Option \(index + 1) of \(variants.count)"]
        if let editionDescription { parts.append(editionDescription) }
        parts.append(contentsOf: orderedFinishes.map(\.label))
        parts.append("ID \(id.uuidString.prefix(8))")
        return parts.joined(separator: " · ")
    }

    func choiceIdentifier(disambiguate: Bool) -> String {
        let code = "\(setCode.uppercased()).\(collectorNumber)"
        return disambiguate ? "\(code).\(id.uuidString)" : code
    }
}

struct CollectionPanel<Content: View>: View {
    var heading: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let heading {
                Text(heading)
                    .font(.caption2.monospaced().weight(.medium))
                    .tracking(1.1)
                    .foregroundStyle(Paper.muted)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 14)
                    .accessibilityAddTraits(.isHeader)
                Divider()
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Paper.raised, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Paper.rule).allowsHitTesting(false) }
    }
}

struct CollectionButtonStyle: ButtonStyle {
    var prominent = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(prominent ? Paper.cream : Paper.ink)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(prominent ? Paper.forest : Color.clear, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Paper.rule) }
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.74 : 1)
    }
}

/// A single full-width VoiceOver target, including the currently selected value.
struct CollectionMenu<Choice: Hashable>: View {
    let title: String
    let identifier: String
    let value: Choice
    let options: [Choice]
    let name: (Choice) -> String
    let choose: (Choice) -> Void

    var body: some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button {
                    choose(option)
                } label: {
                    if option == value {
                        Label(name(option), systemImage: "checkmark")
                    } else {
                        Text(name(option))
                    }
                }
            }
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    Text(title).fixedSize()
                    Spacer(minLength: 0)
                    choice.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                    choice
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Paper.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(title), \(name(value))")
        .accessibilityIdentifier(identifier)
    }

    private var choice: some View {
        HStack(spacing: 5) {
            Text(name(value))
            Image(systemName: "chevron.up.chevron.down").font(.caption2)
        }
        .foregroundStyle(Paper.forest)
    }
}

struct CollectionSheet<Content: View>: View {
    let eyebrow: String
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(eyebrow)
                        .font(.caption2.monospaced().weight(.medium))
                        .tracking(1.2)
                        .foregroundStyle(Paper.muted)
                    Text(title)
                        .font(.system(.title2, design: .serif, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                content
                Button("Cancel") { dismiss() }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Paper.muted)
            }
            .padding(.horizontal, 20)
            .padding(.top, 26)
            .padding(.bottom, 46)
        }
        .background(Paper.background.ignoresSafeArea())
        .foregroundStyle(Paper.ink)
        .tint(Paper.forest)
        .preferredColorScheme(.light)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(22)
    }
}

struct CollectionFilterSheet: View {
    let model: CollectionModel
    @State private var filters: CollectionFilters
    @Environment(\.dismiss) private var dismiss

    init(model: CollectionModel) {
        self.model = model
        _filters = State(initialValue: model.filters)
    }

    var body: some View {
        CollectionSheet(eyebrow: "COLLECTION", title: "Filter copies") {
            CollectionPanel {
                CollectionMenu(
                    title: "Set", identifier: "filter.set", value: filters.setCode,
                    options: [nil] + model.setCodes.map { Optional($0) }, name: { $0 ?? "All sets" }
                ) { filters.setCode = $0 }
                Divider()
                CollectionMenu(
                    title: "Finish", identifier: "filter.finish", value: filters.finish,
                    options: [nil] + CardFinish.allCases.map { Optional($0) }, name: { $0?.label ?? "All finishes" }
                ) { filters.finish = $0 }
                Divider()
                CollectionMenu(
                    title: "Condition", identifier: "filter.condition", value: filters.condition,
                    options: [nil] + CardCondition.allCases.map { Optional($0) }, name: { $0?.label ?? "All conditions" }
                ) { filters.condition = $0 }
                Divider()
                CollectionMenu(
                    title: "Location", identifier: "filter.location", value: filters.location,
                    options: [nil] + model.destinations.map { Optional($0) },
                    name: { $0.map { model.name(of: $0) } ?? "All locations" }
                ) { filters.location = $0 }
            }
            Text("These filters work together with your search and the selected chip.")
                .font(.footnote)
                .foregroundStyle(Paper.muted)
            Button("Apply filters") {
                model.filters = filters
                dismiss()
            }
            .buttonStyle(CollectionButtonStyle())
            .accessibilityIdentifier("filter.apply")
        }
        .presentationDetents([.medium, .large])
    }
}
