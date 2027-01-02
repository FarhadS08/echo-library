import AppKit
import EchoLibraryCore
import Observation
import SwiftUI

/// Everything the window shows, and everything a person can do in it.
///
/// The music itself belongs to the `Engine`. After every change the engine hands out the whole library again, and the lists are built from that.
@MainActor @Observable
final class Store {
    enum Phase: Equatable {
        /// No music folder has been chosen yet.
        case welcome
        case opening
        case ready
        /// The folder can't be used right now. The text says why.
        case closed(String)
    }

    // MARK: the library

    var phase = Phase.welcome
    var content = Engine.Snapshot()
    /// All songs, sorted by artist, album and track.
    var songs: [Song] = []
    /// All songs, sorted by their place in the folder.
    var songsByPath: [Song] = []
    var songsByID: [String: Song] = [:]
    var removed: [Song] = []
    var starred: Set<String> = []
    var progress: WorkProgress?
    var isBusy: Bool { runningTasks > 0 }
    var runningTasks = 0
    /// Work that the app does by itself. It doesn't get in the way of anything.
    @ObservationIgnored var backgroundTasks = 0
    /// The folder that is open, or the one that should be.
    var folder: String?
    @ObservationIgnored var engine: Engine?
    /// Chosen while another folder was still being opened. It is next.
    @ObservationIgnored var nextFolder: String?
    @ObservationIgnored var searchTexts: [String: String] = [:]

    /// The card that the window shows instead of a music folder. Its songs can be played, and nothing can be changed.
    var listeningCard: Card?
    var isOnCard: Bool { listeningCard != nil }
    var isReadingCard = false
    /// The Echo's card, when one is connected. The pages without a library offer to listen from it.
    var pluggedCard: Card?
    @ObservationIgnored var cardStop = StopSignal()
    /// A folder where the app remembers what is on a card, so that it is read quickly the next time.
    @ObservationIgnored let memory: String?
    @ObservationIgnored let trash: (@Sendable (String) throws -> Void)?

    var card: Card? { content.connections.card }
    var echo: EchoDrive? { content.connections.echo }
    var waiting: Int? { content.connections.waiting }

    // MARK: the window

    var place = Place.coverFlow
    /// The places that "back" goes through.
    var trail: [Step] = []
    var search = "" { didSet { if search != oldValue { startList() } } }
    var picked: Set<String> = []
    var sorting: (column: String, isUp: Bool)?
    /// Cover Flow above every list, not only in its own place.
    var showsCovers: Bool {
        didSet {
            settings.set(showsCovers, forKey: Setting.covers)
            startList()
        }
    }
    /// The album in the middle of Cover Flow.
    var flowPosition = 0 {
        didSet {
            guard flowPosition != oldValue else { return }
            picked = []
            buildRows()
        }
    }
    var unfolded: Set<String> {
        didSet {
            settings.set(Array(unfolded), forKey: Setting.unfolded)
            buildSidebar()
        }
    }
    var isEditing = false
    /// What was typed into the editor and not saved yet, by the songs it was typed for.
    @ObservationIgnored var drafts: [Set<String>: Editor.Draft] = [:]
    var isChoosingFolder = false
    var notice: Notice?
    /// Goes up when the search field should get the keyboard.
    var searchRequests = 0
    /// Goes up when details were saved. The editor then shows what the songs have now.
    var saves = 0
    /// Why the panel that is open couldn't do what was asked. The panel shows it and stays, so that the person can correct what they typed.
    var panelProblem: String?
    /// While a panel is open, no key may reach what is behind it. Afterwards the same list or text field has the keyboard again.
    var panel: Panel? {
        didSet {
            if panel != oldValue { panelProblem = nil }
            guard (oldValue == nil) != (panel == nil), let window else { return }
            if panel != nil {
                viewBehindPanel =
                    window.firstResponder as? ListTableView ?? (window.firstResponder as? NSTextView)?.delegate as? NSTextField
                window.makeFirstResponder(nil)
            } else if let view = viewBehindPanel {
                viewBehindPanel = nil
                DispatchQueue.main.async { if view.window != nil { window.makeFirstResponder(view) } }
            }
        }
    }
    @ObservationIgnored private weak var viewBehindPanel: NSView?
    /// The window that shows this library. The view tells it, so that nothing has to be guessed from the windows of the app:
    /// the Mac's windows for choosing a file are windows too, and they stay around after they were closed.
    @ObservationIgnored weak var window: NSWindow?

    var cardStep = CardStep.looking
    var isComparing = false
    /// The card panel can't be closed or replaced while something is happening on the card.
    var isCardBusy = false

    // MARK: lists, built in Store+Lists.swift

    var sidebar: [ListRow] = []
    var rows: [ListRow] = []
    var columns: [ListColumn] = []
    /// The songs behind `rows`, when they are songs.
    var shown: [Song] = []
    /// All songs of the current place, before Cover Flow picks one album.
    var placeSongs: [Song] = []
    var albums: [Album] = []

    // MARK: looks and sound

    var theme = Theme.plain
    let themes: [Theme]
    var ownThemes: [Theme] = []
    let player = Player()
    @ObservationIgnored private var keyboard: Keyboard?
    @ObservationIgnored let settings: UserDefaults
    /// The connected drives. Tests bring their own.
    @ObservationIgnored let volumes: Volumes

    enum Setting {
        static let library = "library", covers = "covers", unfolded = "unfolded", theme = "theme", ownThemes = "ownThemes"
    }

    /// - Parameters:
    ///   - memory: A folder for remembering what was read from a card.
    ///   - trash: Where songs go that are thrown away for good, instead of the Trash of the Mac.
    init(
        settings: UserDefaults = .standard, volumes: Volumes = .mac, themes: [Theme] = Theme.included, memory: String? = nil,
        trash: (@Sendable (String) throws -> Void)? = nil
    ) {
        self.settings = settings
        self.volumes = volumes
        self.themes = themes
        self.memory = memory
        self.trash = trash
        showsCovers = settings.bool(forKey: Setting.covers)
        unfolded = Set(settings.stringArray(forKey: Setting.unfolded) ?? [])
        ownThemes = settings.data(forKey: Setting.ownThemes).flatMap { try? JSONDecoder().decode([Theme].self, from: $0) } ?? []
        let id = settings.string(forKey: Setting.theme)
        theme = (themes + ownThemes).first { $0.id == id } ?? themes.first { $0.name == Theme.standard } ?? .plain
        player.onProblem = { [weak self] problem, isMissing in
            guard let self else { return }
            // A file is also missing in the second after the card was pulled out. Then the window leaves the card, which says enough.
            guard isMissing, let card = listeningCard else { return tell(problem) }
            let volumes = volumes
            Task {
                if await away({ volumes.isConnected(card.path) }) { self.tell(problem) } else { self.leaveIfUnplugged(card) }
            }
        }
        keyboard = Keyboard(onEscape: { [weak self] in self?.escape(in: $0) ?? false })
        watchDrives()
        lookForCard()
        openLastFolder()
    }

    /// Escape closes what is in front in the library's own window. In a window for choosing a file, the key belongs to that window.
    /// - Returns: False when there was nothing to close.
    private func escape(in place: NSWindow?) -> Bool {
        guard let window, place === window, window.attachedSheet == nil else { return false }
        if panel != nil {
            if !isCardBusy { panel = nil }
            return true
        }
        if !isEditing { return false }
        isEditing = false
        return true
    }

    // MARK: looks

    func wear(_ theme: Theme) {
        self.theme = theme
        settings.set(theme.id, forKey: Setting.theme)
        NSApp?.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
    }

    func open(themeFile: URL) {
        let isOpened = themeFile.startAccessingSecurityScopedResource()
        defer { if isOpened { themeFile.stopAccessingSecurityScopedResource() } }
        let name = themeFile.deletingPathExtension().lastPathComponent
        guard let bytes = try? Data(contentsOf: themeFile), let theme = Theme(file: [UInt8](bytes), name: name) else {
            report("This is not a Podium theme, or it is damaged.")
            return
        }
        ownThemes.removeAll { $0.name == theme.name }
        ownThemes.append(theme)
        settings.set(try? JSONEncoder().encode(ownThemes), forKey: Setting.ownThemes)
        wear(theme)
    }

    // MARK: moving around

    func go(to new: Place, remembering: Bool = true) {
        if remembering, new != place { trail = (trail + [Step(place: place, picked: picked, flowPosition: flowPosition)]).suffix(50) }
        place = new
        sorting = nil
        if case .folder(let path) = new { unfold(around: path) }
        if search.isEmpty { startList() } else { search = "" }
    }

    /// The sidebar starts a new way through the library. "Back" belongs to lists that were opened one after the other.
    func jump(to new: Place) {
        trail = []
        go(to: new, remembering: false)
    }

    func goBack() {
        if !search.isEmpty {
            search = ""
        } else if let last = trail.popLast() {
            let left = place
            go(to: last.place, remembering: false)
            if showsFlow { flowPosition = max(0, min(last.flowPosition, albums.count - 1)) }
            picked = last.picked.intersection(rows.map(\.id))
            switch left {
            case .artist(let id), .album(let id): if picked.isEmpty, rows.contains(where: { $0.id == id }) { picked = [id] }
            default: break
            }
        }
    }

    /// Opens a row: an artist, an album, or a song, which starts to play.
    func enter(_ id: String) {
        switch listKind {
        case .artists: go(to: .artist(id))
        case .albums: go(to: .album(id))
        case .songs: if let song = songsByID[id] ?? removed.first(where: { $0.id == id }) { player.play(song, in: shown) }
        case .files, .videos: break
        }
    }

    func flip(by steps: Int) {
        let isCalm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(isCalm ? nil : .easeOut(duration: 0.22)) { flowPosition = max(0, min(albums.count - 1, flowPosition + steps)) }
    }

    /// Something didn't work. While the card is being updated, its panel stays, and the message is a short one below it.
    func report(_ problem: String) { if isCardBusy { say(problem) } else { panel = .problem(problem) } }

    /// A song that can't be played is no reason to take away the panel somebody is working in.
    private func tell(_ problem: String) { if panel == nil { report(problem) } else { say(problem) } }

    func say(_ text: String, offersUndo: Bool = false) {
        let new = Notice(text: text, offersUndo: offersUndo)
        notice = new
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if self.notice?.id == new.id { self.notice = nil } }
    }
}
