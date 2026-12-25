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
    static let ochre = Color(hex: 0x8F6B2F)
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
