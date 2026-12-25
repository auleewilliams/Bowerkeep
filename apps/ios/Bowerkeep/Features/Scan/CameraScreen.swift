import SwiftUI

struct CameraScreen: View {
    let model: ScanCameraModel
    let paused: Bool
    let search: () -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    @State private var retry = UUID()
    @State private var guideSpace = CGRect.zero

    private struct Activation: Equatable {
        let enabled: Bool
        let retry: UUID
    }

    private var enabled: Bool { phase == .active && !paused }

    var body: some View {
        ZStack {
            Paper.night.ignoresSafeArea()
            GeometryReader { proxy in
                let layout = viewfinder(in: proxy.frame(in: .global))
                ZStack {
                    if enabled && model.access.canCapture {
                        viewfinderBackground(in: layout.guide)
                            .accessibilityHidden(true)
                        ViewfinderCorners()
                            .stroke(guideColor, lineWidth: 3)
                            .frame(width: layout.guide.width, height: layout.guide.height)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Card guide")
                            .accessibilityHint("Align one card inside the four corners")
                            .accessibilityIdentifier("camera.guide")
                            .position(x: layout.guide.midX, y: layout.guide.midY)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .task(id: Activation(enabled: enabled, retry: retry)) {
                    guard enabled else {
                        model.stop()
                        return
                    }
                    await model.start()
                }
                .onChange(of: layout, initial: true) { _, new in model.update(new) }
            }
            .ignoresSafeArea()
            if phase == .active {
                switch model.access {
                case .authorized: controls
                case .undetermined:
                    ProgressView("Preparing camera").tint(Paper.cream)
                case .denied, .restricted, .unavailable: fallback
                }
            }
        }
        .onDisappear { model.stop() }
        .foregroundStyle(Paper.cream)
        .preferredColorScheme(.dark)
    }

    private func viewfinder(in preview: CGRect) -> Viewfinder {
        // Use the actual space between the controls, including any wrapped text.
        // Keep the guide and Vision crop in the same full-bleed preview coordinates.
        let top = max(0, guideSpace.minY - preview.minY + 2)
        let bottom = min(preview.height, guideSpace.maxY - preview.minY - 2)
        let width = max(0, min(268, preview.width - 52, (bottom - top) * 5 / 7))
        let height = width * 7 / 5
        let y = max(top, min((preview.height - height) / 2, bottom - height))
        let guide = CGRect(x: (preview.width - width) / 2, y: y, width: width, height: height)
        return Viewfinder(guide: guide, preview: preview.size)
    }

    @ViewBuilder private func viewfinderBackground(in guide: CGRect) -> some View {
        if let layer = model.camera.previewLayer {
            CameraPreview(preview: layer)
        } else {
            #if DEBUG
            RadialGradient(
                colors: [Paper.ink, Paper.nightRaised, Paper.night],
                center: .center, startRadius: 30, endRadius: 430
            )
            ViewThatFits {
                VStack(spacing: 10) {
                    Image(systemName: "viewfinder").font(.title)
                    Text("Simulator").font(.caption.monospaced()).lineLimit(1)
                }
                Image(systemName: "viewfinder").resizable().scaledToFit().frame(maxWidth: 36)
            }
            .foregroundStyle(Paper.cream.opacity(0.64))
            .frame(width: max(0, guide.width - 12), height: max(0, guide.height - 12))
            .position(x: guide.midX, y: guide.midY)
            #endif
        }
    }

    private var reading: CameraText? { model.still ?? model.live }
    private var title: String { reading?.singleTitle?.text ?? "Align one card" }
    private var confidence: Double? { reading?.singleTitle?.confidence }
    private var locked: Bool { model.still?.singleTitle != nil }
    private var guideColor: Color { locked ? Paper.green : Paper.cream.opacity(0.38) }
    private var progress: Double { min(1, max(0, confidence ?? 0.18)) }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Scan").font(.headline)
                    ProgressView(value: progress)
                        .tint(guideColor)
                        .accessibilityLabel("Title confidence")
                        .accessibilityValue(confidence.map { $0.formatted(.percent) } ?? "No reading")
                    // The longer focus message scales down at accessibility sizes.
                    // Reserve a full line so this cannot move the guide or reset OCR.
                    Text(" ")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hidden()
                        .overlay(alignment: .leading) {
                            Text(model.stable || locked ? "STEADY · FOCUS OK" : "SEEKING EDGES")
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                        .font(.caption2.monospaced())
                        .foregroundStyle(Paper.cream.opacity(0.76))
                }
                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 150, alignment: .leading)
                Spacer(minLength: 0)
                manualButton
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .foregroundStyle(Paper.brass)
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 26)
            .background(LinearGradient(colors: [Paper.night.opacity(0.86), .clear],
                                       startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            Spacer(minLength: 0)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { guideSpace = $0 }
            VStack(spacing: 14) {
                readout
                Button(action: model.shutter) {
                    Circle()
                        .fill(Paper.cream)
                        .frame(width: 76, height: 76)
                        .overlay(Circle().stroke(Paper.ink.opacity(0.16), lineWidth: 1.5).padding(8))
                        .background(Circle().fill(Paper.cream.opacity(0.16)).padding(-5))
                        .overlay {
                            if model.isCapturing { ProgressView().tint(Paper.ink) }
                        }
                }
                .buttonStyle(ShutterStyle())
                .disabled(!model.canShoot)
                .accessibilityLabel("Capture card")
                .accessibilityHint("Read the card inside the guide")
                .accessibilityIdentifier("camera.shutter")
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 22)
            .padding(.top, 36)
            .background(LinearGradient(colors: [.clear, Paper.night.opacity(0.9)],
                                       startPoint: .top, endPoint: .center).ignoresSafeArea())
        }
    }

    private var titleFont: Font { .system(.title2, design: .serif, weight: .semibold) }

    private var readout: some View {
        // Reserve the stacked readout's height once per text size. Live OCR
        // must never change the guide or restart the three-frame capture gate.
        VStack(spacing: 4) {
            Text(" ").font(titleFont).lineLimit(2, reservesSpace: true)
            Text(" ").font(.caption.monospaced())
            Text(" ").font(.caption2.monospaced().weight(.semibold))
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .hidden()
        .overlay(alignment: .bottomLeading) {
            if model.unreadable {
                Text("Tap the shutter to retry or search manually.")
                    .font(.callout)
                    .minimumScaleFactor(0.7)
                    .accessibilityIdentifier("camera.unreadable")
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        titleLabel.fixedSize()
                        footerLabel.fixedSize()
                        Spacer(minLength: 0)
                        lockLabel.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        titleLabel
                        footerLabel
                        lockLabel
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("camera.readout")
            }
        }
    }

    private var titleLabel: some View {
        Text(title)
            .font(titleFont)
            .foregroundStyle(Paper.cream.opacity(locked ? 1 : 0.76))
            .lineLimit(2)
            .minimumScaleFactor(0.75)
    }

    private var footerLabel: some View {
        let evidence = reading?.evidence
        let number = evidence?.collectorNumber
        let fields = [
            evidence?.setCode.value,
            number?.needsReview == false ? number?.value : nil,
            evidence?.language.value?.uppercased()
        ]
        return Text(fields.map { $0 ?? "—" }.joined(separator: " · "))
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .font(.caption.monospaced())
            .foregroundStyle(Paper.cream.opacity(0.75))
    }

    private var lockLabel: some View {
        Text(locked ? "LOCKED \((confidence ?? 0).formatted(.number.precision(.fractionLength(2))))" : "HOLD STEADY")
            .font(.caption2.monospaced().weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(locked ? Paper.brass : Paper.cream.opacity(0.76))
    }

    private var manualButton: some View {
        Button(action: search) {
            Label("Search manually", systemImage: "magnifyingglass")
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Search manually")
        .accessibilityIdentifier("camera.manualSearch")
    }

    private var fallback: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "camera")
                    .font(.largeTitle)
                    .foregroundStyle(Paper.brass)
                    .accessibilityHidden(true)
                Text(model.access == .denied ? "Camera access is off" :
                        model.access == .restricted ? "Camera access is restricted" : "Camera unavailable")
                    .font(.system(.largeTitle, design: .serif, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Search for a card by name or find its exact printing using the set code and collector number.")
                    .font(.body)
                    .foregroundStyle(Paper.cream.opacity(0.78))
                manualButton
                    .font(.headline)
                    .foregroundStyle(Paper.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(Paper.cream, in: RoundedRectangle(cornerRadius: 12))
                if model.access == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("Open iPhone Settings") { openURL(url) }
                        .frame(minHeight: 44)
                        .foregroundStyle(Paper.brass)
                } else if model.access == .unavailable {
                    Button("Try camera again") { retry = UUID() }
                        .frame(minHeight: 44)
                        .foregroundStyle(Paper.brass)
                }
            }
            .frame(maxWidth: 460, alignment: .leading)
            .padding(24)
        }
        .defaultScrollAnchor(.center, for: .alignment)
    }
}
