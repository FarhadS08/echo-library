import EchoLibraryCore
import SwiftUI

struct MainWindow: View {
    @Bindable var store: Store

    var body: some View {
        let theme = store.theme
        VStack(spacing: 0) {
            HeaderBar(store: store)
            HStack(spacing: 0) {
                if store.phase == .ready {
                    Sidebar(store: store).frame(width: 262)
                    Line(theme: theme, isVertical: true)
                }
                page.frame(maxWidth: .infinity, maxHeight: .infinity)
                if store.isEditing, !store.editable.isEmpty {
                    Line(theme: theme, isVertical: true)
                    Editor(store: store).frame(width: 292)
                }
            }
            if let song = store.player.song { NowPlaying(song: song, player: store.player, theme: theme) }
        }
        .background(theme[.background], ignoresSafeAreaEdges: [])
        .foregroundStyle(theme[.text])
        .font(.inter(14.5))
        .tint(theme[.text])
        .overlay { if let panel = store.panel { PanelFrame(store: store, panel: panel) } }
        .overlay(alignment: .bottom) {
            if let notice = store.notice {
                NoticeView(store: store, notice: notice)
                    .padding(.bottom, store.player.song == nil ? 52 : 142)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.notice)
        .ignoresSafeArea()
        .frame(minWidth: 1080, minHeight: 600)
        .onAppear { store.wear(theme) }
        .onOpenURL { store.open(themeFile: $0) }
        .background { FolderChooser(store: store) }
        .background { WindowReader(store: store) }
    }

    @ViewBuilder private var page: some View {
        switch store.phase {
        case .welcome: WelcomePage(store: store)
        case .opening:
            OpeningPage(theme: store.theme, progress: store.progress, cancel: store.isReadingCard ? { store.leaveCard() } : nil)
        case .closed(let reason): ClosedPage(store: store, reason: reason)
        case .ready: if store.place == .echo, store.search.isEmpty { EchoPage(store: store) } else { SongsPage(store: store) }
        }
    }
}

/// The Mac's window for choosing the music folder.
///
/// It is a view of its own with nothing inside, because its message and the name of its button would otherwise also appear in every other
/// file window of the app: for a cover, a theme or a file for the Echo.
/// Tells the store which window shows it.
private struct WindowReader: NSViewRepresentable {
    let store: Store

    func makeNSView(context: Context) -> NSView { Reader(store) }
    func updateNSView(_ view: NSView, context: Context) {}

    final class Reader: NSView {
        private let store: Store

        init(_ store: Store) {
            self.store = store
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("made in code only") }

        override func viewDidMoveToWindow() { if let window { store.window = window } }
    }
}

private struct FolderChooser: View {
    @Bindable var store: Store
    var body: some View {
        Color.clear
            .fileImporter(isPresented: $store.isChoosingFolder, allowedContentTypes: [.folder]) {
                if case .success(let folder) = $0 { store.choose(folder) }
            }
            .fileDialogMessage("Choose the folder that holds your music.")
            .fileDialogConfirmationLabel("Use This Folder")
    }
}

extension Store {
    /// Return belongs to the main button of whatever is in front. While a panel is open, that is the panel's button, not one behind it.
    func returnKey(if isMain: Bool = true) -> KeyboardShortcut? { isMain && panel == nil ? .defaultAction : nil }
}

// MARK: before there is a library

struct WelcomePage: View {
    var store: Store
    var body: some View {
        VStack(spacing: 14) {
            Text("Choose your music folder").font(.inter(20, isBold: true))
            Text(
                "Echo Library shows your music, lets you tidy it up, and keeps the Echo's card the same as this folder. Songs can be in folders inside it, sorted however you like."
            )
            Text("Nothing in it is moved or renamed until you do it yourself. The app keeps its own notes there in one hidden folder.")
                .foregroundStyle(store.theme[.second])
            Button("Choose folder…") { store.isChoosingFolder = true }
                .buttonStyle(EchoButton(theme: store.theme, isMain: true))
                .keyboardShortcut(store.returnKey()).padding(.top, 6)
            ListenFromCard(store: store).padding(.top, 18)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 440)
    }
}

/// Listening needs no music folder. So the pages without one offer it, as soon as the card is connected.
struct ListenFromCard: View {
    var store: Store
    var isMain = false
    var body: some View {
        if store.pluggedCard != nil {
            VStack(spacing: 8) {
                Button("Listen from the card") { store.listenToCard() }
                    .buttonStyle(EchoButton(theme: store.theme, isMain: isMain))
                    .keyboardShortcut(store.returnKey(if: isMain))
                Text("Plays the songs that are on the Echo's card. Only its favorites can be changed.")
            }
            .foregroundStyle(store.theme[.second])
        } else {
            Text("Only want to listen? Connect the Echo and choose Drive on its screen.").foregroundStyle(store.theme[.second])
        }
    }
}

struct OpeningPage: View {
    var theme: Theme
    var progress: WorkProgress?
    /// Reading a card over the cable can take a minute the first time, so it can be given up.
    var cancel: (() -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(progress?.text ?? (cancel == nil ? "Opening your library" : "Reading the card")).lineLimit(1).truncationMode(.middle)
            Meter(theme: theme, part: progress?.part ?? 0)
            if let cancel {
                Button("Cancel", action: cancel)
                    .buttonStyle(EchoButton(theme: theme))
                    .keyboardShortcut(.cancelAction)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, 4)
            }
        }
        .frame(width: 320)
    }
}

/// The folder can't be used right now.
struct ClosedPage: View {
    var store: Store
    var reason: String
    var body: some View {
        VStack(spacing: 14) {
            Text(reason)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: 440)
            HStack(spacing: 8) {
                Button("Choose another folder…") { store.isChoosingFolder = true }
                    .buttonStyle(EchoButton(theme: store.theme))
                Button("Try again") { store.openLastFolder() }
                    .buttonStyle(EchoButton(theme: store.theme, isMain: store.pluggedCard == nil))
                    .keyboardShortcut(store.returnKey(if: store.pluggedCard == nil))
            }
            ListenFromCard(store: store, isMain: true)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440)
                .padding(.top, 18)
        }
    }
}

struct NoticeView: View {
    var store: Store
    var notice: Notice
    var body: some View {
        let theme = store.theme
        HStack(spacing: 16) {
            Text(notice.text).lineLimit(1)
            if notice.offersUndo, store.content.canUndo, store.panel == nil {
                Button("Undo") { store.undo() }.buttonStyle(.plain).font(.inter(14.5, isBold: true))
            }
        }
        .foregroundStyle(theme[.headerText])
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(theme[.header], ignoresSafeAreaEdges: [])
        .overlay(Rectangle().strokeBorder(theme[.line]))
    }
}

// MARK: the bar at the top

struct HeaderBar: View {
    @Bindable var store: Store
    @FocusState private var isSearching: Bool

    var body: some View {
        let theme = store.theme
        ZStack {
            WindowHandle()
            Text(store.phase == .ready ? store.title : "Echo Library")
                .font(.inter(15.5, isBold: true))
                .foregroundStyle(theme[.headerText])
                .lineLimit(1)
                .padding(.horizontal, 330)
                .accessibilityAddTraits(.isHeader).allowsHitTesting(false)
            if store.phase == .ready {
                HStack(spacing: 10) {
                    Color.clear.frame(width: 78, height: 1)  // room for the window's own buttons
                    if !store.trail.isEmpty || !store.search.isEmpty { backButton }
                    Spacer()
                    if store.isBusy { ProgressView().controlSize(.small).tint(theme[.headerText]) }
                    if store.canShowFlow, store.place != .coverFlow || !store.search.isEmpty { flowButton }
                    searchField
                }
                .padding(.trailing, 12)
            }
        }
        .frame(height: 32)
        .background(theme.headerFade, ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) { Line(theme: theme) }
        .onChange(of: store.searchRequests) { isSearching = true }
    }

    private var backButton: some View {
        Button {
            store.goBack()
        } label: {
            Text("‹")
                .font(.inter(22, isBold: true))
                .padding(.bottom, 3)
                .frame(width: 30, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(store.theme[.headerText])
        .accessibilityLabel("Back")
        .help("Back")
    }

    private var flowButton: some View {
        Button {
            store.showsCovers.toggle()
        } label: {
            CoverFlowSign()
                .fill(store.theme[.headerText])
                .frame(width: 40, height: 20)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(store.showsCovers ? store.theme[.line] : .clear, ignoresSafeAreaEdges: [])
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cover Flow for this list")
        .accessibilityAddTraits(store.showsCovers ? .isSelected : [])
        .help("Cover Flow for this list")
    }

    private var searchField: some View {
        let theme = store.theme
        return HStack(spacing: 6) {
            TextField("", text: $store.search, prompt: Text("Search").foregroundStyle(theme[.second]))
                .textFieldStyle(.plain)
                .font(.inter(13))
                .foregroundStyle(theme[.headerText])
                .focused($isSearching)
                .accessibilityLabel("Search")
                .onExitCommand {
                    store.search = ""
                    isSearching = false
                }
            if !store.search.isEmpty {
                SignButton(sign: "×", name: "Clear search", size: 17, width: 16) { store.search = "" }
                    .foregroundStyle(theme[.second])
            }
        }
        .padding(.horizontal, 9)
        .frame(width: 210, height: 23)
        .background(theme[.background], ignoresSafeAreaEdges: [])
        .overlay(Rectangle().strokeBorder(theme[isSearching ? .headerText : .line]))
    }
}

/// The empty part of the bar moves the window, as a title bar does.
private struct WindowHandle: NSViewRepresentable {
    final class HandleView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseUp(with event: NSEvent) { if event.clickCount == 2 { window?.performZoom(nil) } }
    }
    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ view: HandleView, context: Context) {}
}

// MARK: the list on the left

struct Sidebar: View {
    @Bindable var store: Store

    var body: some View {
        let theme = store.theme
        VStack(spacing: 0) {
            ListView(
                id: "sidebar", name: "Library", rows: store.sidebar,
                columns: [ListColumn(id: "name", weight: 1), ListColumn(id: "count", width: 60, isRight: true, role: .second)],
                theme: theme,
                picked: Binding(get: { [store.sidebarPlace.id] }, set: { if let id = $0.first { go(to: id) } }), allowsSeveral: false,
                keepsSelection: true,
                actions: ListActions(
                    click: go, open: { if case .folder(let path) = Place(sidebarID: $0) { fold(path) } },
                    fold: { if case .folder(let path) = Place(sidebarID: $0) { fold(path) } }, side: side,
                    space: { store.player.toggle() }, accepts: { accepts($0) }, drop: drop))
            Line(theme: theme)
            VStack(spacing: 8) {
                themeButton
                if store.isOnCard {
                    cardButtons
                } else {
                    Button {
                        store.planCard()
                    } label: {
                        Text(buttonText).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(EchoButton(theme: theme, isMain: store.card != nil && store.waiting != 0))
                    .disabled(store.card == nil || store.isBusy)
                }
                Text(note)
                    .font(.inter(12))
                    .foregroundStyle(theme[.second])
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
        }
        .background(theme[.background], ignoresSafeAreaEdges: [])
    }

    /// While the window shows the card: the way back, and the safe way to unplug.
    @ViewBuilder private var cardButtons: some View {
        Button {
            store.backToMusicFolder()
        } label: {
            Text(store.lastFolder == nil ? "Choose music folder…" : "Back to music folder").frame(maxWidth: .infinity)
        }
        .buttonStyle(EchoButton(theme: store.theme))
        Button {
            store.eject()
        } label: {
            Text("Eject").frame(maxWidth: .infinity)
        }
        .buttonStyle(EchoButton(theme: store.theme, isMain: true))
        .disabled(store.isBusy)
    }

    private var themeButton: some View {
        Button {
            store.panel = .themes(isSending: false)
        } label: {
            HStack {
                Text("Theme")
                Spacer()
                Text(store.theme.name).foregroundStyle(store.theme[.second]).lineLimit(1)
                Text("›").font(.inter(16, isBold: true)).foregroundStyle(store.theme[.chevron])
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.inter(13.5))
        .accessibilityLabel("Theme, \(store.theme.name)")
    }

    private func go(to id: String) {
        guard let new = Place(sidebarID: id), new != store.place || !store.search.isEmpty || !store.trail.isEmpty else { return }
        store.jump(to: new)
    }

    private func fold(_ path: String) { store.unfolded.formSymmetricDifference([path]) }

    private func side(_ direction: Int) {
        let place = store.sidebarPlace
        if case .folder(let path) = place, let isUnfolded = store.sidebar.first(where: { $0.id == place.id })?.isUnfolded,
            isUnfolded != (direction > 0)
        {
            fold(path)
        } else if store.showsFlow {
            store.flip(by: direction)
        }
    }

    /// Songs can be dropped on these rows. On the card nothing can be moved.
    private func accepts(_ id: String) -> Bool {
        switch Place(sidebarID: id) {
        case .favorites, .folder: !store.isOnCard
        default: false
        }
    }

    private func drop(_ songs: [String], _ id: String) {
        switch Place(sidebarID: id) {
        case .favorites:
            let new = songs.filter { !store.starred.contains($0) }
            if !new.isEmpty { store.star(new) }
        case .folder(let path): store.move(songs, to: path)
        default: break
        }
    }

    private var buttonText: String { store.waiting.map { $0 > 0 ? "Update card: \($0.formatted())" : "Update card" } ?? "Update card" }

    private var note: String {
        if let card = store.listeningCard { return "Playing from the card “\(card.path.fileName)”. Only its favorites can be changed." }
        guard let card = store.card else {
            return store.waiting.map { $0 > 0 ? "\(counted($0, "change")) waiting for the card" : "Card not connected" }
                ?? "Card not connected"
        }
        let state = store.waiting.map { $0 == 0 ? "Card is up to date" : "Card has the older version" } ?? "Card connected"
        return "\(state), \(fileSize(card.free)) free"
    }
}
