import SwiftUI

struct CameraScreen: View {
    let model: ScanCameraModel
    let session: ScanSessionModel
    let paused: Bool
    let search: () -> Void
    let configure: () -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    @State private var closing = false
    @State private var retry = UUID()
    @State private var guideSpace = CGRect.zero

    private struct Activation: Equatable {
        let enabled: Bool
        let retry: UUID
    }

    private var enabled: Bool { phase == .active && !paused && !closing }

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

    /// Reserve this space even before the first addition. A confirmation or a
    /// third recent card must never move the crop or cover the lower corners.
    private var feedbackHeight: CGFloat {
        let available = guideSpace.height
        let withFullGuide = available - 268 * 7 / 5 - 12
        return min(available * 0.36, max(76, min(128, withFullGuide)))
    }

    private func viewfinder(in preview: CGRect) -> Viewfinder {
        // Use the actual space between the controls, including any wrapped text.
        // Keep the guide and Vision crop in the same full-bleed preview coordinates.
        let top = max(0, guideSpace.minY - preview.minY + 2)
        let bottom = min(preview.height, guideSpace.maxY - preview.minY - feedbackHeight - 8)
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

    private var focusMessage: String {
        let steady = model.stable || locked
        if typeSize.isAccessibilitySize { return steady ? "STEADY" : "SEEKING" }
        return steady ? "STEADY · FOCUS OK" : "SEEKING EDGES"
    }

    private var focusReadout: some View {
        let percentage = confidence.map { $0.formatted(.percent) } ?? "No reading"
        return VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: progress).tint(guideColor)
            // Reserve a full line so a change of focus cannot move the guide or reset OCR.
            Text(" ")
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hidden()
                .overlay(alignment: .leading) {
                    Text(focusMessage)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .font(.caption2.monospaced())
                .foregroundStyle(Paper.scanCaption)
        }
        .frame(minHeight: 48, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        // At smaller type sizes the bar and caption fill only part of this
        // space. Give VoiceOver the entire readout without moving the crop.
        .contentShape(.accessibility, Rectangle())
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel("Title confidence")
        .accessibilityValue(Text(verbatim: "\(percentage), \(focusMessage)"))
        .accessibilityIdentifier("camera.confidence")
    }

    private var controls: some View {
        // Fade only in the gaps between the controls and the guide. Even
        // the last line of a wrapped readout needs the full dark backing.
        let headerGap: CGFloat = 6
        let footerGap: CGFloat = typeSize.isAccessibilitySize ? 8 : 24
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    doneButton
                    focusReadout
                }
                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 150, alignment: .leading)
                Spacer(minLength: 0)
                if typeSize.isAccessibilitySize { manualIcon }
                tally
                    .frame(maxWidth: typeSize.isAccessibilitySize ? 138 : 180, alignment: .trailing)
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, headerGap)
            .background {
                VStack(spacing: 0) {
                    Paper.readoutEdge
                    LinearGradient(colors: [Paper.readoutEdge, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: headerGap)
                }
                .ignoresSafeArea(edges: .top)
            }
            Spacer(minLength: 0)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { guideSpace = $0 }
                .overlay(alignment: .bottom) {
                    ScanActivity(session: session, paused: paused)
                        .frame(height: feedbackHeight, alignment: .bottom)
                        .padding(.horizontal, 18)
                }
            VStack(spacing: 14) {
                readout
                ZStack {
                    HStack {
                        if !typeSize.isAccessibilitySize { manualIcon }
                        Spacer()
                        undoButton
                    }
                    shutter
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 22)
            .padding(.top, footerGap)
            .background {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, Paper.readoutEdge], startPoint: .top, endPoint: .bottom)
                        .frame(height: footerGap)
                    Paper.readoutEdge
                }
                .ignoresSafeArea(edges: .bottom)
            }
        }
    }

    private var shutter: some View {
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

    private var manualIcon: some View {
        manualButton
            .labelStyle(.iconOnly)
            .font(.title3)
            .foregroundStyle(Paper.brass)
    }

    // Locking the destination hides its chevron. The count and destination
    // remain useful throughout the session, so keep both at full contrast.
    private struct TallyStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
        }
    }

    private var tally: some View {
        Button(action: configure) {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: "\(session.count)")
                        .font(.largeTitle.monospaced().bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                    // Keep the same header size while the tally changes or a look-up runs.
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(Paper.brass)
                        .opacity(session.canConfigure ? 1 : 0)
                        .overlay {
                            if session.busy { ProgressView().tint(Paper.brass).controlSize(.small) }
                        }
                        .accessibilityHidden(true)
                }
                Text((typeSize.isAccessibilitySize ? session.destinationName : "Into \(session.destinationName)").uppercased())
                    .font(.caption2.monospaced())
                    .tracking(0.6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(Paper.scanCaption)
            }
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(TallyStyle())
        .disabled(!session.canConfigure || model.isCapturing)
        .accessibilityLabel("Scan destination and condition")
        .accessibilityValue("\(session.countLabel) · \(session.destinationLabel)")
        .accessibilityHint(session.canConfigure ? "Choose where to file" : "Start a new session to change destination")
        .accessibilityIdentifier("scan.configure")
    }

    private var doneButton: some View {
        Button {
            guard !closing else { return }
            closing = true
            model.stop()
            Task {
                await session.end()
                closing = false
            }
        } label: {
            Text("Done")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .foregroundStyle(Paper.brass)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .disabled(!session.canScan || session.busy || model.isCapturing)
        .accessibilityHint("End scanning and show the session summary")
        .accessibilityIdentifier("scan.done")
    }

    private var undoButton: some View {
        let displayed = session.recent.first
        return Button {
            guard let displayed else { return }
            Task { await session.undo(expected: displayed.id) }
        } label: {
            Group {
                if typeSize.isAccessibilitySize {
                    Image(systemName: "arrow.uturn.backward")
                } else {
                    Text("Undo").font(.subheadline.weight(.semibold))
                }
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Undo")
        .accessibilityValue(Text(session.canUndo ? displayed?.spokenPrinting ?? "" : ""))
        .accessibilityHint("Remove the most recently filed copy")
        .foregroundStyle(Paper.cream.opacity(session.canUndo ? 1 : 0.35))
        .disabled(!session.canUndo)
        .accessibilityIdentifier("scan.undo")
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
                // Keep one stable, untruncated reading across both layouts.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "\(title), \(footerText), \(lockText)"))
                .accessibilityIdentifier("camera.readout")
            }
        }
    }

    private var titleLabel: some View {
        Text(title)
            .font(titleFont)
            .foregroundStyle(locked ? Paper.cream : Paper.scanCaption)
            .lineLimit(2)
            .minimumScaleFactor(0.75)
    }

    private var footerText: String {
        let evidence = reading?.evidence
        let number = evidence?.collectorNumber
        let fields = [
            evidence?.setCode.value,
            number?.needsReview == false ? number?.value : nil,
            evidence?.language.value?.uppercased()
        ]
        return fields.map { $0 ?? "—" }.joined(separator: " · ")
    }

    private var footerLabel: some View {
        Text(verbatim: footerText)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .font(.caption.monospaced())
            .foregroundStyle(Paper.scanMetadata)
    }

    private var lockText: String {
        locked ? "LOCKED \((confidence ?? 0).formatted(.number.precision(.fractionLength(2))))" : "HOLD STEADY"
    }

    private var lockLabel: some View {
        Text(verbatim: lockText)
            .font(.caption2.monospaced().weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(locked ? Paper.brass : Paper.scanCaption)
    }

    private var manualButton: some View {
        Button(action: search) {
            Label("Search manually", systemImage: "magnifyingglass")
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .disabled(!session.canScan || session.busy || model.isCapturing)
        .accessibilityLabel("Search manually")
        .accessibilityIdentifier("camera.manualSearch")
    }

    private var fallback: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    doneButton
                    Spacer()
                    tally
                }
                if let message = session.message {
                    Text(message).font(.callout).foregroundStyle(Paper.brass)
                }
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
                if session.count > 0 {
                    HStack {
                        Text(session.countLabel).font(.body.monospaced())
                        Spacer()
                        undoButton
                    }
                }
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
