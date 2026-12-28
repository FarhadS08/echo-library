import Foundation

/// Brings the card up to date and checks it.
///
/// A song that only got new details is patched and a song that moved is moved, so a whole song is only copied when it has to be. Every song that
/// was touched is read back from the card and compared with the library byte by byte.
///
/// Files that somebody else has put on the card belong to that person. They are only replaced by the same song and only removed when the person
/// says so. The app knows its own files by their place, size and time, see `CardNotes`.
final class CardUpdate {
    private let library: Library
    private let volumes: Volumes
    private let report: ProgressReport
    private let stop: StopSignal
    private var card: Card
    private var notes: CardNotes
    private var places: CardPlaces
    /// Where the songs were that the last plan found in another place: their ids by their old places.
    private var sources: [String: String] = [:]
    private var sounds: [String: (file: FileSystem.Info, sound: String?)] = [:]
    private var stopText = ""
    /// A copy that is not finished. It is hidden, so the Echo never lists it, and at the top of the card, where it is found again.
    private var unfinishedFile: String { card.path / ".echo-library.part" }

    init(_ library: Library, _ card: Card, _ volumes: Volumes, _ stop: StopSignal, _ report: @escaping ProgressReport) {
        self.library = library
        self.card = card
        self.volumes = volumes
        self.stop = stop
        self.report = report
        notes = CardNotes.load(library, card.id) ?? CardNotes()
        places = CardPlaces(library, notes)
    }

    // MARK: planning

    /// Only looks. Nothing on the card is changed. What was compared is remembered, so that it doesn't have to be done again.
    func plan() throws -> CardPlan {
        stopText = "Stopped. Nothing on the card was changed."
        return try whileConnected { try makePlan() }
    }

    /// - Parameter unwanted: Songs of the person that don't keep their names, because they are going to be removed.
    private func makePlan(without unwanted: Set<String> = []) throws -> CardPlan {
        guard !library.songs.isEmpty else { throw Refusal("Your music folder has no songs, so there is nothing to put on the card.") }
        var there: [String: FileSystem.Info] = [:]
        for path in try FileSystem.files(below: card.path, where: Tags.isSong) { there[path] = FileSystem.info(card.path / path) }
        let ours = ourFiles(there)
        var plan = CardPlan(card: card.id, name: card.path.fileName)
        sources = [:]
        let known = try findTheirs(there, ours, unwanted)

        let wanted = Set(places.list.map(\.path))
        var loose: [String: [String]] = [:]
        var unknown: [String] = []  // files in places where no song belongs, by their sound
        for path in there.keys.sorted() where !wanted.contains(path) {
            if let sound = sound(path, there[path]!) { loose[sound, default: []].append(path) } else { unknown.append(path) }
        }
        let isNew = notes.songs.isEmpty  // the app has never finished an update of this card
        var compared: [String: CardNotes.Seen] = [:]
        var room = 0
        for (number, (path, song)) in places.list.enumerated() {
            var old = 0
            if let file = there[path] {
                let difference = try known[path] ?? compare(song, path, file, number)
                switch difference {
                case .none(let isSampled):
                    compared[song.id] = CardNotes.Seen(song, at: path, file, isSampled: isSampled)
                    if isSampled { plan.sampled += 1 }
                    continue
                case .details:
                    plan.patch.append(song.id)
                    continue
                case .sound:
                    if ours.contains(path) { plan.again.insert(song.id) } else { plan.replace.append(path) }
                    old = file.size
                }
            } else {
                // The same song in another place. On a card that is new for the app, it may have been there before.
                let sound = Library.sound(of: song.id)
                let found = (loose[sound] ?? []).filter { isNew || ours.contains($0) || $0.folded == path.folded }
                    .sorted { ($0.folded == path.folded ? 0 : 1, $0) < ($1.folded == path.folded ? 0 : 1, $1) }
                if let from = found.first(where: { there[$0]!.size == song.size }) ?? found.first {
                    loose[sound]!.removeAll { $0 == from }
                    sources[from.folded] = song.id
                    if there[from]!.size == song.size {
                        plan.move.append(.init(id: song.id, from: from))
                        continue
                    }
                    // It has another size now, so it is copied again.
                    plan.again.insert(song.id)
                    if FileSystem.isSameFile(card.path / from, card.path / path) {
                        old = there[from]!.size
                    } else {
                        plan.remove.append(from)
                    }
                }
            }
            plan.copy.append(song.id)
            plan.bytes += song.size
            plan.room = max(plan.room, room + self.room(for: song.size))
            room += self.room(for: song.size) - self.room(for: old)
        }
        plan.growth = room
        sortOut((loose.values.flatMap { $0 } + unknown).sorted(), there, ours, &plan)
        plan.favorites = Favorites(library).isListOutdated(on: card.path, places)
        plan.lists = try outdatedLists().count
        notes.compared = compared
        try notes.save(library, card.id)
        return plan
    }

    /// The files that the app has put on the card and that nobody else has changed since then.
    private func ourFiles(_ there: [String: FileSystem.Info]) -> Set<String> {
        let unfinished = Set(notes.unfinished.map(\.folded))
        let known = Dictionary(notes.songs.values.map { ($0.place.folded, $0) }, uniquingKeysWith: { a, _ in a })
        return Set(there.filter { unfinished.contains($0.key.folded) || known[$0.key.folded]?.isUntouched($0.value) == true }.keys)
    }

    /// Decides about files that no song of the library needs.
    private func sortOut(_ left: [String], _ there: [String: FileSystem.Info], _ ours: Set<String>, _ plan: inout CardPlan) {
        let wanted = Dictionary(uniqueKeysWithValues: places.list.map { ($0.path.folded, $0.path) })
        let removed = Dictionary(grouping: library.removed.values) { Names.onCard($0.path).folded }
        for path in left where !library.isUnsure(path) {
            if let place = wanted[path.folded], FileSystem.isSameFile(card.path / path, card.path / place) {
                plan.replace.append(path)  // only the capital letters are different
            } else if ours.contains(path)
                || removed[path.folded]?.contains(where: { Library.sound(of: $0.id) == sound(path, there[path]!) }) == true
            {
                plan.remove.append(path)
            } else {
                plan.others.append(path)
            }
        }
        plan.remove.sort()
        plan.replace.sort()
    }

    /// Finds songs and folders of the person that have the same names as other songs of the library, and gives these songs other names.
    /// - Returns: What was found out about the other files that were not put there by this app.
    private func findTheirs(_ there: [String: FileSystem.Info], _ ours: Set<String>, _ unwanted: Set<String>) throws -> [String: Difference]
    {
        let files = Dictionary(there.keys.map { ($0.folded, $0) }, uniquingKeysWith: { a, _ in a })
        notes.theirs = []
        while true {
            places = CardPlaces(library, notes)
            var known: [String: Difference] = [:]
            var new: Set<String> = []
            for (number, (path, song)) in places.list.enumerated() {
                if let file = files[path.folded] {
                    if ours.contains(file) { continue }
                    let difference = try compare(song, file, there[file]!, number)
                    known[file] = difference
                    if difference == .sound, !unwanted.contains(file), isAnotherSong(file, song) { new.insert(file) }
                } else if isTaken(path, there, ours, unwanted) {
                    new.insert(path)
                }
            }
            try checkFolders(ours)
            if new.isEmpty { return known }
            notes.theirs.formUnion(new)
        }
    }

    /// Whether a file on the card is not just another version of the song. A file that can't be read is no song, and one that still has the size
    /// the app gave it was damaged.
    private func isAnotherSong(_ file: String, _ song: Song) -> Bool {
        if notes.songs.values.contains(where: { $0.place == file && $0.size == FileSystem.info(card.path / file)?.size }) { return false }
        guard let details = try? Tags.details(of: card.path / file) else { return false }
        return details.title.isEmpty || details.title.folded != song.details.title.folded
            || details.artist.folded != song.details.artist.folded
    }

    /// Whether there is a folder with the name of a song. If it only holds songs that are taken off the card anyway, it goes with them.
    private func isTaken(_ path: String, _ there: [String: FileSystem.Info], _ ours: Set<String>, _ unwanted: Set<String>) -> Bool {
        guard FileSystem.isDirectory(card.path / path) else { return false }
        let inside = (try? FileSystem.files(below: card.path / path) { _ in true }) ?? []
        return inside.isEmpty || !inside.allSatisfy { ours.contains(path / $0) || unwanted.contains(path / $0) }
    }

    /// A file can have the name of a folder that is needed. That is so unusual that the person has to decide what to do with it.
    private func checkFolders(_ ours: Set<String>) throws {
        for folder in neededFolders where FileSystem.info(card.path / folder)?.isDirectory == false && !ours.contains(folder) {
            throw Refusal(
                "There is a file called “\(folder)” on the card, but your library has a folder with this name. Rename the file on the card."
            )
        }
    }

    private var neededFolders: [String] {
        var all: Set<String> = []
        for (path, _) in places.list {
            var folder = path.parentFolder
            while !folder.isEmpty, all.insert(folder).inserted { folder = folder.parentFolder }
        }
        return all.sorted { ($0.count, $0) < ($1.count, $1) }
    }

    /// The person's own playlists in which songs have to be found in another place now.
    private func outdatedLists() throws -> [CardList] {
        var moved: [String: String] = [:]
        for (place, id) in sources.merging(notes.oldPlaces, uniquingKeysWith: { _, b in b }) {
            if let new = places[id], new.folded != place { moved[place] = new }
        }
        if moved.isEmpty { return [] }
        let favorites = Favorites.place(on: card.path)
        return try FileSystem.files(below: card.path, where: CardList.isList).filter { card.path / $0 != favorites }.compactMap {
            guard var list = CardList(card.path / $0, on: card.path), notes.lists[$0] != list.checksum, list.follow(moved) else {
                return nil
            }
            return list
        }
    }

    // MARK: comparing

    private enum Difference: Equatable {
        case none(isSampled: Bool)
        case details, sound
    }

    /// Compares a file on the card with the song that belongs there. A file that can't be read counts as different.
    ///
    /// Reading all songs of a card takes very long. So what was the same before and hasn't changed is not read again. On a card that is new for
    /// the app, only the details and three parts of the sound are compared.
    private func compare(_ song: Song, _ path: String, _ file: FileSystem.Info, _ number: Int) throws -> Difference {
        if file.size != song.size { return .sound }
        let isUnchecked = notes.unchecked.contains(song.id)
        let seen = [notes.compared[song.id], notes.songs[song.id]].compactMap { $0 }
        if !isUnchecked, let same = seen.first(where: { $0.isCurrent(song, at: path) && $0.isUntouched(file) }) {
            return .none(isSampled: same.isSampled)
        }
        report(WorkProgress(done: number, total: places.list.count, text: "Comparing \(song.title)"))
        try checkStop()
        guard let sound = try? Tags.sound(of: song.file), let mine = try? OpenFile(reading: song.file),
            let other = try? OpenFile(reading: card.path / path, uncached: isUnchecked)
        else { return .sound }
        let hasSameDetails =
            try isSame(mine, other, 0..<sound.lowerBound) && isSame(mine, other, sound.upperBound..<file.size)
        let isSampled = notes.songs.isEmpty && !isUnchecked
        // Songs with new details are read back as a whole after they were written.
        let hasSameSound =
            try isSampled || !hasSameDetails && !isUnchecked ? hasSamePieces(mine, other, sound) : isSame(mine, other, sound)
        return !hasSameSound ? .sound : hasSameDetails ? .none(isSampled: isSampled) : .details
    }

    private func hasSamePieces(_ a: OpenFile, _ b: OpenFile, _ sound: Range<Int>) throws -> Bool {
        let piece = min(1 << 16, sound.count)
        return try [sound.lowerBound, sound.lowerBound + (sound.count - piece) / 2, sound.upperBound - piece].allSatisfy {
            try isSame(a, b, $0..<$0 + piece)
        }
    }

    /// - Parameter step: Called after every piece with its length.
    private func isSame(_ a: OpenFile, _ b: OpenFile, _ range: Range<Int>, _ step: (Int) -> Void = { _ in }) throws -> Bool {
        for start in stride(from: range.lowerBound, to: range.upperBound, by: 1 << 20) {
            let count = min(1 << 20, range.upperBound - start)
            guard let x = try? a.read(at: start, count: count), let y = try? b.read(at: start, count: count), x == y, x.count == count
            else {
                return false
            }
            step(count)
            try checkStop()
        }
        return true
    }

    /// The whole file on the card, read from the card itself and not from the Mac's memory.
    private func isSame(_ song: Song, _ path: String, _ step: (Int) -> Void = { _ in }) throws -> Bool {
        let mine = try OpenFile(reading: song.file)
        guard let copy = try? OpenFile(reading: card.path / path, uncached: true), copy.size == mine.size,
            try isSame(mine, copy, 0..<mine.size, step)
        else {
            try checkStop()  // the card may just have been pulled out
            return false
        }
        return true
    }

    private func sound(_ path: String, _ file: FileSystem.Info) -> String? {
        if let known = sounds[path], known.file == file { return known.sound }
        let sound = library.sound(of: card.path / path)
        sounds[path] = (file, sound)
        return sound
    }

    /// Compares every byte of every song. Changes nothing on the card, but the next update repairs what is different.
    func compareAll() throws -> CardComparison {
        stopText = "Stopped. Not all songs were compared."
        guard !library.songs.isEmpty else { throw Refusal("Your music folder has no songs, so there is nothing to compare the card with.") }
        return try whileConnected {
            let total = places.list.reduce(0) { $0 + $1.song.size }
            var different: [String] = []
            var done = 0
            var compared = 0
            for (path, song) in places.list {
                guard FileSystem.exists(card.path / path) else {
                    different.append(path)
                    notes.unchecked.insert(song.id)  // so that the window doesn't call this card up to date
                    done += song.size
                    continue
                }
                report(WorkProgress(done: done, total: total, text: "Comparing \(song.title)"))
                let before = done
                let isRight = try isSame(song, path) {
                    done += $0
                    report(WorkProgress(done: done, total: total, text: "Comparing \(song.title)"))
                }
                done = before + song.size
                compared += 1
                if isRight, let file = FileSystem.info(card.path / path) {
                    let seen = CardNotes.Seen(song, at: path, file)
                    notes.compared[song.id] = seen
                    if notes.songs[song.id] != nil { notes.songs[song.id] = seen }
                } else {
                    different.append(path)
                    notes.unchecked.insert(song.id)
                }
            }
            try notes.save(library, card.id)
            let wanted = Set(places.list.map(\.path))
            let others = try FileSystem.files(below: card.path, where: Tags.isSong).filter { !wanted.contains($0) && !library.isUnsure($0) }
            return CardComparison(compared: compared, different: different, others: others.sorted())
        }
    }

    // MARK: updating

    /// - Parameter others: Songs on the card that the library doesn't know and that the person wants to have removed.
    func apply(removing others: Set<String> = []) throws -> CardResult {
        stopText = "Stopped. The card is fine, only not complete yet. Press Update card again to finish."
        guard card.isWritable else {
            throw Refusal("The card is write-protected. Move the small switch on its side, or on the side of the adapter.")
        }
        cleanUp()
        var touched: [String] = []
        try whileConnected {
            try correctFolderNames()
            touched = try carryOut(makePlan(without: others), others)
        }
        sync()
        report(WorkProgress(done: 0, total: 0, text: "Checking the card itself"))
        var isDiskChecked = false
        if FileSystem.isMountPoint(card.path), let place = try DiskUtility.check(card.path) {
            card = Card(place)
            isDiskChecked = true
        }
        return try whileConnected {
            try readBack(touched)
            try Favorites(library).push(to: card, &notes, places)
            cleanUp()
            let left = try makePlan()
            guard left.count == left.lists else {
                let count = left.count - left.lists
                throw Refusal(
                    "\(count == 1 ? "One song on the card is" : "\(count) songs on the card are") still different. Press Update card again."
                )
            }
            try correctLists()
            cleanUp()  // a playlist that was written again has a second file from macOS too
            try remember()
            sync()
            return CardResult(
                songs: places.list.count, checked: touched.count, sampled: left.sampled, isDiskChecked: isDiskChecked, others: left.others)
        }
    }

    /// Writes down that the card has everything now. The last plan has compared all songs.
    func remember() throws {
        notes.songs = notes.compared.merging(notes.songs.filter { library.songs[$0.key] == nil && library.isUnsure($0.value.place) }) {
            a, _ in a
        }
        notes.compared = [:]
        notes.unchecked = []
        notes.unfinished = []
        notes.before = [:]
        notes.lists = [:]
        try notes.save(library, card.id)
    }

    /// Does what the plan says.
    /// - Returns: The songs that were written.
    private func carryOut(_ plan: CardPlan, _ unwanted: Set<String>) throws -> [String] {
        let exact = Set(places.list.map(\.path))
        var remove = plan.remove + plan.others.filter(unwanted.contains) + plan.replace.filter { !exact.contains($0) }
        let isTight = try checkRoom(plan, remove)
        let steps = plan.move.map { ($0.id, $0.from) } + (plan.patch + plan.copy).map { ($0, places[$0]!) }
        // Everything is written down before the first file is touched, in case the Mac loses power.
        let before = notes.unchecked
        notes.unchecked.formUnion(steps.map(\.0))
        notes.unfinished.formUnion(steps.map(\.1) + steps.map { places[$0.0]! } + plan.remove)
        notes.before.merge(sources) { old, _ in old }
        try notes.save(library, card.id)
        var touched: [String] = []
        defer {
            notes.unchecked = before.union(touched)
            try? notes.save(library, card.id)
            cleanUp()
        }

        let small = 1 << 16  // a small change counts like 64 KB of copying
        let total = plan.bytes + small * (plan.patch.count + plan.move.count)
        var done = 0
        func start(_ id: String, _ text: String) throws {
            try checkStop()
            touched.append(id)
            report(WorkProgress(done: done, total: total, text: text))
        }
        // Old files usually go last, so that a song is never missing in between.
        let first = isTight ? Set(remove) : filesInTheWay(remove, of: steps.map { places[$0.0]! })
        try removeFiles(remove.filter(first.contains), done, total)
        remove.removeAll(where: first.contains)

        try move(plan.move) {
            try start($0, "Moving \(library.songs[$0]!.title)")
        } finished: {
            try patch(library.songs[$0]!, card.path / places[$0]!)
            done += small
        }
        for id in plan.patch {
            try start(id, "Updating \(library.songs[id]!.title)")
            try patch(library.songs[id]!, card.path / places[id]!)
            done += small
        }
        for (number, id) in plan.copy.enumerated() {
            let text = "Copying \(number + 1) of \(plan.copy.count): \(library.songs[id]!.title)"
            try start(id, text)
            try copy(library.songs[id]!, to: card.path / places[id]!) {
                done += $0
                report(WorkProgress(done: done, total: total, text: text))
                try checkStop()
            }
        }
        try removeFiles(remove, done, total)
        return touched
    }

    /// - Returns: Whether the old files have to be removed first.
    private func checkRoom(_ plan: CardPlan, _ remove: [String]) throws -> Bool {
        if FileSystem.diskFormat(card.path) == "msdos",
            let song = plan.copy.map({ library.songs[$0]! }).first(where: { $0.size >= 1 << 32 })
        {
            throw Refusal("\(song.title) is larger than 4 GB, which this kind of card can't hold.")
        }
        if plan.copy.isEmpty { return false }
        let free = Card(card.path).free
        let freed = remove.reduce(0) { $0 + room(for: FileSystem.info(card.path / $1)?.size ?? 0) }
        // The Echo needs some room for its own notes. Songs that only got a little larger don't change much about that.
        let spare = plan.growth - freed > 1 << 20 ? 64 << 20 : 1 << 20
        guard plan.room + spare <= free + freed else {
            throw Refusal("The card is too full. \((plan.room + spare - free - freed) / 1_000_000 + 1) MB more space is needed.")
        }
        return plan.room + spare > free
    }

    /// Cards store files in blocks.
    private func room(for size: Int) -> Int { (size + card.block - 1) / card.block * card.block }

    /// Old files whose names are needed, as a file or as a folder.
    private func filesInTheWay(_ files: [String], of targets: [String]) -> Set<String> {
        func folders(_ path: String) -> [String] {
            path.parentFolder.isEmpty ? [] : [path.parentFolder] + folders(path.parentFolder)
        }
        let names = Set(targets.map(\.folded))
        let needed = Set(targets.flatMap(folders).map(\.folded))
        return Set(
            files.filter { names.contains($0.folded) || needed.contains($0.folded) || folders($0).contains { names.contains($0.folded) } })
    }

    private func removeFiles(_ paths: [String], _ done: Int, _ total: Int) throws {
        let wanted = Dictionary(uniqueKeysWithValues: places.list.map { ($0.path.folded, $0.path) })
        for path in paths where FileSystem.exists(card.path / path) {
            // The name may belong to a new song by now, if only capital letters are different.
            if let place = wanted[path.folded], FileSystem.isSameFile(card.path / path, card.path / place),
                try hasExactName(card.path / place)
            {
                continue
            }
            report(WorkProgress(done: done, total: total, text: "Removing \(path.fileName)"))
            try FileSystem.remove(card.path / path)
            FileSystem.removeEmptyFolders(from: (card.path / path).parentFolder, upTo: card.path)
        }
    }

    /// Moves songs in an order in which none of them is in the way of another one.
    private func move(_ moves: [CardPlan.Move], start: (String) throws -> Void, finished: (String) throws -> Void) throws {
        var rest = moves.map { (id: $0.id, from: card.path / $0.from) }
        var isOneWaiting = false
        while !rest.isEmpty {
            let next = rest.firstIndex { FileSystem.canMove($0.from, to: card.path / places[$0.id]!) }
            guard let next else {
                // They change places with each other. One of them waits outside until there is room for it.
                if isOneWaiting { throw FileError(card.path / places[rest[0].id]!, EEXIST) }
                try start(rest[0].id)
                try FileSystem.move(rest[0].from, to: unfinishedFile)
                rest[0].from = unfinishedFile
                isOneWaiting = true
                continue
            }
            let (id, from) = rest.remove(at: next)
            if from == unfinishedFile { isOneWaiting = false } else { try start(id) }
            try FileSystem.move(from, to: card.path / places[id]!)
            FileSystem.removeEmptyFolders(from: from.parentFolder, upTo: card.path)
            try finished(id)
        }
    }

    private func copy(_ song: Song, to place: String, _ step: (Int) throws -> Void) throws {
        do {
            try FileSystem.makeFolder(place.parentFolder)
            let source = try OpenFile(reading: song.file)
            let size = source.size
            let target = try OpenFile(creating: unfinishedFile)
            for at in stride(from: 0, to: size, by: 1 << 20) {
                let bytes = try source.read(at: at, count: min(1 << 20, size - at))
                try target.write(bytes, at: at)
                try step(bytes.count)
            }
            try target.flush(fully: false)  // at the end the whole card is flushed and read back
            // The same name with other capital letters.
            if FileSystem.exists(place), try !hasExactName(place) { try FileSystem.remove(place) }
            try FileSystem.replace(place, with: unfinishedFile)
        } catch {
            if FileSystem.exists(unfinishedFile) { try? FileSystem.remove(unfinishedFile) }
            FileSystem.removeEmptyFolders(from: place.parentFolder, upTo: card.path)
            throw error
        }
    }

    private func hasExactName(_ path: String) throws -> Bool {
        try FileSystem.entries(of: path.parentFolder).contains { $0.name == path.fileName }
    }

    /// Writes only the parts around the sound that are different.
    private func patch(_ song: Song, _ place: String) throws {
        let sound = try Tags.sound(of: song.file)
        let source = try OpenFile(reading: song.file)
        let target = try OpenFile(updating: place)
        let size = source.size
        guard target.size == size else { throw FileError(place, EIO) }
        for part in [0..<sound.lowerBound, sound.upperBound..<size] {
            for at in stride(from: part.lowerBound, to: part.upperBound, by: 4096) {
                let count = min(4096, part.upperBound - at)
                let new = try source.read(at: at, count: count)
                if try target.read(at: at, count: count) != new { try target.write(new, at: at) }
            }
        }
        try target.flush(fully: false)
        utimes(place, nil)  // the Echo sees by the time that the file is new
    }

    private func readBack(_ ids: [String]) throws {
        var wrong: [String] = []
        for (number, id) in ids.enumerated() {
            guard let song = library.songs[id], let place = places[id] else { continue }
            report(WorkProgress(done: number, total: ids.count, text: "Checking \(song.title)"))
            if try isSame(song, place), let file = FileSystem.info(card.path / place) {
                notes.unchecked.remove(id)
                notes.compared[id] = CardNotes.Seen(song, at: place, file)
            } else {
                wrong.append(place)
            }
        }
        try notes.save(library, card.id)
        guard wrong.isEmpty else {
            throw Refusal(
                "\(wrong.count == 1 ? "One song" : "\(wrong.count) songs") did not arrive correctly. Press Update card again.\n"
                    + wrong.prefix(5).joined(separator: "\n"))
        }
    }

    /// If this is interrupted, the lists that are finished must not be corrected a second time.
    private func correctLists() throws {
        let lists = try outdatedLists()
        for list in lists { notes.lists[String(list.path.dropFirst(card.path.count + 1))] = list.checksum }
        try notes.save(library, card.id)
        for list in lists { try list.save() }
    }

    // MARK: tidying

    /// Folders whose names differ only in capital letters are the same folder for the card, so they have to be renamed on their own.
    private func correctFolderNames() throws {
        for folder in neededFolders where !folder.isEmpty {
            let parent = (card.path / folder).parentFolder
            let name = folder.fileName
            guard FileSystem.isDirectory(parent) else { continue }
            let names = try FileSystem.entries(of: parent).filter(\.isDirectory).map(\.name)
            if !names.contains(name), let old = names.first(where: { $0.folded == name.folded }) {
                try FileSystem.move(parent / old, to: parent / name)
            }
        }
    }

    /// Takes away what macOS and interrupted copies leave behind.
    ///
    /// Cards can't store everything that macOS knows about a file, so it puts the rest into a second file that starts with "._". The Echo would
    /// list these files as songs. They stay when they hold something that a person has added in Finder to a file of their own.
    private func cleanUp() {
        guard card.isWritable, volumes.isConnected(card.path) else { return }
        if FileSystem.exists(unfinishedFile) { try? FileSystem.remove(unfinishedFile) }
        let ours = Set(notes.songs.values.map(\.place.folded) + notes.unfinished.map(\.folded))
        func visit(_ folder: String) {
            for entry in (try? FileSystem.entries(of: card.path / folder)) ?? [] {
                if entry.isDirectory {
                    if !entry.name.hasPrefix(".") { visit(folder / entry.name) }
                } else if entry.name.hasPrefix("._") {
                    let owner = folder / String(entry.name.dropFirst(2))
                    let second = card.path / folder / entry.name
                    guard (try? OpenFile(reading: second).read(at: 0, count: 4)) == [0, 5, 0x16, 7] else { continue }
                    if ours.contains(owner.folded) || FileSystem.hasNoRemarks(card.path / owner) { try? FileSystem.remove(second) }
                }
            }
        }
        visit("")
    }

    // MARK: stopping

    /// Errors of a card that was pulled out are hard to understand, so they become one clear sentence.
    private func whileConnected<T>(_ work: () throws -> T) throws -> T {
        do { return try work() } catch let error as Refusal { throw error } catch {
            try checkConnection()
            throw error
        }
    }

    private func checkConnection() throws {
        if !volumes.isConnected(card.path) { throw Refusal(Card.unplugged) }
    }

    private func checkStop() throws {
        if stop.isSet { throw Refusal(stopText) }
        try checkConnection()
    }
}
