import SwiftUI

enum HighlightColorPalette {
    // Keep the reader's original swatches for markers. Ink must also be legible
    // on its own, including on a slightly tinted badge.
    private static let swatches: [Int16: (reader: UInt32, light: UInt32, dark: UInt32)] = [
        1: (0xF28B82, 0xC03630, 0xFF9E93),
        2: (0xC49BE0, 0x793FA5, 0xD5ACF6),
        3: (0x5BA8EE, 0x1766B2, 0x81C2FF),
        4: (0x5EC477, 0x1D713A, 0x7CDA97),
        5: (0xF2A84B, 0xA65405, 0xFFC06B)
    ]

    static func color(forColorStyle colorStyle: Int16?) -> Color? {
        guard let swatch = swatches[colorStyle ?? 0] else { return nil }
        return rgb(swatch.reader)
    }

    static func foregroundColor(forColorStyle colorStyle: Int16?, colorScheme: ColorScheme) -> Color? {
        guard let swatch = swatches[colorStyle ?? 0] else { return nil }
        return rgb(colorScheme == .dark ? swatch.dark : swatch.light)
    }

    static func markerBackgroundColor(forColorStyle colorStyle: Int16?, colorScheme: ColorScheme) -> Color? {
        color(forColorStyle: colorStyle)?.opacity(colorScheme == .dark ? 0.30 : 0.24)
    }

    static func name(forColorStyle colorStyle: Int16?) -> String? {
        switch colorStyle {
        case 1: return "红色"
        case 2: return "紫色"
        case 3: return "蓝色"
        case 4: return "绿色"
        case 5: return "黄色"
        default: return nil
        }
    }

    private static func rgb(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double(value >> 16) / 255,
              green: Double((value >> 8) & 0xff) / 255, blue: Double(value & 0xff) / 255)
    }
}
