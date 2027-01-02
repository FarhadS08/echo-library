import AppKit
import EchoLibraryCore

/// Opening the music folder, and everything that changes the music or the Echo.
extension Store {
    // MARK: the music folder

    func openLastFolder() {
        if let last = folder ?? settings.string(forKey: Setting.library) { open(last) } else { phase = .welcome }
    }

    func choose(_ url: URL) {
        let volumes = volumes
        runningTasks += 1
        Task {
            let (path, problem) = await away {
                let path = MusicFolder.realPath(url.path(percentEncoded: false))
                return (path, MusicFolder.problem(path, volumes: volumes))
            }
            runningTasks -= 1
            if let problem { report(problem) } else { open(path) }
        }
    }

    /// Opens one folder after the other. Of those that are chosen in the meantime, only the last one is opened.
    func open(_ wanted: String) {
        if phase == .opening {
            nextFolder = wanted
            // The folder was chosen while the card is being read. Reading it to the end would be for nothing.
            if isReadingCard { cardStop.isSet = true }
            return
        }
        phase = .opening
        progress = nil
        if wanted != folder { drafts = [:] }  // what was typed into the editor belongs to the songs of the old folder
        folder = wanted
        let old = engine
        engine = nil
        clear()
        if panel?.belongsToLibrary == true { panel = nil }
        Task {
            await old?.close()
            do {
                let opened = try await makeEngine(wanted)
                engine = opened.engine
                folder = opened.content.root
                settings.set(folder, forKey: Setting.library)
                phase = .ready
                show(opened.content)
                // The same folder on a drive with another name is used, but never without a word.
                if let drive = opened.otherDrive { say("Using your music folder on “\(drive)”.") }
            } catch { phase = .closed(error.localizedDescription) }
            progress = nil
            if let next = nextFolder {
                nextFolder = nil
                if next != folder || phase != .ready { open(next) }
            }
        }
    }

    /// - Returns: Also the name of the drive, when the folder was found on another one than it was on before.
    private func makeEngine(_ wanted: String) async throws -> (engine: Engine, content: Engine.Snapshot, otherDrive: String?) {
        let (volumes, trash) = (volumes, trash)
        let (rules, path, drive) = await away {
            let rules = Rules.make(for: wanted)
            let path = MusicFolder.find(wanted, notesFolder: rules.notesFolder, volumes: volumes)
            let drive = path == wanted ? nil : volumes.paths().first { path == $0 || path?.hasPrefix($0 + "/") == true }
            return (rules, path, drive?.fileName)
        }
        guard let path else { throw Refusal(Self.missing(wanted)) }
        let opened = try await Engine.open(path, rules: rules, volumes: volumes, trash: trash) { [weak self] step in
            Task { @MainActor in self?.progress = step }
        }
        return (opened.engine, opened.content, drive)
    }

    private static func missing(_ folder: String) -> String {
        "Your music folder “\(folder.fileName)” is not there. If it is on another drive, connect that drive, and your library comes back by itself. If you moved or renamed the folder, choose it again."
    }

    func clear() {
        player.stop()
        listeningCard = nil
        isEditing = false
        isCardBusy = false
        trail = []
        place = .coverFlow
        // The next library is a new list. The words and the order of this one would only hide its songs.
        sorting = nil
        search = ""
        show(Engine.Snapshot())
    }

    // MARK: drives

    func watchDrives() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // A drive needs a moment until its files can be read.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { self?.drivesChanged() } }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.lookAgain() }
        }
    }

    private func drivesChanged() {
        lookForCard()
        switch phase {
        case .closed(let reason):
            // A folder that was replaced would open as a new, empty library. That is for the person to decide.
            if reason != MusicFolder.replaced { openLastFolder() }
            // The window goes back to where it was, and still says why it didn't get to the card.
            if reason == CardMusic.unplugged { say(reason) }
        case .ready:
            if let card = listeningCard { return leaveIfUnplugged(card) }
            Task {
                if await closeIfMissing() || isCardBusy { return }
                run(as: .inBackground) {
                    try await $0.connections()
                } then: {
                    self.show($0)
                }
            }
        case .welcome, .opening: break
        }
    }

    /// The drive was pulled out, or the folder was moved, renamed or replaced by another one.
    /// While the window shows the card, the music folder is not open, and whether it is there doesn't matter.
    func closeIfMissing() async -> Bool {
        guard let folder, phase == .ready, !isOnCard else { return false }
        let (notes, missing) = (engine?.notesFolder, Self.missing(folder))
        let reason = await away { () -> String? in
            if !FileManager.default.fileExists(atPath: folder) { return missing }
            if let notes, !FileManager.default.fileExists(atPath: notes) { return MusicFolder.replaced }
            return nil
        }
        guard let reason else { return false }
        if isOnCard { return false }  // the card was opened while the answer was on its way
        guard folder == self.folder, phase == .ready else { return true }  // somebody else was faster
        let old = engine
        engine = nil
        old?.stop()
        Task { await old?.close() }
        clear()
        panel = nil
        phase = .closed(reason)
        return true
    }

    /// Another program may have added or changed songs while the window was in the background.
    private func lookAgain() {
        guard phase == .ready, !isBusy, backgroundTasks == 0, panel == nil else { return }
        run(as: .inBackground) {
            try await $0.refresh()
        } then: {
            if $0 != self.content { self.show($0) }
        }
    }

    // MARK: talking to the engine

    private enum Way {
        case normally
        /// Errors are not shown, because the person didn't ask for this work.
        case quietly
        /// Also quietly, and the person can go on in the meantime. What they do next simply waits in the queue of the engine.
        case inBackground
    }

    /// Without `failed`, errors open a panel.
    private func run<T: Sendable>(
        as way: Way = .normally, _ work: @escaping (Engine) async throws -> T, failed: ((String) -> Void)? = nil,
        then: @escaping (T) -> Void
    ) {
        guard let engine else { return }
        let isInBackground = way == .inBackground
        if isInBackground { backgroundTasks += 1 } else { runningTasks += 1 }
        Task {
            defer {
                if isInBackground { backgroundTasks -= 1 } else { runningTasks -= 1 }
                if runningTasks == 0 { progress = nil }
            }
            do {
                let result = try await work(engine)
                if engine === self.engine { then(result) }  // the drive may have been pulled out in the meantime
            } catch {
                if await closeIfMissing() || engine !== self.engine { return }
                if let failed { failed(error.localizedDescription) } else if way == .normally { report(error.localizedDescription) }
            }
        }
    }

    /// Work on the card. Its panel shows the steps and how it ends.
    private func runOnCard<T: Sendable>(
        _ first: CardStep, _ work: @escaping (Engine) async throws -> T, then: @escaping (T) -> CardStep
    ) {
        guard engine != nil else { return }
        cardStep = first
        panel = .card
        isCardBusy = true
        run {
            try await work($0)
        } failed: {
            self.isCardBusy = false
            self.cardStep = .failed($0)
            // The card may be gone, and news about drives was not looked at while the work was running.
            self.run(as: .inBackground) {
                try await $0.connections()
            } then: {
                self.show($0)
            }
        } then: {
            self.isCardBusy = false
            self.cardStep = then($0)
        }
    }

    /// - Parameter started: The Move panel, when the change was asked for there. A refusal is then shown in that panel.
    private func change(
        in started: Panel? = nil, _ work: @escaping (Engine) async throws -> (count: Int, content: Engine.Snapshot),
        then: @escaping (Int) -> Void
    ) {
        // "Undo" in a message means the change that the message is about. With the next change it would mean another one.
        if notice?.offersUndo == true { notice = nil }
        run(work) { message in
            if let started, self.panel == started { self.panelProblem = message } else { self.report(message) }
            self.run(as: .quietly) {
                try await $0.refresh()
            } then: {
                self.show($0)
            }  // a part of it may have been done
        } then: { result in
            self.show(result.content)
            then(result.count)
        }
    }

    // MARK: changing music

    /// The chosen songs, in the order of the list.
    var chosen: [Song] { shown.filter { picked.contains($0.id) } }
    /// The chosen songs that may be moved and deleted.
    var changeable: [String] { chosen.filter { !$0.isLocked }.map(\.id) }
    /// The chosen songs whose details may be edited.
    var editable: [Song] { place == .removed ? [] : chosen.filter(\.isEditable) }

    func edit(_ ids: [String], _ edit: Edit) {
        guard let first = ids.first else { return }
        change {
            try await $0.edit(ids, edit)
        } then: { count in
            self.saves += 1
            if self.placeSongs.isEmpty, self.search.isEmpty {
                self.follow(first)
                self.picked = Set(ids)
            }
            self.say(count > 0 ? "Saved: \(counted(count, "song"))" : "Nothing to change", offersUndo: count > 0)
        }
    }

    /// Closes the panel in which the work was started, but not one that was opened since then.
    private func close(_ started: Panel?) { if panel == started { panel = nil } }

    func move(_ ids: [String], to folder: String) {
        let started = panel
        change(in: started) {
            try await $0.move(ids, to: folder)
        } then: { count in
            self.close(started)
            // The folder may have been there already, with other capital letters than those that were typed.
            let place = ids.first.flatMap { self.songsByID[$0]?.folder } ?? folder
            let songs = counted(count, "song")
            let text =
                place.isEmpty
                ? count > 0 ? "Moved \(songs) out of \(count == 1 ? "its folder" : "their folders")" : "Already outside of all folders"
                : count > 0 ? "Moved \(songs) to \(readable(folder: place))" : "Already in \(readable(folder: place))"
            self.say(text, offersUndo: count > 0)
        }
    }

    /// The chosen videos, or all of them when none is chosen.
    var chosenVideos: [String] { content.videos.map(\.path).filter { picked.isEmpty || picked.contains($0) } }

    /// Makes songs from videos, and then shows the new songs.
    func makeSongs(from videos: [String]) {
        guard !videos.isEmpty, !isBusy else { return }
        let old = Set(songsByID.keys)
        let isOnPage = place == .videos && search.isEmpty
        change {
            try await $0.makeSongs(from: videos)
        } then: { count in
            let new = self.songsByPath.filter { !old.contains($0.id) }
            // Showing the new content has left the page already when no video is left.
            if isOnPage, self.content.videos.isEmpty, self.place == .coverFlow, let first = new.first {
                self.jump(to: .folder(first.folder))
                self.picked = Set(new.filter { $0.folder == first.folder }.map(\.id))
            }
            self.say(count == 1 && new.count == 1 ? "Made the song \(new[0].title)" : "Made \(counted(count, "song"))")
        }
    }

    /// Asks first when it is about many songs.
    func remove(_ ids: [String], isConfirmed: Bool = false) {
        guard !ids.isEmpty else { return }
        if ids.count > 25, !isConfirmed {
            panel = .confirmRemoval(ids)
            return
        }
        let name = ids.count == 1 ? songsByID[ids[0]]?.title : nil
        let next = rowAfterRemoving(ids)
        let (started, list) = (panel, (place, search))
        change {
            try await $0.remove(ids)
        } then: { count in
            // The person may have gone on in the meantime. What is chosen now stays chosen.
            if self.picked.isEmpty, (self.place, self.search) == list, let next, self.rows.contains(where: { $0.id == next }) {
                self.picked = [next]
            }
            self.close(started)
            self.say("Deleted \(name ?? counted(count, "song"))", offersUndo: true)
        }
    }

    /// The row that is selected when some rows are gone: the next one, or the one before.
    private func rowAfterRemoving(_ ids: [String]) -> String? {
        let gone = Set(ids)
        let last = rows.lastIndex { gone.contains($0.id) } ?? 0
        return rows.dropFirst(last + 1).first { !gone.contains($0.id) }?.id ?? rows.prefix(last).last { !gone.contains($0.id) }?.id
    }

    func putBack(_ ids: [String], to folder: String? = nil) {
        let started = panel
        change(in: started) {
            try await $0.restore(ids, to: folder)
        } then: { count in
            self.close(started)
            self.say("Put back \(counted(count, "song"))", offersUndo: true)
        }
    }

    func moveToTrash(_ ids: [String]) {
        let started = panel
        change {
            try await $0.throwAway(ids)
        } then: { count in
            self.close(started)
            self.say("Moved \(counted(count, "song")) to the Trash")
        }
    }

    func undo() {
        guard content.canUndo, !isBusy, panel == nil else { return }
        let first = placeSongs.first?.id
        change {
            try await $0.undo()
        } then: { _ in
            if let first { self.follow(first) }
            self.say("Undone")
        }
    }

    /// The page of an artist or an album follows a song to its new name, instead of staying behind empty.
    private func follow(_ id: String) {
        guard placeSongs.isEmpty, search.isEmpty, let song = songsByID[id] else { return }
        switch place {
        case .artist: go(to: .artist(song.artist), remembering: false)
        case .album: go(to: .album(song.albumID), remembering: false)
        default: break
        }
    }

    /// Takes the stars away only when all of these songs have one.
    /// Whether all chosen songs are favorites. Then the star is taken away from them; otherwise all of them get one.
    var areChosenStarred: Bool { !chosen.isEmpty && chosen.allSatisfy { starred.contains($0.id) } }

    func star(_ ids: [String]) {
        let isStarred = !ids.allSatisfy(starred.contains)
        if let card = listeningCard { return star(ids, isStarred, on: card) }
        run {
            try await $0.star(ids, isStarred)
        } then: {
            self.show($0)
        }
    }

    // MARK: the card

    func planCard() {
        isComparing = false
        runOnCard(.looking) {
            try await $0.planCard()
        } then: { plan, content in
            self.show(content)
            return plan.count == 0 && plan.others.isEmpty ? .upToDate(plan) : .plan(plan)
        }
    }

    func updateCard(_ plan: CardPlan, removeOthers: Bool) {
        runOnCard(.working) {
            try await $0.updateCard(plan, removeOthers: removeOthers)
        } then: { result, content in
            self.show(content)
            return .done(result)
        }
    }

    func compareCard() {
        isComparing = true
        runOnCard(.working) {
            try await $0.compareCard()
        } then: { comparison, connections in
            self.show(connections)
            return .compared(comparison)
        }
    }

    func stop() { engine?.stop() }

    func eject() {
        if let card = listeningCard { return eject(card) }
        let started = panel
        run {
            try await $0.eject()
        } then: { ejected, isLast, connections in
            self.show(connections)
            self.close(started)
            self.sayEjected(ejected, isLast: isLast)
        }
    }

    func sayEjected(_ ejected: [String], isLast: Bool) {
        let names = ejected.map { "“\($0)”" }.formatted(.list(type: .and).locale(Locale(identifier: "en")))
        let (verb, them) = ejected.count == 1 ? ("is", "it") : ("are", "them")
        say("\(names) \(verb) ejected." + (isLast ? " You can unplug \(them) now." : ""))
    }

    // MARK: the drive inside the Echo

    func send(_ theme: Theme) {
        guard let bytes = theme.bytes else { return }
        addToEcho { try await $0.addToEcho(.themes, named: theme.name, bytes) }
    }

    func addToEcho(_ kind: EchoDrive.Kind, _ url: URL) {
        addToEcho {
            let isOpened = url.startAccessingSecurityScopedResource()
            defer { if isOpened { url.stopAccessingSecurityScopedResource() } }
            return try await $0.addToEcho(kind, file: url.path(percentEncoded: false))
        }
    }

    private func addToEcho(_ add: @escaping (Engine) async throws -> (name: String, connections: Engine.Connections)) {
        run(add) { name, connections in
            self.show(connections)
            self.say("\(name) is on the Echo")
        }
    }

    func removeFromEcho(_ kind: EchoDrive.Kind, _ name: String) {
        let started = panel
        run {
            try await $0.removeFromEcho(kind, name)
        } then: { connections in
            self.show(connections)
            self.close(started)
            self.say("Removed \(name.nameAndEnding.name) from the Echo")
        }
    }
}

/// Does something that may have to wait for a drive, while the window goes on.
func away<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await Task.detached(priority: .userInitiated, operation: work).value
}
