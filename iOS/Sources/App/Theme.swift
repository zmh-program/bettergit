import SwiftUI
import UIKit

extension UIColor {
    convenience init(light: UInt32, dark: UInt32) {
        self.init { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
        }
    }
}

enum Theme {
    static let surface = UIColor(light: 0xFFFFFF, dark: 0x121214)
    static let raised = UIColor(light: 0xF6F6F7, dark: 0x1C1C1F)
    // Between two places of a change, quieter than the title of a file.
    static let gap = UIColor(light: 0xFBFBFC, dark: 0x17171A)
    static let hover = UIColor(light: 0xEBEBEE, dark: 0x2A2A2E)
    static let line = UIColor(light: 0xE6E6E9, dark: 0x2B2B2F)

    static let text = UIColor(light: 0x1D1D22, dark: 0xE6E6E9)
    static let secondary = UIColor(light: 0x66666E, dark: 0xA0A0A8)
    static let faint = UIColor(light: 0x92929A, dark: 0x74747C)

    static let added = UIColor(light: 0x1A7F43, dark: 0x6FCF8F)
    static let addedRow = UIColor(light: 0xEAF7EE, dark: 0x14261B)
    static let addedMark = UIColor(light: 0xBCE7CA, dark: 0x285A3A)
    static let removed = UIColor(light: 0xC2363B, dark: 0xF08A8A)
    static let removedRow = UIColor(light: 0xFDEEEE, dark: 0x2D191C)
    static let removedMark = UIColor(light: 0xF8CACA, dark: 0x6B2F34)

    static let attention = UIColor(light: 0x2F6FDE, dark: 0x7FACFF)
    // Behind white text, which the accent of the dark is too light for.
    static let filled = UIColor(light: 0x2F6FDE, dark: 0x2F6FDE)
    // Where people talk, so a thread never reads as code.
    static let talk = UIColor(light: 0xF3F7FE, dark: 0x181D28)
    static let merged = UIColor(light: 0x7A4BD0, dark: 0xB39AF2)
    static let warning = UIColor(light: 0xA05A00, dark: 0xE9B15E)
    static let modified = UIColor(light: 0x5276A5, dark: 0x93B2D5)

    static func color(_ token: Token) -> UIColor {
        switch token {
        case .comment: comment
        case .keyword: keyword
        case .string: string
        case .number: number
        case .type: type
        case .call: call
        case .property: property
        case .tag: tag
        }
    }

    private static let comment = UIColor(light: 0x737983, dark: 0x8A909A)
    private static let keyword = UIColor(light: 0xA62C8C, dark: 0xF092CF)
    private static let string = UIColor(light: 0xAA4E16, dark: 0xEBAA82)
    private static let number = UIColor(light: 0x2A5BD0, dark: 0x9CBBFF)
    private static let type = UIColor(light: 0x0D7084, dark: 0x82D2E2)
    private static let call = UIColor(light: 0x5A46C6, dark: 0xBCB0FF)
    private static let property = UIColor(light: 0x3D6683, dark: 0xA8C6DC)
    private static let tag = UIColor(light: 0x1B6CA3, dark: 0x82C1EE)

    // Follows the text size of the system up to a limit, for bars that must leave room for the code.
    static func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular, limit: CGFloat = 28) -> UIFont {
        UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .systemFont(ofSize: size, weight: weight), maximumPointSize: limit)
    }
}

extension Color {
    static let surface = Color(uiColor: Theme.surface)
    static let raised = Color(uiColor: Theme.raised)
    static let plate = Color(uiColor: Theme.hover)
    static let hairline = Color(uiColor: Theme.line)
    static let ink = Color(uiColor: Theme.text)
    static let muted = Color(uiColor: Theme.secondary)
    static let faint = Color(uiColor: Theme.faint)
    static let added = Color(uiColor: Theme.added)
    static let removed = Color(uiColor: Theme.removed)
    static let attention = Color(uiColor: Theme.attention)
    static let filled = Color(uiColor: Theme.filled)
    static let warning = Color(uiColor: Theme.warning)
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
