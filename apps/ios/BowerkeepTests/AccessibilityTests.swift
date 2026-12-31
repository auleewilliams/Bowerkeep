import SwiftUI
import Testing
import UIKit
@testable import Bowerkeep

@MainActor
struct AccessibilityTests {
    @Test func onlyTheLiveScannerUsesLightStatusIcons() {
        for tab in LibraryTab.allCases {
            let visible: ColorScheme = tab == .scan ? .dark : .light
            #expect(tab.colorScheme(tabsHidden: true) == .light)
            #expect(tab.colorScheme(tabsHidden: false) == visible)
        }
    }

    @Test func compactFeedbackKeepsTheFinishAndSpeaksTheExactPrinting() async throws {
        let store = try AppDatabase()
        let printing = CardPrinting.fixture(name: "River Gate", number: "42", finishes: [.nonfoil, .foil, .etched])
        for finish in CardFinish.allCases {
            let copies = try await store.add(
                printing, finish: finish, condition: .nearMint, to: .collection, quantity: 1
            )
            let copy = try #require(copies.first)
            let item = FiledScan(printing: printing, copy: copy)
            #expect(item.confirmation(compact: true) == "+1 River Gate · \(finish.label)")
            #expect(item.confirmation(compact: false) == "Added River Gate · \(finish.label)")
            #expect(item.spokenPrinting == "River Gate, TST · 42 · EN, \(finish.label)")
        }
    }

    @Test func reduceMotionKeepsTheShutterStillThroughoutAPress() {
        for pressed in [false, true] {
            let reduced = ShutterStyle.feedback(pressed: pressed, reduceMotion: true)
            #expect(reduced.scale == 1)
            #expect(reduced.animation == nil)
        }
        let resting = ShutterStyle.feedback(pressed: false, reduceMotion: false)
        let pressed = ShutterStyle.feedback(pressed: true, reduceMotion: false)
        #expect(resting.scale == 1)
        #expect(pressed.scale < resting.scale)
        #expect(pressed.animation != nil)
    }

    @Test func smallTextHasReadableContrastOnBothPaperSurfacesAndTheScanner() throws {
        for surface in [Paper.background, Paper.raised] {
            for text in [Paper.ink, Paper.muted, Paper.forest, Paper.ochre] {
                let ratio = try contrast(text, surface)
                #expect(ratio >= 4.5, "Small text on paper needs 4.5 to 1 contrast")
            }
        }
        for surface in [Paper.night, Paper.nightRaised, Paper.ink] {
            for text in [Paper.brass, Paper.cream] {
                let ratio = try contrast(text, surface)
                #expect(ratio >= 4.5)
            }
        }
        let action = try contrast(Paper.cream, Paper.forest)
        #expect(action >= 4.5)
    }

    @Test func scannerCaptionsStayReadableOverAWhiteCameraPreview() throws {
        // The lightest edge of the gradient over white is the worst case
        // for light text. Test both translucent layers, including the caption.
        let background = try luminance(Paper.readoutEdge, over: 1)
        for text in [Paper.scanCaption, Paper.scanMetadata, Paper.brass, Paper.cream] {
            let foreground = try luminance(text, over: background)
            let ratio = (max(foreground, background) + 0.05) / (min(foreground, background) + 0.05)
            #expect(ratio >= 4.5, "The camera readout needs 4.5 to 1 contrast on a bright table")
        }
    }

    private func contrast(_ foreground: Color, _ background: Color) throws -> Double {
        let first = try luminance(foreground)
        let second = try luminance(background)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    private func luminance(_ color: Color, over background: Double? = nil) throws -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, alpha: CGFloat = 0
        let converted = UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &alpha)
        if background == nil {
            try #require(converted && alpha == 1)
        } else {
            try #require(converted)
        }
        func linear(_ component: CGFloat) -> Double {
            let value = Double(component)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let light = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        guard alpha != 1 else { return light }
        // Opaque palette checks still reject any transparency. When an
        // underlay is specified, composite in linear light.
        let underlay = try #require(background)
        return Double(alpha) * light + (1 - Double(alpha)) * underlay
    }
}
