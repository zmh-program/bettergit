import AppKit
import SwiftUI

extension NSColor {
    convenience init(light: UInt32, dark: UInt32) {
        self.init(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1
            )
        }
    }
}

enum Theme {
    static let surface = NSColor(light: 0xFFFFFF, dark: 0x1C1C1E)
    static let raised = NSColor(light: 0xF6F6F7, dark: 0x252528)
    static let hover = NSColor(light: 0xEEEEF0, dark: 0x2E2E32)
    static let line = NSColor(light: 0xE6E6E9, dark: 0x323236)
    static let rail = NSColor(light: 0xD5D5DA, dark: 0x45454B)
    // Lies over whatever is behind it, so code keeps its plate in a band of changes.
    static let plate = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.055) : NSColor(white: 0, alpha: 0.04)
    }
    // Lies over the material of the sidebar, which is a heavy grey next to white panes. The dark one stays as it is.
    static let wash = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .clear : NSColor(white: 1, alpha: 0.6)
    }
    static let text = NSColor(light: 0x1D1D22, dark: 0xE3E3E6)
    static let secondary = NSColor(light: 0x6A6A72, dark: 0x9C9CA4)
    static let faint = NSColor(light: 0x9D9DA5, dark: 0x6C6C74)

    static let added = NSColor(light: 0x1A7F43, dark: 0x6FCF8F)
    static let addedRow = NSColor(light: 0xEAF7EE, dark: 0x1C2E23)
    static let addedMark = NSColor(light: 0xBCE7CA, dark: 0x2B5B3C)
    static let removed = NSColor(light: 0xC2363B, dark: 0xF08A8A)
    static let removedRow = NSColor(light: 0xFDEEEE, dark: 0x352023)
    static let removedMark = NSColor(light: 0xF8CACA, dark: 0x6B3034)
    // For lines that changed in a way that needs no reading, and for lines that only moved.
    static let addedHush = NSColor(light: 0xF6FBF8, dark: 0x1D2420)
    static let removedHush = NSColor(light: 0xFEF8F8, dark: 0x282021)
    static let movedRow = NSColor(light: 0xF1F5FC, dark: 0x202631)

    static let match = NSColor(light: 0xFFE28A, dark: 0x6B5714)
    static let currentMatch = NSColor(light: 0xFFB938, dark: 0xB07A12)
    static let merged = NSColor(light: 0x7A4BD0, dark: 0xB39AF2)
    static let attention = NSColor(light: 0x2F6FDE, dark: 0x7FACFF)
    static let warning = NSColor(light: 0xA05A00, dark: 0xE9B15E)

    static func color(_ token: Token) -> NSColor {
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

    private static let comment = NSColor(light: 0x7E848E, dark: 0x858B95)
    private static let keyword = NSColor(light: 0xA62C8C, dark: 0xF092CF)
    private static let string = NSColor(light: 0xAA4E16, dark: 0xEBAA82)
    private static let number = NSColor(light: 0x2A5BD0, dark: 0x9CBBFF)
    private static let type = NSColor(light: 0x0D7084, dark: 0x82D2E2)
    private static let call = NSColor(light: 0x5A46C6, dark: 0xBCB0FF)
    private static let property = NSColor(light: 0x3D6683, dark: 0xA8C6DC)
    private static let tag = NSColor(light: 0x1B6CA3, dark: 0x82C1EE)
}

extension CGContext {
    // Fills a plate in the color that is set. Its corners bend the way those of the system do.
    func fill(plate: CGRect) {
        addPath(Path(roundedRect: plate, cornerRadius: 8, style: .continuous).cgPath)
        fillPath()
    }
}

extension Color {
    static let surface = Color(nsColor: Theme.surface)
    static let raised = Color(nsColor: Theme.raised)
    static let hairline = Color(nsColor: Theme.line)
    static let ink = Color(nsColor: Theme.text)
    static let muted = Color(nsColor: Theme.secondary)
    static let faint = Color(nsColor: Theme.faint)
    static let added = Color(nsColor: Theme.added)
    static let removed = Color(nsColor: Theme.removed)
}
