import SwiftUI

/// An overlay keeps confirmation feedback independent of the measured Vision crop.
struct ScanActivity: View {
    let session: ScanSessionModel
    let paused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var confirming: UUID?

    var body: some View {
        Group {
            if !paused {
                if let message = session.message {
                    ScrollView {
                        Text(message).font(.callout)
                            .padding(12)
                            .background(Paper.ink, in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityIdentifier("scan.error")
                    }
                    .scrollBounceBehavior(.basedOnSize)
                } else if let latest = session.recent.first, confirming == latest.id {
                    toast(latest)
                } else {
                    ViewThatFits(in: .vertical) {
                        recentRows(3)
                        recentRows(2)
                        recentRows(1)
                    }
                }
            }
        }
        .onChange(of: session.count) { old, new in
            if new > old, let item = session.recent.first {
                confirming = item.id
                if UIAccessibility.isVoiceOverRunning {
                    let announcement = "Added \(item.spokenPrinting). \(session.countLabel)."
                    UIAccessibility.post(notification: .announcement, argument: announcement)
                }
            } else {
                confirming = nil
            }
        }
        .task(id: confirming) {
            guard confirming != nil else { return }
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { confirming = nil }
        }
    }

    private func recentRows(_ limit: Int) -> some View {
        VStack(spacing: 6) {
            ForEach(session.recent.prefix(limit)) { item in
                HStack(spacing: 10) {
                    Text("+1").font(.caption.monospaced().bold())
                    Text(item.printing.name)
                        .font(.system(.subheadline, design: .serif, weight: .semibold))
                    Spacer(minLength: 0)
                    if !typeSize.isAccessibilitySize {
                        Text(item.printing.setCode.uppercased()).font(.caption2.monospaced())
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .padding(.vertical, typeSize.isAccessibilitySize ? 4 : 8)
                .padding(.horizontal, 11)
                .background(Paper.forest.opacity(0.94), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Added \(item.spokenPrinting)")
            }
        }
    }

    private func toast(_ item: FiledScan) -> some View {
        let value = session.value(for: item.printing, finish: item.copy.finish)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.confirmation(compact: typeSize.isAccessibilitySize))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(typeSize.isAccessibilitySize ? 1 : 2)
                    .truncationMode(.middle)
                    .minimumScaleFactor(0.6)
                    .accessibilityLabel("Added \(item.spokenPrinting)")
                if let value, let amount = value.audMinorUnits, amount >= session.threshold {
                    Text("\(value.amountLabel) · Indicative")
                        .font(.caption.monospaced().weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(Paper.brass)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if session.canUndo && !typeSize.isAccessibilitySize {
                Button {
                    Task { await session.undo(expected: item.id) }
                } label: {
                    Text("Undo")
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 48, minHeight: 48)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(Paper.brass)
                .accessibilityValue(Text(item.spokenPrinting))
                .accessibilityIdentifier("scan.toastUndo")
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 6)
        .background(Paper.ink, in: RoundedRectangle(cornerRadius: 12))
    }
}
