import EchoLibraryCore
import SwiftUI

/// The roles a color can have in a Podium theme, with the names that Podium uses.
enum Role: String, CaseIterable {
    case background, text
    case second = "text_secondary"
    case third = "text_tertiary"
    case bar = "selection_background"
    case barTop = "selection_top"
    case barShine = "selection_shine"
    case barText = "selection_text"
    case header = "header_background"
    case headerTop = "header_top"
    case headerText = "header_text"
    case line = "divider"
    case scrollMark = "scrollbar_thumb"
    case danger, success, chevron

    /// The order of the colors in a theme file.
    static let inFile: [Role] = [
        .background, .text, .second, .third, .bar, .barTop, .barShine, .barText, .header, .headerTop, .headerText, .line, .scrollMark,
        .danger, .success, .chevron,
    ]
}

/// A Podium theme. The window uses its colors in the same way as the Echo does.
struct Theme: Codable, Equatable, Identifiable {
    typealias RGB = [Int]
    struct Gradient: Codable, Equatable {
        var top: RGB
        var bottom: RGB
    }
    enum Source: String, Codable {
        case podium = "Podium"
        case gallery = "Gallery"
        case own = "Yours"
        case app = "App"
    }
    /// How the selected row looks.
    enum Selection: Int, Codable { case glossy, flat, outlined }

    var name: String
    var by: Source
    var colors: [String: RGB]
    var selection: Selection
    /// Behind the song that is playing.
    var gradient: Gradient?
    /// The theme file as hexadecimal text.
    var raw: String?

    var id: String { by.rawValue + "/" + name }

    static let standard = "iPod Classic Black"

    /// The themes that come with the app.
    static let included: [Theme] = {
        guard let file = Bundle.main.url(forResource: "themes", withExtension: "json") else { return [] }
        return (try? load(file)) ?? []
    }()

    static func load(_ file: URL) throws -> [Theme] { try JSONDecoder().decode([Theme].self, from: Data(contentsOf: file)) }

    /// Used when the file with all themes is missing.
    static let plain = Theme(
        name: "Plain", by: .app,
        colors: [
            "background": [24, 24, 24], "text": [255, 255, 255], "text_secondary": [140, 141, 148], "text_tertiary": [115, 113, 107],
            "selection_background": [57, 56, 66], "selection_top": [115, 117, 123], "selection_shine": [255, 255, 255],
            "selection_text": [255, 255, 255],
            "header_background": [16, 20, 16], "header_top": [74, 77, 82], "header_text": [255, 255, 255], "divider": [99, 97, 99],
            "scrollbar_thumb": [181, 178, 181], "danger": [247, 93, 82], "success": [115, 178, 123], "chevron": [132, 129, 132],
        ], selection: .glossy)

    // MARK: colors

    subscript(_ role: Role) -> Color { Color(nsColor: color(role)) }

    func color(_ role: Role) -> NSColor {
        let rgb = colors[role.rawValue] ?? [128, 128, 128]
        switch role {
        case .second: return Self.color(readable(rgb, contrast: 5.2))
        case .third: return Self.color(readable(rgb, contrast: 4.2))
        default: return Self.color(rgb)
        }
    }

    static func color(_ rgb: RGB) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb[0]) / 255, green: CGFloat(rgb[1]) / 255, blue: CGFloat(rgb[2]) / 255, alpha: 1)
    }

    /// Some themes have side text that is fine on the Echo's bright little screen but too faint for a whole window of small text. It is moved
    /// towards the color of the main text, just as far as needed.
    private func readable(_ rgb: RGB, contrast wanted: Double) -> RGB {
        guard let background = colors[Role.background.rawValue], let text = colors[Role.text.rawValue] else { return rgb }
        let back = Self.luminance(background)
        for step in 0...20 {
            let mixed = zip(rgb, text).map { $0 + ($1 - $0) * step / 20 }
            let front = Self.luminance(mixed)
            if (max(front, back) + 0.05) / (min(front, back) + 0.05) >= wanted { return mixed }
        }
        return text
    }

    /// The brightness of a color as the accessibility guidelines (WCAG) define it.
    private static func luminance(_ rgb: RGB) -> Double {
        let linear = rgb.map { value -> Double in
            let part = Double(value) / 255
            return part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    var isDark: Bool { Self.luminance(colors[Role.background.rawValue] ?? [0, 0, 0]) < 0.2 }

    /// The color of text on the selected row.
    var pickedText: Role { selection == .outlined ? .barTop : .barText }

    var headerFade: LinearGradient { LinearGradient(colors: [self[.headerTop], self[.header]], startPoint: .top, endPoint: .bottom) }

    var playerFade: LinearGradient {
        let colors =
            gradient.map { [Color(nsColor: Self.color($0.top)), Color(nsColor: Self.color($0.bottom))] } ?? [
                self[.background], self[.background],
            ]
        return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }

    /// Draws the selected row of a list.
    func drawBar(in area: NSRect, isFlipped: Bool) {
        switch selection {
        case .outlined:
            let path = NSBezierPath(rect: area.insetBy(dx: 5.5, dy: 1.5))
            path.lineWidth = 1
            color(.barTop).setStroke()
            path.stroke()
        case .flat:
            color(.bar).setFill()
            area.fill()
        case .glossy:
            NSGradient(starting: color(.barTop), ending: color(.bar))?.draw(in: area, angle: isFlipped ? 90 : -90)
            color(.barShine).setFill()
            NSRect(x: area.minX, y: isFlipped ? area.minY : area.maxY - 1, width: area.width, height: 1)
                .fill()
        }
    }

    // MARK: theme files

    /// Reads a theme file: "PTHM", version, flags, 18 colors with 16 bits each, and a checksum.
    init?(file bytes: [UInt8], name: String, by source: Source = .own) {
        guard EchoDrive.isTheme(bytes), let selection = Selection(rawValue: Int(bytes[5] & 3)) else { return nil }
        func color(_ index: Int) -> RGB {
            let packed = Int(bytes[8 + 2 * index]) | Int(bytes[9 + 2 * index]) << 8
            return [(packed >> 11 & 31) * 255 / 31, (packed >> 5 & 63) * 255 / 63, (packed & 31) * 255 / 31]
        }
        let hasGradient = bytes[5] & 8 != 0
        self.init(
            name: name, by: source, colors: Dictionary(uniqueKeysWithValues: Role.inFile.enumerated().map { ($1.rawValue, color($0)) }),
            selection: selection,
            gradient: hasGradient ? Gradient(top: color(16), bottom: color(17)) : nil,
            raw: bytes.map { String(format: "%02x", $0) }.joined())
    }

    init(name: String, by: Source, colors: [String: RGB], selection: Selection, gradient: Gradient? = nil, raw: String? = nil) {
        self.name = name
        self.by = by
        self.colors = colors
        self.selection = selection
        self.gradient = gradient
        self.raw = raw
    }

    /// The theme file.
    var bytes: [UInt8]? {
        guard let raw else { return nil }
        let digits = Array(raw)
        return stride(from: 0, to: digits.count - 1, by: 2).compactMap { UInt8(String(digits[$0...$0 + 1]), radix: 16) }
    }
}
