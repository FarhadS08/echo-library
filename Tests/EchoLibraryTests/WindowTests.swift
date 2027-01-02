import AppKit
import SwiftUI
import Testing

@testable import EchoLibrary
@testable import EchoLibraryCore

/// Every page, panel and control of the real window.
@MainActor @Suite(.serialized) struct WindowTests {
    let folder = TemporaryFolder()
    let store: Store
    let screen: TestWindow
    var window: NSWindow { screen.window }

    init() async throws {
        let music = folder.path / "Music"
        for (i, name) in ["Bir", "İki", "Drei", "Fo'ur \"5\" <b>", "六", String(repeating: "Very long title ", count: 7)].enumerated() {
            makeSong(
                music / (i < 4 ? "Rock/Live" : "Şarkı") / "\(i).mp3", name, i < 3 ? "Çelik" : "Beta", album: "Album \(i / 2)",
                from: i.isMultiple(of: 2) ? "v2.3.mp3" : "untagged.mp3")
        }
        write(Fixture.bytes("sound.wav"), to: music / "sound.wav")
        write(Array(repeating: 60, count: 900), to: music / "not a song.mp3")
        for place in ["CARD/.echo", "ECHO/Themes", "ECHO/Startup"] { try FileSystem.makeFolder(folder.path / place) }
        write(try #require(themes().compactMap(\.bytes).first), to: folder.path / "ECHO/Themes/Test.pth")

        let settings = folder.makeSettings()
        settings.set(music, forKey: Store.Setting.library)
        let store = Store(settings: settings, volumes: .only([folder.path / "CARD", folder.path / "ECHO"]), themes: themes())
        store.player.isMuted = true
        self.store = store
        screen = TestWindow(store)
        try await wait("the library opens") { store.phase == .ready }
    }

    @Test func everyPageIsDrawn() async throws {
        for row in store.sidebar {
            store.jump(to: Place(sidebarID: row.id)!)
            #expect(try await !screen.isEmpty(screen.draw("page " + row.id.replacingOccurrences(of: "/", with: "-"))))
        }
        store.jump(to: .artist("Çelik"))
        try await screen.draw("artist")
        store.jump(to: .album(store.songs[0].albumID))
        try await screen.draw("album")
        store.jump(to: .songs)
        store.showsCovers = true
        try await screen.draw("songs with covers")
        store.showsCovers = false
        store.search = "zzz"
        try await screen.draw("nothing found")
        store.search = ""
    }

    /// Two videos were put into the folder: the window shows them, and the button makes songs from them.
    @Test func videosBecomeSongs() async throws {
        let music = folder.path / "Music"
        #expect(!store.sidebar.contains { $0.id == Place.videos.id }, "no page without videos")
        for name in ["First", "Second"] { write(Fixture.bytes("film.mp4"), to: music / "Talks/\(name).mp4") }
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await wait("the page appears") { store.sidebar.contains { $0.cells == ["Videos", "2"] } }

        try await screen.click("Videos", in: "Library")
        #expect(try await screen.rows(of: "Videos") == ["Talks/First.mp4", "Talks/Second.mp4"])
        try await screen.sees("2 videos. The Echo plays only sound. Make a song from it, and the video stays as it is.")
        #expect(try await !screen.isEmpty(screen.draw("videos")))
        #expect(try screen.canPress("Make 2 songs"))
        #expect(
            try await screen.contextMenu(of: "Talks/Second.mp4", in: "Videos").items.filter { !$0.isSeparatorItem }.map(\.title)
                == ["Make song", "Show in Finder"])
        try await screen.click("Talks/Second.mp4", in: "Videos")
        try await screen.press("Make song")
        try await wait("the song is there") { store.songs.contains { $0.title == "Second" } && !store.isBusy }
        #expect(store.notice?.text == "Made the song Second")
        #expect(store.place == .videos && store.rows.map(\.id) == ["Talks/First.mp4"], "one is left")

        try await screen.press("Make song")
        try await wait("the page closes") { store.place == .folder("Talks") && !store.isBusy }
        #expect(store.chosen.map(\.title) == ["First"] && store.shown.count == 2)
        #expect(!store.sidebar.contains { $0.id == Place.videos.id })
        #expect(names(music).filter { $0.hasPrefix("Talks/") }.count == 4, "the videos stay")
    }

    @Test func everyPanelIsDrawn() async throws {
        store.jump(to: .songs)
        let ids = store.shown.map(\.id)
        store.picked = Set(ids.prefix(1))
        store.isEditing = true
        try await screen.draw("editor")
        store.picked = Set(ids)
        try await screen.draw("editor for many")
        store.player.play(store.songs[0], in: store.songs)
        try await screen.draw("playing")
        store.player.stop()
        let panels: [(String, Panel)] = [
            ("move", .move(ids, isPuttingBack: false)), ("put back", .move(ids, isPuttingBack: true)),
            ("themes", .themes(isSending: false)), ("problem", .problem("Something is wrong.")),
            ("many", .confirmRemoval(ids)), ("trash", .confirmTrash(ids)),
        ]
        for (name, panel) in panels {
            store.panel = panel
            #expect(try await !screen.isEmpty(screen.draw("panel " + name)))
        }

        store.planCard()
        try await screen.draw("card looking")
        try await settled(store)
        try await screen.draw("card plan")
        if case .plan(let plan) = store.cardStep { store.updateCard(plan, removeOthers: false) }
        try await settled(store)
        try await screen.draw("card done")
        store.compareCard()
        try await settled(store)
        try await screen.draw("card compared")
        store.planCard()
        try await settled(store)
        try await screen.draw("card up to date")
        store.cardStep = .failed("The card was pulled out.")
        try await screen.draw("card failed")
        store.cardStep = .working
        store.progress = WorkProgress(done: 3, total: 9, text: "Copying songs")
        try await screen.draw("card working")
    }

    @Test func everyPhaseIsDrawn() async throws {
        store.phase = .welcome
        #expect(try await !screen.isEmpty(screen.draw("welcome")))
        store.phase = .opening
        store.progress = WorkProgress(done: 20, total: 100, text: "Reading your music")
        #expect(try await !screen.isEmpty(screen.draw("opening")))
        store.isReadingCard = true
        #expect(try await !screen.isEmpty(screen.draw("reading the card")))
        #expect(try screen.elements(.button).map(\.name) == ["Cancel"])
        store.isReadingCard = false
        store.phase = .closed("The music drive was disconnected.")
        #expect(try await !screen.isEmpty(screen.draw("closed")))
    }

    @Test func everyThemeCanBeWorn() async throws {
        let all = themes()
        for i in stride(from: 0, to: all.count, by: 9) {
            store.wear(all[i])
            #expect(try await !screen.isEmpty(screen.draw("theme \(i)")))
        }
    }

    /// In the smallest window everything is still there, side by side.
    @Test func smallestWindow() async throws {
        window.setContentSize(NSSize(width: 100, height: 100))  // the window doesn't get that small
        store.jump(to: .songs)
        store.picked = Set(store.shown.prefix(1).map(\.id))
        store.isEditing = true
        store.player.play(store.songs[0], in: store.songs)
        #expect(try await screen.draw("small").size == NSSize(width: 1080, height: 600))
        store.player.stop()

        _ = try screen.elements(.button)
        func frame(_ view: NSView?) throws -> NSRect {
            let view = try #require(view)
            return view.convert(view.bounds, to: nil)
        }
        func list(_ name: String) -> NSView? { screen.find(ListTableView.self) { $0.accessibilityLabel() == name }?.enclosingScrollView }
        let sidebar = try frame(list("Library"))
        let songs = try frame(list("Songs"))
        let field = try frame(screen.find(NSTextField.self) { $0.isEditable && $0.accessibilityLabel() == "Year" })
        #expect(sidebar.width == 262)
        #expect(songs.minX >= sidebar.maxX && songs.width > 400 && songs.height > 250)
        #expect(field.minX >= songs.maxX && field.maxX <= 1080 && field.width > 200)
    }

    // MARK: keys

    /// ⌘⌫, ⌘← and ⌘→ belong to the text while somebody is typing. In the first version ⌘⌫ deleted the song.
    @Test func keysActOnTheTextWhileTyping() {
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        text.string = "one two"
        text.setSelectedRange(NSRange(location: 4, length: 0))
        #expect(Keyboard.isHandled(screen.keyEvent(123, "\u{F702}"), by: text))
        #expect(text.selectedRange().location == 0)
        #expect(Keyboard.isHandled(screen.keyEvent(124, "\u{F703}"), by: text))
        #expect(text.selectedRange().location == 7)
        #expect(Keyboard.isHandled(screen.keyEvent(51, "\u{7F}"), by: text))
        #expect(text.string.isEmpty)
        #expect(!Keyboard.isHandled(screen.keyEvent(1, "s"), by: text), "⌘S is for the menus")
        #expect(!Keyboard.isHandled(screen.keyEvent(51, "\u{7F}", []), by: text), "⌫ alone is for the text itself")
    }

    /// Behind a panel nothing has the keyboard. When the panel closes, the text field has it again.
    @Test func panelTakesTheKeyboardAndGivesItBack() async throws {
        store.jump(to: .songs)
        store.picked = Set(store.shown.prefix(1).map(\.id))
        store.isEditing = true
        try await screen.draw("focus")
        let field = try #require(screen.find(NSTextField.self) { $0.isEditable && $0.stringValue == store.chosen[0].title })
        #expect(window.makeFirstResponder(field))
        #expect(field.currentEditor() != nil)
        store.panel = .problem("Something is wrong.")
        #expect(field.currentEditor() == nil)
        store.panel = nil
        try await wait("the field has the keyboard again") { field.currentEditor() != nil }
    }

    /// A click on the entry that is already highlighted goes back to the start of that list.
    @Test func highlightedEntryCanBeClickedAgain() async throws {
        store.jump(to: .artists)
        store.enter("Çelik")
        try await screen.draw("artist opened")
        let sidebar = try #require(screen.find(ListTableView.self) { $0.accessibilityLabel() == "Library" }?.controller)
        #expect(sidebar.pickedRows.map(\.id) == [Place.artists.id], "the way in stays highlighted")
        sidebar.list.actions.click?(Place.artists.id)
        #expect(store.place == .artists)
        #expect(store.trail.isEmpty)
    }

    // MARK: using the window

    private func isOnDisk(_ path: String) -> Bool { FileSystem.exists(folder.path / path) }

    private func expectTitle(_ title: String, _ location: SourceLocation = #_sourceLocation) async throws {
        var found: String?
        try? await wait("the title") {
            found = screen.find(NSTextField.self) { $0.accessibilityLabel() == "Title" }?.stringValue
            return found == title
        }
        #expect(found == title, sourceLocation: location)
    }

    /// What was typed for one song is still there when the person comes back to it, until it is saved or taken back.
    @Test func typedTextIsKept() async throws {
        func choose(_ song: Song?) async throws {
            store.picked = song.map { [$0.id] } ?? []
            try await screen.draw("typed")
        }
        store.jump(to: .songs)
        let one = try #require(store.songs.first { $0.title == "Bir" })
        let two = try #require(store.songs.first { $0.title == "Drei" })
        store.isEditing = true
        _ = try screen.elements(.button)
        for wayOut in [two, nil] {
            try await choose(one)
            try await screen.type("Bir (Live)", into: "Title")
            try await choose(wayOut)
            if wayOut != nil { try await expectTitle("Drei") }
            try await choose(one)
            try await expectTitle("Bir (Live)")
        }
        try await screen.press("Close")
        store.isEditing = true
        try await screen.draw("typed")
        try await expectTitle("Bir (Live)")

        try await screen.press("Reset")
        try await expectTitle("Bir")
        try await choose(two)
        try await choose(one)
        try await expectTitle("Bir")

        store.search = "bir"  // after the edit the song is no longer found with this word, and the editor closes
        try await choose(one)
        try await screen.type("Uno", into: "Title")
        try await screen.press("Save")
        #expect(store.shown.isEmpty)
        store.search = ""
        store.undo()
        try await settled(store)
        try await choose(one)
        try await expectTitle("Bir")  // saved text is not typed text
    }

    /// Typed text also stays when its song is moved from the editor, and when the window shows the card in between.
    @Test func typedTextSurvivesAMoveAndTheCard() async throws {
        func edit() async throws {
            store.jump(to: .songs)
            store.picked = [try #require(store.songs.first { $0.title == "Bir" }).id]
            store.isEditing = true
            try await screen.draw("typed and moved")
        }
        try await edit()
        try await screen.type("Bir (Live)", into: "Title")
        try await screen.press("Move to…")
        try await screen.select(["Şarkı"], in: "Folders")
        try await screen.press("Move")
        #expect(store.songs.first { $0.title == "Bir" }?.folder == "Şarkı" && store.isEditing)
        try await expectTitle("Bir (Live)")

        makeSong(folder.path / "CARD/song.mp3", "On the card", "Alpha")
        try await wait("the card is noticed") { store.pluggedCard != nil }
        try await screen.menu(.listen)
        try await wait("the card is read") { store.isOnCard && store.phase == .ready }
        #expect(!store.isEditing && store.songs.map(\.title) == ["On the card"])
        try await screen.menu(.listen)
        try await wait("the music folder is back") { !store.isOnCard && store.phase == .ready && !store.songs.isEmpty }
        try await edit()
        try await expectTitle("Bir (Live)")
    }

    /// VoiceOver finds the covers and can turn them, and it can tell the lists and buttons apart.
    @Test func voiceOver() async throws {
        try await screen.draw("covers")
        let names = store.albums.map { "\($0.name), \($0.artist)" }
        #expect(names.count > 2)
        for name in names.prefix(3) { #expect(try screen.elements(.button).contains { $0.name == name }, "\(name)") }
        try await screen.press(names[1])
        #expect(store.flowPosition == 1)
        #expect(Set(try screen.elements(.table, .outline, .list).map(\.name)).isSuperset(of: ["Library", "Cover Flow"]))
        try await screen.press(names[1])
        #expect(store.player.song?.albumID == store.albums[1].id, "the cover in the middle plays")
        store.player.stop()

        store.jump(to: .echo)
        try await screen.draw("echo names")
        let buttons = try screen.elements(.button).map(\.name).filter { $0.contains("file") || $0.hasPrefix("Remove") }
        #expect(buttons.count == 5)
        #expect(Set(buttons).count == buttons.count, "\(buttons)")
    }

    @Test func removingFromTheEchoAsksFirst() async throws {
        // A start-up screen may have the same name as a theme. The buttons still say which one they remove.
        write([1, 2, 3], to: folder.path / "ECHO/Startup/Test.pst")
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil)
        try await wait("the start-up screen is seen") { store.echo?.files[.startup]?.isEmpty == false }
        store.jump(to: .echo)
        try await screen.draw("echo with two files")
        #expect(try screen.buttons().filter { $0.hasPrefix("Remove") } == ["Remove Test from Themes", "Remove Test from Start-up screens"])
        try await screen.press("Remove Test from Themes")
        #expect(isOnDisk("ECHO/Themes/Test.pth"))
        try await screen.press("Cancel")
        #expect(isOnDisk("ECHO/Themes/Test.pth"))
        try await screen.press("Remove Test from Themes")
        try await screen.press("Remove")
        #expect(!isOnDisk("ECHO/Themes/Test.pth") && isOnDisk("ECHO/Startup/Test.pst"))
        #expect(store.panel == nil)
        #expect(store.notice?.text == "Removed Test from the Echo")
    }

    /// Sending a theme to the Echo and choosing the look of the window are two things. The panel for the Echo only sends.
    @Test func theThemePanelForTheEchoOnlySends() async throws {
        store.panel = .themes(isSending: false)
        try await screen.draw("themes for the window")
        #expect(try screen.buttons().contains("Open theme file…"))
        store.panel = .themes(isSending: true)
        try await screen.draw("themes for the Echo")
        #expect(try !screen.buttons().contains("Open theme file…") && screen.buttons().contains("Done"))
    }

    /// Files on the card that are not in the library are only removed when that is ticked, and the tick is for one update only.
    @Test func theTickForOtherFilesIsNotKept() async throws {
        makeSong(folder.path / "CARD/Old/foreign.mp3", "Foreign", "Zeta")
        try await screen.press("Update card")
        let box = "Also remove 1 file"
        #expect(try !screen.isTicked(box))
        try await screen.tick(box)
        #expect(try screen.isTicked(box))

        // The card is pulled out before the update starts, so it fails.
        try FileManager.default.moveItem(atPath: folder.path / "CARD", toPath: folder.path / "away")
        try await screen.press("Update card")
        try await screen.sees("The card is no longer connected.")
        try FileManager.default.moveItem(atPath: folder.path / "away", toPath: folder.path / "CARD")
        try await screen.press("Try again")
        #expect(try !screen.isTicked(box), "a new plan asks again")
        try await screen.press("Update card")
        try await screen.sees("1 file that is not in your library stayed on the card.")
        #expect(isOnDisk("CARD/Old/foreign.mp3"))
    }

    /// The sidebar always shows where the person is.
    @Test func theSidebarAlwaysShowsThePlace() async throws {
        func selected() async throws -> String? {
            try await screen.draw("sidebar")
            let (table, controller) = try await screen.list("Library")
            return controller.rows.indices.contains(table.selectedRow) ? controller.rows[table.selectedRow].cells.first : nil
        }
        store.jump(to: .folder("Rock/Live"))
        #expect(try await selected() == "Live")
        try await screen.list("Library").table.deselectAll(nil)  // what a click below the last row does
        #expect(try await selected() == "Live")
        store.unfolded.remove("Rock")
        #expect(try await selected() == "Rock", "the folder around it, when that is folded shut")
    }

    // MARK: keys and the Mac's own file windows

    /// Return presses the button that is drawn as the main one, and only the one in front.
    @Test func returnPressesTheMainButton() async throws {
        let home = TemporaryFolder()
        try FileSystem.makeFolder(home.path / "CARD/.echo")
        makeSong(home.path / "CARD/song.mp3", "Song", "Alpha")
        func start(library: String?, card: Bool) -> TestWindow {
            let settings = UserDefaults(suiteName: home.path / UUID().uuidString)!
            if let library { settings.set(library, forKey: Store.Setting.library) }
            let store = Store(settings: settings, volumes: .only(card ? [home.path / "CARD"] : []), themes: themes())
            store.player.isMuted = true
            return TestWindow(store)
        }

        // A message is in front of the first page: Return answers the message.
        var screen = start(library: nil, card: false)
        try await screen.sees("Choose your music folder")
        screen.store.choose(URL(fileURLWithPath: "/"))
        try await screen.sees("This folder holds more than music")
        try await screen.hitReturn()
        #expect(screen.store.panel == nil && !screen.store.isChoosingFolder)
        try await screen.hitReturn()
        #expect(screen.store.isChoosingFolder, "now it is “Choose folder…”")
        screen.store.isChoosingFolder = false

        // The music folder is away and no card is connected: "Try again".
        screen = start(library: home.path / "Music", card: false)
        try await screen.sees("“Music” is not there")
        makeSong(home.path / "Music/song.mp3", "Song", "Alpha")
        try await screen.hitReturn()
        try await wait("the library opens") { screen.store.phase == .ready }
        #expect(!screen.store.isOnCard && screen.store.songs.count == 1)

        // The same with the card connected: "Listen from the card" is drawn as the main button.
        screen = start(library: home.path / "Elsewhere", card: true)
        try await screen.sees("“Elsewhere” is not there")
        try await wait("the card is noticed") { screen.store.pluggedCard != nil }
        try await screen.draw("closed with a card")
        try await screen.hitReturn()
        try await wait("the card is read") { screen.store.phase == .ready }
        #expect(screen.store.isOnCard)
    }

    /// The Mac's own windows for files say what they are for and offer the right kind of file.
    @Test(arguments: ["folder", "theme", "start-up screen", "theme for the window", "cover"])
    func fileDialogs(_ kind: String) async throws {
        let screen = TestWindow(store)  // see `fileDialog`
        var close = {}
        switch kind {
        case "folder":
            store.perform(.openFolder)
            close = { store.isChoosingFolder = false }
        case "theme", "start-up screen":
            store.jump(to: .echo)
            try await screen.press(kind == "theme" ? "Add file to Themes" : "Add file to Start-up screens")
            close = { store.jump(to: .songs) }
        case "theme for the window":
            store.panel = .themes(isSending: false)
            try await screen.press("Open theme file…")
            close = { store.panel = nil }
        default:
            store.jump(to: .songs)
            store.picked = [try #require(store.songs.first { $0.title == "Bir" }).id]
            store.isEditing = true
            try await screen.press("Change cover")
            close = { store.isEditing = false }
        }
        let dialog = try await screen.fileDialog()
        let endings = dialog.allowedContentTypes.map { $0.preferredFilenameExtension ?? $0.identifier }
        if kind == "folder" {
            #expect(dialog.message == "Choose the folder that holds your music." && dialog.prompt == "Use This Folder")
            #expect(dialog.canChooseDirectories && !dialog.canChooseFiles)
        } else {
            // The Mac's own words: no message, and its own name on the button.
            #expect(dialog.message.isEmpty && dialog.prompt != "Use This Folder", "“\(dialog.message ?? "")”, “\(dialog.prompt ?? "")”")
            #expect(dialog.canChooseFiles && !dialog.canChooseDirectories)
            #expect(endings == (kind == "cover" ? ["public.image"] : [kind == "start-up screen" ? "pst" : "pth"]), "\(endings)")
        }
        close()
        try await wait("the file dialog closes") { screen.window.attachedSheet == nil }
    }

    /// Everything that a plan can hold is shown before it happens.
    @Test func planShowsEverything() async throws {
        let card = folder.path / "CARD"
        store.star([store.songs[0].id])
        try await settled(store)
        let ids = store.songs.sorted { $0.path < $1.path }.map(\.id)
        store.panel = .card
        store.cardStep = .plan(
            CardPlan(
                card: "x", name: "MY CARD", copy: Array(ids[..<3]), again: [ids[1]], patch: [ids[3]],
                move: [.init(id: ids[4], from: "Old/a.mp3")],
                remove: ["Rock/old.mp3"], replace: ["Rock/other.mp3"], others: ["mine.mp3"], favorites: true, lists: 2, bytes: 5_000_000))
        try await screen.draw("plan with everything")
        let rows = try #require(screen.find(ListTableView.self) { $0.accessibilityLabel() == "Changes" }?.controller?.rows)
        #expect(
            rows.map { $0.cells[1] } == ["new", "changed", "new", "changed", "moved", "deleted", "replaced", "stays", "changed", "changed"])
        #expect(rows.last?.cells[0] == "2 playlists of your own, with songs that moved")
        store.cardStep = .upToDate(CardPlan(sampled: 3))
        try await screen.draw("up to date but not read")
        store.cardStep = .done(CardResult(songs: 7, checked: 2, sampled: 5, isDiskChecked: true, others: ["mine.mp3"]))
        try await screen.draw("done but not read")
        try await screen.press("Compare every byte")
        #expect(store.isComparing)
        #expect(names(card).isEmpty)
    }

    @Test func everyButtonHasAName() async throws {
        for row in store.sidebar {
            store.jump(to: Place(sidebarID: row.id)!)
            store.picked = Set(store.shown.prefix(1).map(\.id))
            store.isEditing = true
            store.player.play(store.songs[0], in: store.songs)
            try await screen.draw("names")
            let names = try screen.elements(.button, .checkBox, .slider, .textField).map(\.name)
            #expect(names.count > 5)
            #expect(!names.contains { $0.isEmpty || $0.contains("›") }, "on \(row.id): \(names)")
        }
        store.player.stop()
    }

    /// The music folder is on a drive that is not connected, and the Echo is: listening with nothing but the buttons.
    @Test func listeningFromTheCard() async throws {
        let all = store.songs.count
        makeSong(folder.path / "CARD/Pop/song.mp3", "From the card", "Gamma", album: "On the card")
        try FileManager.default.moveItem(atPath: folder.path / "Music", toPath: folder.path / "away")
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didUnmountNotification, object: nil)
        try await wait("the library closes") { if case .closed = store.phase { true } else { false } }
        #expect(try await !screen.isEmpty(screen.draw("closed with a card")))

        try await screen.press("Listen from the card")
        try await wait("the card is read") { store.phase == .ready }
        #expect(store.isOnCard && store.songs.map(\.title) == ["From the card"])
        store.jump(to: .songs)
        store.picked = Set(store.shown.map(\.id))
        #expect(try await !screen.isEmpty(screen.draw("listening")))
        let buttons = try screen.elements(.button).map(\.name)
        #expect(buttons.contains("Eject") && buttons.contains("Back to music folder"), "\(buttons)")
        #expect(!buttons.contains { ["Delete", "Edit", "Move to…", "Update card", ""].contains($0) }, "\(buttons)")
        #expect(buttons.contains("☆ Favorite"), "a star can be given on the card")

        try await screen.press("Back to music folder")
        try await wait("the page says that the folder is missing") { if case .closed = store.phase { true } else { false } }
        try FileManager.default.moveItem(atPath: folder.path / "away", toPath: folder.path / "Music")
        try await screen.press("Try again")
        try await wait("the library opens") { store.phase == .ready }
        #expect(!store.isOnCard && store.songs.count == all)
    }

    /// One visit from beginning to end, with nothing but the buttons, the lists and the keyboard.
    @Test func aWholeVisit() async throws {
        store.jump(to: .songs)
        let song = try #require(store.songs.first { $0.title == "Bir" })
        store.picked = [song.id]

        try await screen.press("Edit")
        try await screen.type("Bir (Live)", into: "Title")
        try await screen.type("1999", into: "Year")
        try await screen.press("Save")
        #expect(store.songsByID[song.id]?.title == "Bir (Live)")
        #expect(try Tags.details(of: folder.path / "Music/Rock/Live/0.mp3").year == "1999")
        try await screen.press("Close")
        #expect(!store.isEditing)

        try await screen.press("Move to…")
        try await screen.type("Jazz/Late", into: "New folder")
        try await screen.press("Move")
        #expect(store.panel == nil)
        #expect(isOnDisk("Music/Jazz/Late/0.mp3") && !isOnDisk("Music/Rock/Live/0.mp3"))
        try await screen.press("Undo")
        #expect(isOnDisk("Music/Rock/Live/0.mp3") && !isOnDisk("Music/Jazz"))

        try await screen.press("Update card")
        try await screen.draw("visit plan")
        try await screen.press("Update card")
        try await screen.draw("visit done")
        #expect(content(of: folder.path / "CARD").filter { Tags.isSong($0.key) }.count == store.songs.count)
        #expect(try Tags.details(of: folder.path / "CARD/Rock/Live/0.mp3").title == "Bir (Live)")
        try await screen.press("Done")

        store.picked = [song.id]
        try await screen.press("Delete")
        #expect(!isOnDisk("Music/Rock/Live/0.mp3"))
        store.jump(to: .removed)
        store.picked = [song.id]
        try await screen.press("Put back")
        #expect(isOnDisk("Music/Rock/Live/0.mp3"))
        #expect(store.waiting == 0, "the card already has everything")
    }

    /// The mouse wheel works everywhere on the list of themes. In the first version its upper part didn't move.
    @Test func themesScrollEverywhere() async throws {
        store.panel = .themes(isSending: false)
        try await screen.draw("themes")
        var found: NSScrollView?
        try await wait("the themes are there") {
            found = window.contentView?.allSubviews.compactMap { $0 as? NSScrollView }.last
            return found.map { ($0.documentView?.frame.height ?? 0) > $0.contentSize.height + 100 } == true
        }
        let list = try #require(found)
        let area = list.convert(list.bounds, to: nil)
        for part in [0.03, 0.25, 0.5, 0.75, 0.97] {
            for side in [0.05, 0.5, 0.9] {
                let point = NSPoint(x: area.minX + area.width * side, y: area.minY + area.height * part)
                let hit = try #require(window.contentView?.hitTest(point))
                #expect(hit === list || hit.isDescendant(of: list), "at \(side), \(part) is \(Swift.type(of: hit))")
                let before = list.contentView.bounds.origin.y
                let wheel = try #require(
                    CGEvent(
                        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: before > 60 ? 40 : -40, wheel2: 0, wheel3: 0))
                hit.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
                try await wait("the list moves at \(side), \(part)") { list.contentView.bounds.origin.y != before }
            }
        }
    }

    /// Quitting waits until the change is finished.
    @Test func quittingWaitsForTheChange() async throws {
        let delegate = AppDelegate()
        delegate.store = store
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateNow)
        let ids = store.songs.filter(\.isEditable).map(\.id)
        store.edit(ids, Edit(album: "One album"))
        #expect(store.isBusy)
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateLater)
        try await settled(store)
        for song in store.songs where ids.contains(song.id) {
            #expect(try Tags.details(of: folder.path / "Music" / song.path).album == "One album")
        }
        #expect(!isOnDisk("Music/.echo-library/change.json"))
    }
}

extension NSView {
    fileprivate var allSubviews: [NSView] { subviews.flatMap { [$0] + $0.allSubviews } }
}
