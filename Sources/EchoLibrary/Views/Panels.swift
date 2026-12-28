import EchoLibraryCore
import SwiftUI

/// The frame of everything that opens above the window: Podium's title bar, square corners, one line around it.
struct PanelFrame: View {
    @Bindable var store: Store
    var panel: Panel

    var body: some View {
        let theme = store.theme
        ZStack {
            Color.black.opacity(0.5).contentShape(Rectangle()).onTapGesture { if !store.isCardBusy { store.panel = nil } }
            VStack(spacing: 0) {
                Text(title)
                    .font(.inter(15.5, isBold: true))
                    .foregroundStyle(theme[.headerText])
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(theme.headerFade, ignoresSafeAreaEdges: [])
                    .overlay(alignment: .bottom) { Line(theme: theme) }.accessibilityAddTraits(.isHeader)
                content
            }
            .buttonStyle(EchoButton(theme: theme))
            .frame(width: width)
            .background(theme[.background], ignoresSafeAreaEdges: [])
            .overlay(Rectangle().strokeBorder(theme[.line]))
            .padding(24)
            .accessibilityAddTraits(.isModal)
        }
    }

    @ViewBuilder private var content: some View {
        let main = EchoButton(theme: store.theme, isMain: true)
        switch panel {
        case .move(let ids, let isPuttingBack): MovePanel(store: store, ids: ids, isPuttingBack: isPuttingBack)
        case .themes(let isSending): ThemePanel(store: store, isSending: isSending)
        case .card: CardPanel(store: store)
        case .problem(let text):
            PanelText(text)
            PanelButtons { Button("OK") { store.panel = nil }.keyboardShortcut(.defaultAction).buttonStyle(main) }
        case .confirmRemoval(let ids):
            PanelText("They go to Removed, and you can put them back at any time. The card changes with the next update.")
            PanelButtons {
                Button("Cancel") { store.panel = nil }
                Button("Delete \(counted(ids.count, "song"))") { store.remove(ids, isConfirmed: true) }
                    .buttonStyle(main)
                    .disabled(store.isBusy)
            }
        case .confirmTrash(let ids):
            PanelText("After that, \(ids.count == 1 ? "it" : "they") can only be put back from the Trash of your Mac, until you empty it.")
            PanelButtons {
                Button("Cancel") { store.panel = nil }
                Button("Move to the Trash") { store.moveToTrash(ids) }
                    .buttonStyle(main)
                    .disabled(store.isBusy)
            }
        case .confirmEchoRemoval(let kind, let name):
            PanelText("It is deleted from the Echo right away and can't be put back. Your music is not affected.")
            PanelButtons {
                Button("Cancel") { store.panel = nil }
                Button("Remove") { store.removeFromEcho(kind, name) }
                    .buttonStyle(main)
                    .disabled(store.isBusy)
            }
        }
    }

    private var title: String {
        switch panel {
        case .move(let ids, let isPuttingBack):
            isPuttingBack ? "Put back \(counted(ids.count, "song")) into" : "Move \(counted(ids.count, "song")) to"
        case .themes(let isSending): isSending ? "Send a theme to the Echo" : "Theme"
        case .card:
            if case .plan(let plan) = store.cardStep {
                "Update card “\(plan.name)”"
            } else {
                store.isComparing ? "Compare card" : "Update card"
            }
        case .problem: "Echo Library"
        case .confirmRemoval(let ids): "Delete \(counted(ids.count, "song"))?"
        case .confirmTrash(let ids): "Move \(counted(ids.count, "song")) to the Trash?"
        case .confirmEchoRemoval(_, let name): "Remove “\(name.nameAndEnding.name)” from the Echo?"
        }
    }

    private var width: CGFloat {
        switch panel {
        case .themes: 760
        case .card: 540
        default: 420
        }
    }
}

struct PanelText: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        ScrollView { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(18) }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct PanelButtons<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 8) {
            Spacer()
            content
        }
        .padding(12)
    }
}

extension View {
    /// The highlighted button of a panel. Return presses it, so it is never one that takes something away for good.
    fileprivate func mainButton(_ store: Store) -> some View {
        keyboardShortcut(.defaultAction).buttonStyle(EchoButton(theme: store.theme, isMain: true))
    }
}

// MARK: moving songs

struct MovePanel: View {
    @Bindable var store: Store
    var ids: [String]
    var isPuttingBack: Bool
    @State private var picked: Set<String> = []
    @State private var newFolder = ""

    var body: some View {
        let folders = store.folders
        ListView(
            id: "folders", name: "Folders", rows: folders.map { ListRow(id: $0, cells: [readable(folder: $0)]) },
            columns: [ListColumn(id: "folder", weight: 1)], theme: store.theme, picked: $picked,
            allowsSeveral: false, actions: ListActions(open: move)
        )
        .frame(height: 340)
        Line(theme: store.theme)
        EntryField(theme: store.theme, name: "New folder", text: $newFolder, hint: "Or a new folder, for example \(example(folders))")
            .padding([.horizontal, .top], 12)
            .onChange(of: newFolder) { store.panelProblem = nil }
            .onChange(of: picked) { store.panelProblem = nil }
        if let problem = store.panelProblem {
            Text(problem)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .top], 12)
        }
        PanelButtons {
            Button("Cancel") { store.panel = nil }
            Button(isPuttingBack ? "Put back" : "Move") { if let target { move(to: target) } }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(EchoButton(theme: store.theme, isMain: true))
                .disabled(target == nil || store.isBusy)
        }
    }

    private func example(_ folders: [String]) -> String {
        folders.first { $0.contains("/") }.map { String($0.prefix { $0 != "/" }) + "/New" } ?? "Rock"
    }

    private var target: String? {
        let new = newFolder.trimmingCharacters(in: .whitespaces)
        return new.isEmpty ? picked.first : new
    }

    private func move(to folder: String) { if isPuttingBack { store.putBack(ids, to: folder) } else { store.move(ids, to: folder) } }
}

// MARK: the card

struct CardPanel: View {
    @Bindable var store: Store
    @State private var removesOthers = false

    var body: some View {
        switch store.cardStep {
        case .looking: progress("Comparing your library with the card")
        case .working: progress("Starting")
        case .plan(let plan): show(plan)
        case .failed(let reason):
            PanelText(reason)
            PanelButtons {
                Button("Close") { store.panel = nil }
                Button("Try again") { if store.isComparing { store.compareCard() } else { store.planCard() } }.mainButton(store)
            }
        case .upToDate(let plan):
            PanelText(
                "Nothing to do. \(store.songs.count == 1 ? "Your song is" : "All \(store.songs.count.formatted()) songs are") on the card."
                    + sampledText(plan.sampled))
            PanelButtons {
                Button("Compare every byte") { store.compareCard() }
                Button("Eject") { store.eject() }
                Button("Done") { store.panel = nil }.mainButton(store)
            }
        case .done(let result):
            PanelText(text(for: result))
            PanelButtons {
                if result.sampled > 0 { Button("Compare every byte") { store.compareCard() } }
                Button("Done") { store.panel = nil }
                Button("Eject") { store.eject() }.mainButton(store)
            }
        case .compared(let comparison):
            PanelText(text(for: comparison))
            PanelButtons {
                if comparison.different.isEmpty {
                    Button("Done") { store.panel = nil }.mainButton(store)
                } else {
                    Button("Close") { store.panel = nil }
                    Button("Repair the card") { store.planCard() }.mainButton(store)
                }
            }
        }
    }

    // MARK: while it works

    private func progress(_ first: String) -> some View {
        let theme = store.theme
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(store.progress?.text ?? first).lineLimit(1).truncationMode(.middle)
                Spacer()
                if store.progress?.part == nil { ProgressView().controlSize(.small) }
            }
            Meter(theme: theme, part: store.progress?.part ?? 0, height: 6)
            HStack {
                Text("Leave the card connected.")
                    .font(.inter(12.5))
                    .foregroundStyle(theme[.second])
                Spacer()
                Button("Stop") { store.stop() }
            }
        }
        .padding(18)
    }

    // MARK: before it starts

    @ViewBuilder private func show(_ plan: CardPlan) -> some View {
        let theme = store.theme
        HStack(alignment: .top, spacing: 22) {
            ForEach(sums(plan), id: \.name) { sum in
                VStack(alignment: .leading, spacing: 2) {
                    Text(sum.count.formatted()).font(.inter(20, isBold: true))
                    Text(sum.name).font(.inter(12.5)).foregroundStyle(theme[.second])
                }
                .fixedSize()
            }
            Spacer()
        }
        .padding(16)
        Line(theme: theme)
        ListView(
            id: "plan", name: "Changes", rows: rows(plan),
            columns: [ListColumn(id: "song", weight: 1), ListColumn(id: "change", width: 120, isRight: true, role: .second)], theme: theme,
            picked: .constant([]),
            allowsSeveral: false, rowHeight: 26, textSize: 13.5
        )
        .frame(height: 260)
        Line(theme: theme)
        if !plan.others.isEmpty {
            Toggle(isOn: $removesOthers) {
                Text(
                    "Also remove \(counted(plan.others.count, "file")) that \(plan.others.count == 1 ? "is" : "are") on the card but not in your library"
                )
            }
            .toggleStyle(.checkbox)
            .font(.inter(13))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.horizontal, .top], 14)
        }
        HStack(spacing: 8) {
            Text(plan.bytes > 0 ? "\(fileSize(plan.bytes)) to copy" : "")
                .font(.inter(12.5))
                .foregroundStyle(theme[.second])
            Spacer()
            Button("Cancel") { store.panel = nil }
            Button("Update card") {
                store.updateCard(plan, removeOthers: removesOthers)
                // The tick is for this update only. If it fails, the next plan may be for another card, and it asks again.
                removesOthers = false
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(EchoButton(theme: theme, isMain: true))
            .disabled(plan.count == 0 && !removesOthers)
        }
        .padding(12)
    }

    private var starred: Int { store.starred.count }

    private func sums(_ plan: CardPlan) -> [(name: String, count: Int)] {
        let songs = [
            ("new", plan.copy.count - plan.again.count), ("changed", plan.patch.count + plan.again.count), ("moved", plan.move.count),
            ("deleted", plan.remove.count), ("replaced", plan.replace.count), ("only on the card", plan.others.count),
        ].filter { $0.1 > 0 }
        if !songs.isEmpty { return songs }
        if plan.favorites { return [(starred == 1 ? "favorite" : "favorites", starred)] }
        return [(plan.lists == 1 ? "playlist" : "playlists", plan.lists)]
    }

    private func rows(_ plan: CardPlan) -> [ListRow] {
        func song(_ id: String, _ mark: String, _ change: String) -> ListRow {
            ListRow(id: mark + id, cells: [store.songsByID[id].map { "\($0.artist) - \($0.title)" } ?? id, change])
        }
        func file(_ path: String, _ mark: String, _ change: String, isQuiet: Bool = false) -> ListRow {
            ListRow(id: mark + path, cells: [path.fileName.nameAndEnding.name, change], isQuiet: isQuiet)
        }
        var rows = plan.copy.map { song($0, "copy ", plan.again.contains($0) ? "changed" : "new") }
        rows += plan.patch.map { song($0, "patch ", "changed") }
        rows += plan.move.map {
            song($0.id, "move ", store.songsByID[$0.id].map { Names.onCard($0.folder) } == $0.from.parentFolder ? "renamed" : "moved")
        }
        rows +=
            plan.remove.map { file($0, "remove ", "deleted") } + plan.replace.map { file($0, "replace ", "replaced") }
            + plan.others.map { file($0, "other ", removesOthers ? "will be removed" : "stays", isQuiet: !removesOthers) }
        if plan.favorites { rows.append(ListRow(id: "favorites", cells: ["List of favorites", "changed"])) }
        if plan.lists > 0 {
            rows.append(ListRow(id: "lists", cells: ["\(counted(plan.lists, "playlist")) of your own, with songs that moved", "changed"]))
        }
        return rows
    }

    // MARK: afterwards

    /// The first time the app sees a card, reading all of it would take very long.
    private func sampledText(_ count: Int) -> String {
        if count == 0 { return "" }
        let (songs, them) = count == 1 ? ("One song was", "it") : ("\(count.formatted()) songs were", "them")
        return
            "\n\n\(songs) already on the card before this app saw it. To save time I only compared parts of \(them). “Compare every byte” checks everything."
    }

    private func text(for result: CardResult) -> String {
        var parts = [
            "The card is ready: \(counted(result.songs, "song")).\(result.checked > 0 ? " Everything that changed was read back from the card and compared." : "")\(sampledText(result.sampled))"
        ]
        if !result.others.isEmpty {
            parts.append(
                "\(counted(result.others.count, "file")) that \(result.others.count == 1 ? "is" : "are") not in your library stayed on the card."
            )
        }
        if !result.isDiskChecked { parts.append("macOS could not check the card itself, because another program is using it.") }
        parts.append("Press Eject before you unplug it. Then choose Settings, Rescan Library on the Echo, so that it finds the changes.")
        return parts.joined(separator: "\n\n")
    }

    private func text(for comparison: CardComparison) -> String {
        let wrong = comparison.different
        if wrong.isEmpty { return "Every byte of \(counted(comparison.compared, "song")) on the card matches your library." }
        let names = wrong.prefix(12).joined(separator: "\n") + (wrong.count > 12 ? "\nand \(wrong.count - 12) more" : "")
        return
            "\(counted(wrong.count, "song")) on the card \(wrong.count == 1 ? "is" : "are") different or missing. The next update puts \(wrong.count == 1 ? "it" : "them") right.\n\n\(names)"
    }
}

extension WorkProgress {
    /// How much is done, from 0 to 1. Nil when nobody knows how much there is.
    var part: Double? { total > 0 ? Double(done) / Double(total) : nil }
}
