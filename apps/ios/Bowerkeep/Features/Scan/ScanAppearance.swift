import SwiftUI

/// The system font styles scale with Dynamic Type. Keep the camera palette independent of iOS appearance.
enum Paper {
    static let background = Color(hex: 0xF2EDE2)
    static let raised = Color(hex: 0xFAF7F0)
    static let ink = Color(hex: 0x1F1C17)
    static let muted = Color(hex: 0x6B6459)
    static let rule = ink.opacity(0.12)
    static let forest = Color(hex: 0x3D5C47)
    static let green = Color(hex: 0x5C8A6B)
    static let night = Color(hex: 0x14120F)
    static let nightRaised = Color(hex: 0x1E1B16)
    static let cream = Color(hex: 0xF4F0E6)
    static let brass = Color(hex: 0xC8B06A)
    // Even over white video, brass and the muted captions must reach 4.5:1.
    static let readoutEdge = night.opacity(0.96)
    static let scanCaption = cream.opacity(0.76)
    static let scanMetadata = cream.opacity(0.75)
    // Keep small prices and warnings above 4.5:1 even on the darker paper.
    static let ochre = Color(hex: 0x886325)
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xff) / 255,
            green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255,
            opacity: 1
        )
    }
}

struct ViewfinderCorners: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let length = min(34, min(rect.width, rect.height) / 4)
        let radius = min(10, length / 2)
        for x: CGFloat in [rect.minX, rect.maxX] {
            for y: CGFloat in [rect.minY, rect.maxY] {
                let dx: CGFloat = x == rect.minX ? 1 : -1
                let dy: CGFloat = y == rect.minY ? 1 : -1
                path.move(to: CGPoint(x: x + dx * length, y: y))
                path.addLine(to: CGPoint(x: x + dx * radius, y: y))
                path.addQuadCurve(
                    to: CGPoint(x: x, y: y + dy * radius),
                    control: CGPoint(x: x, y: y)
                )
                path.addLine(to: CGPoint(x: x, y: y + dy * length))
            }
        }
        return path
    }
}

struct ShutterStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func feedback(pressed: Bool, reduceMotion: Bool) -> (scale: CGFloat, animation: Animation?) {
        guard !reduceMotion else { return (1, nil) }
        return (pressed ? 0.94 : 1, .easeOut(duration: 0.09))
    }

    func makeBody(configuration: Configuration) -> some View {
        let feedback = Self.feedback(pressed: configuration.isPressed, reduceMotion: reduceMotion)
        return configuration.label
            .scaleEffect(feedback.scale)
            .animation(feedback.animation, value: configuration.isPressed)
    }
}
