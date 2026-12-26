import SwiftUI

struct ValueScreen: View {
    let model: ValueModel
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var linkFailed = false

    private var deadline: Date? { phase == .active ? model.list?.nextChange : nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                heading
                if model.needsReload {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Couldn’t load current values. Any previous results may be out of date.")
                        Button("Reload values") { Task { await model.reload() } }
                            .frame(minHeight: 44)
                    }
                    .font(.callout)
                    .padding(.horizontal, 18)
                }
                if let list = model.list {
                    banner
                    if list.nearMint.isEmpty {
                        Text("No Near Mint cards at this threshold.")
                            .font(.subheadline)
                            .foregroundStyle(Paper.muted)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 16)
                    } else {
                        rows(list.nearMint, section: "nearMint")
                    }
                    if !list.otherConditions.isEmpty {
                        subheading("Valuable, played or damaged")
                        rows(list.otherConditions, section: "other")
                    }
                    if !list.unconfirmed.isEmpty {
                        subheading("Missing or stale values")
                        rows(list.unconfirmed, section: "unconfirmed")
                    }
                    handoff
                } else if !model.needsReload {
                    ProgressView("Reading values…").frame(maxWidth: .infinity).padding()
                }
            }
            .padding(.bottom, 24)
        }
        .background(Paper.background.ignoresSafeArea())
        .foregroundStyle(Paper.ink)
        .tint(Paper.forest)
        .task(id: phase) {
            guard phase == .active else { return }
            model.updateAge(at: .now)
            await model.reload()
        }
        .onChange(of: model.settings.threshold) { model.updateAge(at: .now) }
        .task(id: deadline) { [deadline] in
            guard let deadline else { return }
            let delay = deadline.timeIntervalSinceNow
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            model.updateAge(at: .now)
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Value")
                    .font(.system(.title, design: .serif, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { Task { await model.refresh() } } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Paper.forest)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Refresh prices and AUD rate")
                .accessibilityHint("May use mobile data")
                .accessibilityIdentifier("value.refresh")
                .disabled(model.refreshing)
            }
            Text(threshold)
                .font(.caption2.monospaced().weight(.medium))
                .foregroundStyle(Paper.muted)
                .accessibilityIdentifier("value.threshold")
            if model.settings.thresholdUnavailable {
                Text("Couldn’t read the saved threshold. Set a new amount in Collection settings.")
                    .font(.footnote).foregroundStyle(Paper.ochre)
            }
            if model.refreshing || model.checked {
                Text(refreshStatus)
                    .font(.footnote)
                    .foregroundStyle(model.refreshFailed ? Paper.ochre : Paper.muted)
                    .accessibilityIdentifier("value.refreshStatus")
            }
        }
        .padding(.top, 5)
        .padding(.horizontal, 18)
        .padding(.bottom, 14)
    }

    private var threshold: String {
        let label = "THRESHOLD \(CollectionText.thresholdLabel(model.settings.threshold))"
        guard let date = model.list?.latestPrice else { return label }
        let stamp = date.formatted(date: .abbreviated, time: .shortened).uppercased()
        return label + " · LATEST PRICE " + stamp
    }

    private var refreshStatus: String {
        if model.refreshing { return "Checking prices and the AUD rate…" }
        return model.refreshFailed
            ? "Some prices or the AUD rate couldn’t be refreshed. Showing available cached values."
            : "Prices and AUD rate checked."
    }

    private var banner: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Check with MTG Mate — Near Mint only")
                .font(.footnote.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("value.nearMint")
            Text("Indicative only. Verify current acceptance terms on their buylist.")
                .font(.caption)
                .accessibilityIdentifier("value.terms")
        }
        .foregroundStyle(Paper.forest)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Paper.forest.opacity(0.10))
        .overlay(alignment: .top) { Paper.rule.frame(height: 1) }
        .overlay(alignment: .bottom) { Paper.rule.frame(height: 1) }
    }

    private func subheading(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Paper.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Paper.ink.opacity(0.05))
            .overlay(alignment: .bottom) { Paper.rule.frame(height: 1) }
            .accessibilityAddTraits(.isHeader)
    }

    private func rows(_ lines: [ValueList.Line], section: String) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(lines) { line in
                ValueRow(line: line, section: section)
            }
        }
    }

    private var handoff: some View {
        CollectionPanel {
            VStack(alignment: .leading, spacing: 6) {
                Text("Prices are indicative retail-market data from Scryfall (USD), converted at the ECB daily rate. Never a confirmed offer.")
                    .font(.footnote)
                    .foregroundStyle(Paper.muted)
                    .accessibilityIdentifier("value.disclaimer")
                if let rate = model.list?.rate {
                    let day = rate.effectiveAt.formatted(.iso8601.year().month().day())
                    Text("\(rate.source) · \(day)")
                        .font(.caption.monospaced())
                        .foregroundStyle(Paper.muted)
                }
                if let url = ValueModel.buylistURL {
                    Button {
                        openURL(url) { accepted in linkFailed = !accepted }
                    } label: {
                        Text("Open MTG Mate buylist →")
                            .foregroundStyle(Paper.forest)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(.isLink)
                    .accessibilityHint("Opens the public website")
                    .accessibilityIdentifier("value.buylist")
                }
                if linkFailed {
                    Text("Couldn’t open the buylist. Try again later.")
                        .font(.footnote)
                        .foregroundStyle(Paper.ochre)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 6)
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
    }
}
