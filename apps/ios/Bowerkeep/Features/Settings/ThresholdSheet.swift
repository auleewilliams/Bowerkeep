import SwiftUI

struct ThresholdSheet: View {
    let settings: SettingsModel
    @Environment(\.dismiss) private var dismiss
    @State private var amount = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        CollectionSheet(eyebrow: "SETTINGS", title: "High-value threshold") {
            Text("Flag each physical copy with an indicative value at or above this amount in Australian dollars.")
                .font(.subheadline)
                .foregroundStyle(Paper.muted)
            HStack {
                Text("A$").foregroundStyle(Paper.muted)
                TextField(CollectionText.aud(settings.threshold, prefix: false), text: $amount)
                    .keyboardType(.decimalPad)
                    .accessibilityLabel("Amount in Australian dollars")
                    .accessibilityIdentifier("threshold.amount")
            }
            .font(.title3.monospacedDigit())
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .background(Paper.raised, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Paper.rule).allowsHitTesting(false) }
            if let error {
                Text(error).font(.callout).foregroundStyle(Paper.ochre)
            }
            Button("Save threshold") { Task { await save() } }
                .buttonStyle(CollectionButtonStyle())
                .accessibilityIdentifier("threshold.save")
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await settings.saveThreshold(amount)
            dismiss()
        } catch ValueThreshold.Error.invalidAmount {
            error = "Enter zero or more with up to two decimal places, such as 20.50."
        } catch {
            self.error = "Couldn’t save the threshold. Your previous amount is unchanged."
        }
    }
}
