import SwiftUI

/// Inter, the typeface of Podium's screens. It comes with the app.
enum Face {
    static func font(_ size: CGFloat, isBold: Bool = false) -> NSFont {
        NSFont(name: isBold ? "Inter-SemiBold" : "Inter-Regular", size: size)
            ?? .systemFont(ofSize: size, weight: isBold ? .semibold : .regular)
    }
}

extension Font {
    static func inter(_ size: CGFloat, isBold: Bool = false) -> Font { Font(Face.font(size, isBold: isBold)) }
}

/// A line of one point, as Podium draws it between its parts.
struct Line: View {
    var theme: Theme
    var isVertical = false
    var body: some View { Rectangle().fill(theme[.line]).frame(width: isVertical ? 1 : nil, height: isVertical ? nil : 1) }
}

/// The main button of a panel looks like Podium's selected row. All others are outlined.
struct EchoButton: ButtonStyle {
    var theme: Theme
    var isMain = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.inter(13.5, isBold: isMain))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .foregroundStyle(theme[isMain ? theme.pickedText : .text])
            .background {
                if isMain {
                    SelectionBar(theme: theme)
                } else {
                    Rectangle()
                        .fill(theme[.line].opacity(isHovered && isEnabled ? 0.55 : 0))
                        .overlay(Rectangle().strokeBorder(theme[.line]))
                }
            }
            .opacity(!isEnabled ? 0.38 : configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

struct SelectionBar: View {
    var theme: Theme
    var body: some View {
        switch theme.selection {
        case .outlined: Rectangle().fill(theme[.background]).overlay(Rectangle().strokeBorder(theme[.barTop]))
        case .flat: Rectangle().fill(theme[.bar])
        case .glossy:
            LinearGradient(colors: [theme[.barTop], theme[.bar]], startPoint: .top, endPoint: .bottom)
                .overlay(alignment: .top) { Rectangle().fill(theme[.barShine]).frame(height: 1) }
        }
    }
}

/// A button that is only a sign, such as "×" or "‹".
struct SignButton: View {
    var sign: String
    var name: String
    var size: CGFloat
    var width: CGFloat = 22
    var action: () -> Void

    var body: some View {
        Button(action: action) { Text(sign).font(.inter(size)).frame(width: width, height: 26).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
            .help(name)
    }
}

struct EntryField: View {
    var theme: Theme
    var name: String
    @Binding var text: String
    var hint = ""
    @FocusState private var hasKeyboard: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(hint).foregroundStyle(theme[.third]))
            .textFieldStyle(.plain)
            .focused($hasKeyboard)
            .font(.inter(14))
            .foregroundStyle(theme[.text])
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(theme[.header], ignoresSafeAreaEdges: [])
            .overlay(Rectangle().strokeBorder(theme[hasKeyboard ? .text : .line]))
            .accessibilityLabel(name)
    }
}

/// How far something is, or how full.
struct Meter: View {
    var theme: Theme
    var part: Double
    var name = "Progress"
    var height: CGFloat = 4

    var body: some View {
        let part = max(0, min(1, part))
        GeometryReader { area in
            ZStack(alignment: .leading) {
                Rectangle().fill(theme[.line])
                Rectangle().fill(theme[.text]).frame(width: area.size.width * part)
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue("\(Int(part * 100)) percent")
    }
}
