import SwiftUI

/// Maps WeRead `colorStyle` integer values to SwiftUI colors,
/// matching the palette used by the WeRead web reader.
enum HighlightColorPalette {
    /// Returns the color for a given colorStyle, or nil if unknown / nil
    /// (caller should fall back to the default appearance).
    static func color(forColorStyle colorStyle: Int16?) -> Color? {
        guard let value = colorStyle else { return nil }
        switch value {
        case 0: return .yellow
        case 1: return Color(red: 0xF2 / 255.0, green: 0x8B / 255.0, blue: 0x82 / 255.0) // 红
        case 2: return Color(red: 0xC4 / 255.0, green: 0x9B / 255.0, blue: 0xE0 / 255.0) // 紫
        case 3: return Color(red: 0x5B / 255.0, green: 0xA8 / 255.0, blue: 0xEE / 255.0) // 蓝
        case 4: return Color(red: 0x5E / 255.0, green: 0xC4 / 255.0, blue: 0x77 / 255.0) // 绿
        case 5: return Color(red: 0xF2 / 255.0, green: 0xA8 / 255.0, blue: 0x4B / 255.0) // 橙
        default: return nil
        }
    }
}
