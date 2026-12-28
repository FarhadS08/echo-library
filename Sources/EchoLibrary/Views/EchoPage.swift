import EchoLibraryCore
import SwiftUI
import UniformTypeIdentifiers

/// The connected card, and what is on the Echo's own drive.
struct EchoPage: View {
    @Bindable var store: Store
    @State private var adding: EchoDrive.Kind?

    var body: some View {
        let theme = store.theme
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if store.card == nil, store.echo == nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("The Echo is not connected").font(.inter(18, isBold: true))
                        hint(
                            "Connect it with the cable and choose Drive on its screen. Then you can update the music here, and add or remove themes, start-up screens, equalizer curves and menus."
                        )
                    }
                } else {
                    connected
                }
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(EchoButton(theme: theme))
        .disabled(store.isBusy)
        .fileImporter(
            isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } }),
            allowedContentTypes: [adding.flatMap { UTType(filenameExtension: String($0.ending.dropFirst())) } ?? .data]
        ) { [adding] in
            if case .success(let file) = $0, let adding { store.addToEcho(adding, file) }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(store.theme[.second])
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var connected: some View {
        HStack {
            Text(store.echo != nil ? "The Echo is connected" : "The card is connected")
                .font(.inter(18, isBold: true))
            Spacer()
            Button("Eject") { store.eject() }
                .buttonStyle(EchoButton(theme: store.theme, isMain: true))
        }
        if let card = store.card {
            space("Music card", card.free, card.total) {
                Button("Compare every byte") { store.compareCard() }
                Button("Update card") { store.planCard() }
            }
        }
        if let echo = store.echo {
            space("The Echo's own drive", echo.free, echo.total) {}
            ForEach(EchoDrive.Kind.allCases, id: \.self) { files(of: $0, echo.files[$0] ?? []) }
        } else {
            hint(
                "Only the card is connected. To change themes and other files on the Echo itself, connect the Echo with the cable and choose Drive on its screen."
            )
        }
    }

    private func space(_ name: String, _ free: Int, _ total: Int, @ViewBuilder _ buttons: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(name).font(.inter(16, isBold: true))
            Meter(theme: store.theme, part: total > 0 ? 1 - Double(free) / Double(total) : 0, name: "Used space", height: 8)
            HStack(spacing: 8) {
                Text("\(fileSize(free)) free of \(fileSize(total))")
                    .font(.inter(13))
                    .foregroundStyle(store.theme[.second])
                Spacer()
                buttons()
            }
        }
    }

    private func files(of kind: EchoDrive.Kind, _ files: [EchoDrive.File]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(kind.title).font(.inter(16, isBold: true))
                Spacer()
                if kind == .themes { Button("Add from gallery…") { store.panel = .themes(isSending: true) } }
                Button("Add file…") { adding = kind }.accessibilityLabel("Add file to \(kind.title)")
            }
            hint(kind.explanation).font(.inter(13))
            VStack(spacing: 0) { ForEach(files) { row($0, kind) } }
        }
    }

    private func row(_ file: EchoDrive.File, _ kind: EchoDrive.Kind) -> some View {
        let name = file.name.nameAndEnding.name
        return HStack(spacing: 12) {
            if let bytes = file.theme, let theme = Theme(file: bytes, name: name) { LittleEcho(theme: theme, width: 84) }
            Text(name).lineLimit(1)
            Spacer()
            Text(fileSize(file.size)).font(.inter(12.5)).foregroundStyle(store.theme[.second])
            Button("Remove…") { store.panel = .confirmEchoRemoval(kind, file.name) }
                .accessibilityLabel("Remove \(name) from \(kind.title)")
        }
        .padding(.vertical, 6)
        .overlay(alignment: .top) { Line(theme: store.theme) }
    }
}

extension EchoDrive.Kind {
    fileprivate var title: String {
        switch self {
        case .themes: "Themes"
        case .startup: "Start-up screens"
        case .equalizer: "Equalizer"
        case .menus: "Menus"
        }
    }

    fileprivate var explanation: String {
        switch self {
        case .themes: "Choose one on the Echo under Settings, Appearance, Theme."
        case .startup: "When the Echo starts, one of these plays. With none, there is no start-up screen."
        case .equalizer: "Choose one on the Echo under Settings, Equalizer."
        case .menus:
            "Choose one on the Echo under Settings, Appearance, Menus. A menu file can also set defaults, such as volume and timings."
        }
    }
}
