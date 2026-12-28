import EchoLibraryCore
import SwiftUI
import UniformTypeIdentifiers

/// All themes as little Echo screens: for the window, or for sending to the Echo.
struct ThemePanel: View {
    @Bindable var store: Store
    var isSending: Bool
    @State private var isOpeningFile = false

    private var onEcho: [EchoDrive.File] { store.echo?.files[.themes] ?? [] }

    var body: some View {
        let theme = store.theme
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !isSending { group("Built into Podium", store.themes.filter { $0.by == .podium }) }
                if !store.ownThemes.isEmpty { group("Yours", store.ownThemes) }
                group("From Podium's theme gallery", store.themes.filter { $0.by == .gallery })
            }
            .padding(18)
        }
        .frame(height: 480)
        Line(theme: theme)
        HStack(spacing: 8) {
            Text(isSending ? "\(onEcho.count) of 16 on the Echo" : "")
                .font(.inter(12.5))
                .foregroundStyle(theme[.second])
            Spacer()
            // A theme file goes to the Echo with "Add file…" on the Echo page. Here it would only change the look of this window.
            if !isSending { Button("Open theme file…") { isOpeningFile = true } }
            Button("Done") { store.panel = nil }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(EchoButton(theme: theme, isMain: true))
        }
        .padding(12)
        .fileImporter(isPresented: $isOpeningFile, allowedContentTypes: [UTType(filenameExtension: "pth") ?? .data]) {
            if case .success(let file) = $0 { store.open(themeFile: file) }
        }
    }

    private func group(_ name: String, _ themes: [Theme]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(name).font(.inter(14, isBold: true))
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(168), spacing: 16), count: 4), alignment: .leading, spacing: 14) {
                ForEach(themes) { button(for: $0) }
            }
        }
    }

    private func button(for theme: Theme) -> some View {
        let isOn = isSending ? onEcho.contains { $0.theme != nil && $0.theme == theme.bytes } : store.theme.id == theme.id
        return Button {
            if !isSending { store.wear(theme) } else if !isOn, !store.isBusy { store.send(theme) }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                LittleEcho(theme: theme)
                    .overlay(Rectangle().strokeBorder(store.theme[isOn ? .text : .line], lineWidth: isOn ? 2 : 1))
                Text(theme.name + (isOn ? isSending ? ", on the Echo" : " ✓" : ""))
                    .font(.inter(12, isBold: isOn))
                    .foregroundStyle(store.theme[isOn ? .text : .second])
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A tiny Echo screen in the colors of a theme. All measures are those of the real screen, 480 points wide.
struct LittleEcho: View {
    var theme: Theme
    var width: CGFloat = 168
    private let screen = CGSize(width: 480, height: 222), middle: CGFloat = 268

    var body: some View {
        Canvas { canvas, size in
            canvas.scaleBy(x: size.width / screen.width, y: size.width / screen.width)
            canvas.fill(Path(CGRect(origin: .zero, size: screen)), with: .color(theme[.background]))
            drawHeader(canvas)
            drawMenu(canvas)
            drawPlayer(canvas)
        }
        .frame(width: width, height: width * screen.height / screen.width)
    }

    private func fade(_ from: Color, _ to: Color, _ top: CGFloat, _ bottom: CGFloat) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: [from, to]), startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: bottom))
    }

    private func write(
        _ canvas: GraphicsContext, _ text: String, _ x: CGFloat, _ y: CGFloat, _ role: Role, isBold: Bool = false,
        anchor: UnitPoint = .leading
    ) {
        canvas.draw(Text(text).font(.inter(21, isBold: isBold)).foregroundStyle(theme[role]), at: CGPoint(x: x, y: y), anchor: anchor)
    }

    private func drawHeader(_ canvas: GraphicsContext) {
        canvas.fill(Path(CGRect(x: 0, y: 0, width: middle, height: 29)), with: fade(theme[.headerTop], theme[.header], 0, 29))
        canvas.fill(Path(CGRect(x: 0, y: 29, width: middle, height: 1.5)), with: .color(theme[.line]))
        write(canvas, "Music", middle / 2, 15, .headerText, isBold: true, anchor: .center)
    }

    private func drawMenu(_ canvas: GraphicsContext) {
        let bar = CGRect(x: 0, y: 31, width: middle, height: 32)
        switch theme.selection {
        case .outlined: canvas.stroke(Path(bar.insetBy(dx: 5, dy: 2)), with: .color(theme[.barTop]), lineWidth: 3)
        case .flat: canvas.fill(Path(bar), with: .color(theme[.bar]))
        case .glossy:
            canvas.fill(Path(bar), with: fade(theme[.barTop], theme[.bar], bar.minY, bar.maxY))
            canvas.fill(Path(CGRect(x: 0, y: bar.minY, width: bar.width, height: 2)), with: .color(theme[.barShine]))
        }
        for (i, name) in ["Cover Flow", "Artists", "Albums", "Songs", "Folders", "Genres"].enumerated() {
            let y = bar.midY + CGFloat(i) * bar.height
            write(canvas, name, 12, y, i == 0 ? theme.pickedText : .text)
            write(canvas, "›", middle - 12, y, i == 0 ? theme.pickedText : .chevron, isBold: true, anchor: .trailing)
        }
    }

    private func drawPlayer(_ canvas: GraphicsContext) {
        let area = CGRect(x: middle, y: 0, width: screen.width - middle, height: screen.height)
        let top = theme.gradient.map { Color(nsColor: Theme.color($0.top)) } ?? theme[.background]
        let bottom = theme.gradient.map { Color(nsColor: Theme.color($0.bottom)) } ?? theme[.background]
        canvas.fill(Path(area), with: fade(top, bottom, 0, area.height))
        canvas.fill(Path(CGRect(x: middle, y: 0, width: 1.5, height: area.height)), with: .color(theme[.line]))
        write(canvas, "Title", middle + 16, 60, .text, isBold: true)
        write(canvas, "Artist", middle + 16, 94, .second)
        write(canvas, "Album", middle + 16, 128, .third)
        canvas.fill(
            Path(CGRect(x: middle, y: 216, width: area.width, height: 6)), with: .color(theme[theme.gradient == nil ? .line : .scrollMark]))
        canvas.fill(Path(CGRect(x: middle, y: 216, width: 80, height: 6)), with: .color(theme[.text]))
    }
}
