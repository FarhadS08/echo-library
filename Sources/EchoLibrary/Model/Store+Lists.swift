import EchoLibraryCore
import Foundation

/// Building the lists of the window from the library.
extension Store {
    enum ListKind { case artists, albums, songs, files, videos }

    var listKind: ListKind {
        if !search.isEmpty { return .songs }
        switch place {
        case .artists: return .artists
        case .albums: return showsFlow ? .songs : .albums
        case .unreadable: return .files
        case .videos: return .videos
        default: return .songs
        }
    }

    /// Whether Cover Flow makes sense for the current list.
    var canShowFlow: Bool {
        if !search.isEmpty { return true }
        switch place {
        case .artists, .removed, .videos, .unreadable, .echo, .album: return false
        default: return true
        }
    }
    var showsFlow: Bool { place == .coverFlow && search.isEmpty || showsCovers && canShowFlow }

    var title: String {
        if !search.isEmpty { return "Search" }
        switch place {
        case .coverFlow: return "Cover Flow"
        case .favorites: return "Favorites"
        case .artists: return "Artists"
        case .albums: return "Albums"
        case .songs: return "Songs"
        case .removed: return "Removed"
        case .videos: return "Videos"
        case .unreadable: return "Can't be read"
        case .echo: return "Echo"
        case .folder(let path): return readable(folder: path)
        case .artist(let name): return name
        case .album(let id): return Album.name(of: id)
        }
    }

    // MARK: new content

    /// The order of every list of songs that isn't sorted by a column.
    private static func isInOrder(_ a: Song, _ b: Song) -> Bool {
        isBefore(a.artist, b.artist) ?? isBefore(a.album, b.album) ?? isBefore(a.trackOrder, b.trackOrder) ?? isBefore(a.title, b.title)
            ?? isBefore(a.path, b.path) ?? false
    }

    func show(_ new: Engine.Snapshot) {
        content = new
        songsByPath = new.songs.sorted { isBefore($0.path, $1.path) ?? false }
        songs = new.songs.sorted(by: Self.isInOrder)
        // The newest on top. Songs that were removed together have the same time, and they stay in their usual order.
        removed = new.removed.sorted {
            let (first, second) = ($0.removed ?? .distantPast, $1.removed ?? .distantPast)
            return first == second ? Self.isInOrder($0, $1) : first > second
        }
        songsByID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        starred = Set(new.connections.stars)
        searchTexts = Dictionary(
            (songs + removed).map { ($0.id, searchForm("\($0.title) \($0.artist) \($0.album) \($0.year) \($0.path)")) },
            uniquingKeysWith: { first, _ in first })
        // A removed song can be listened to as well. It goes on until it is put back or thrown away.
        player.update(player.song?.removed == nil ? songsByID : songsByID.merging(removed.map { ($0.id, $0) }) { first, _ in first })
        rebuild()
        leaveEmptyFolder()
    }

    func show(_ new: Engine.Connections) {
        content.connections = new
        let stars = Set(new.stars)
        let isSame = stars == starred
        starred = stars
        if isSame { buildSidebar() } else { rebuild() }
    }

    /// The last song of a folder was moved or deleted: go to the folder around it.
    private func leaveEmptyFolder() {
        // The same goes for the page of the files that can't be read, when the last one was repaired or taken away.
        if place == .unreadable, content.skipped.isEmpty, search.isEmpty { return jump(to: .coverFlow) }
        if place == .videos, content.videos.isEmpty, search.isEmpty { return jump(to: .coverFlow) }
        guard case .folder(let path) = place, placeSongs.isEmpty, search.isEmpty else { return }
        go(
            to: path.isEmpty || songs.isEmpty ? .coverFlow : path.contains("/") ? .folder(path.parentFolder) : .coverFlow,
            remembering: false)
        leaveEmptyFolder()
    }

    /// Shows a list from its beginning.
    func startList() {
        picked = []
        flowPosition = 0
        buildSidebar()
        collectSongs()
        buildRows()
    }

    /// Shows the same list with new content. The chosen songs stay chosen, and in Cover Flow their album stays in the middle, wherever it is
    /// sorted now.
    private func rebuild() {
        let before = (picked: picked, chosen: chosen.first?.id, shown: shown.map(\.id))
        let album = showsFlow && albums.indices.contains(flowPosition) ? albums[flowPosition].id : nil
        buildSidebar()
        collectSongs()
        if let album {
            let newAlbum = Dictionary(placeSongs.map { ($0.id, $0.albumID) }, uniquingKeysWith: { first, _ in first })
            let wanted: [String?] = [before.chosen.flatMap { newAlbum[$0] }, album] + before.shown.map { newAlbum[$0] }
            let positions = Dictionary(uniqueKeysWithValues: albums.enumerated().map { ($1.id, $0) })
            if let position = wanted.lazy.compactMap({ $0.flatMap { positions[$0] } }).first { flowPosition = position }
        }
        picked = before.picked
        buildRows()
    }

    // MARK: the sidebar

    func unfold(around path: String) {
        var parents: Set<String> = []
        var parent = path.parentFolder
        while !parent.isEmpty {
            parents.insert(parent)
            parent = parent.parentFolder
        }
        if !parents.isSubset(of: unfolded) { unfolded.formUnion(parents) }
    }

    /// The folders that songs can be moved to: every folder with songs that may be moved, the folders around those, and last the place
    /// outside of all folders.
    var folders: [String] {
        var all: Set<String> = []
        for song in songs where !song.isLocked {
            var folder = song.folder
            while !folder.isEmpty, all.insert(folder).inserted { folder = folder.parentFolder }
        }
        return all.sorted { isBefore($0, $1) ?? false } + [""]
    }

    /// The row of the sidebar that the current list belongs to. Inside a folder that is folded shut, it is that folder.
    var sidebarPlace: Place {
        let start = trail.first?.place ?? place
        guard Place(sidebarID: start.id) != nil else {
            if case .artist = start { return .artists }
            return .albums
        }
        guard case .folder(var path) = start else { return start }
        while path.contains("/"), !sidebar.contains(where: { $0.id == Place.folder(path).id }) { path = path.parentFolder }
        return .folder(path)
    }

    func buildSidebar() {
        func row(_ place: Place, _ name: String, _ count: Int?) -> ListRow {
            ListRow(id: place.id, cells: [name, count?.formatted() ?? ""])
        }
        var new = [
            row(.coverFlow, "Cover Flow", nil), row(.favorites, "Favorites", starred.count),
            row(.artists, "Artists", Set(songs.map(\.artist)).count),
            row(.albums, "Albums", Set(songs.map(\.albumID)).count), row(.songs, "Songs", songs.count),
        ]
        // A card has nothing that was removed, and it is the Echo already.
        if !isOnCard { new.append(row(.removed, "Removed", removed.count)) }
        if !content.videos.isEmpty { new.append(row(.videos, "Videos", content.videos.count)) }
        if !content.skipped.isEmpty { new.append(row(.unreadable, "Can't be read", content.skipped.count)) }
        if !isOnCard { new.append(ListRow(id: Place.echo.id, cells: ["Echo", echo != nil || card != nil ? "●" : ""])) }
        let fixedRows = new.count

        var counts: [String: Int] = [:]
        var inside: [String: Set<String>] = [:]
        for song in songs {
            var folder = song.folder
            counts[folder, default: 0] += 1
            while !folder.isEmpty {
                let parent = folder.parentFolder
                inside[parent, default: []].insert(folder)
                if !parent.isEmpty { counts[parent, default: 0] += 1 }
                folder = parent
            }
        }
        func add(_ folder: String, level: Int) {
            var line = row(.folder(folder), folder.isEmpty ? readable(folder: "") : folder.fileName, counts[folder])
            line.level = level
            line.hasLineAbove = new.count == fixedRows
            let children = folder.isEmpty ? [] : inside[folder, default: []].sorted { isBefore($0, $1) ?? false }
            if !children.isEmpty { line.isUnfolded = unfolded.contains(folder) }
            new.append(line)
            if line.isUnfolded == true { for child in children { add(child, level: level + 1) } }
        }
        for top in inside["", default: []].sorted(by: { isBefore($0, $1) ?? false }) { add(top, level: 0) }
        if counts[""] != nil { add("", level: 0) }
        if new != sidebar { sidebar = new }
    }

    // MARK: the songs of the current place

    private func collectSongs() {
        if !search.isEmpty {
            let words = searchForm(search).split(separator: " ")
            placeSongs = (place == .removed ? removed : songs).filter { song in
                let text = searchTexts[song.id] ?? ""
                return words.allSatisfy { text.contains($0) }
            }
        } else {
            switch place {
            case .coverFlow, .songs, .albums, .artists: placeSongs = songs
            case .favorites: placeSongs = content.connections.stars.compactMap { songsByID[$0] }
            case .removed: placeSongs = removed
            case .echo, .videos, .unreadable: placeSongs = []
            case .folder(""): placeSongs = songsByPath.filter { $0.folder.isEmpty }
            case .folder(let path): placeSongs = songsByPath.filter { $0.folder == path || $0.folder.hasPrefix(path + "/") }
            case .artist(let name): placeSongs = songs.filter { $0.artist == name }
            case .album(let id):
                placeSongs = songs.filter { $0.albumID == id }.sorted {
                    isBefore($0.trackOrder, $1.trackOrder) ?? isBefore($0.title, $1.title) ?? false
                }
            }
        }
        var position: [String: Int] = [:]
        var found: [Album] = []
        for song in placeSongs {
            if let i = position[song.albumID] {
                found[i].songCount += 1
                if found[i].cover == nil { found[i].cover = song.cover }
            } else {
                position[song.albumID] = found.count
                found.append(Album(id: song.albumID, name: song.album, artist: song.albumArtist, cover: song.cover, songCount: 1))
            }
        }
        if place == .albums, search.isEmpty { found.sort { isBefore($0.name, $1.name) ?? isBefore($0.artist, $1.artist) ?? false } }
        albums = found
        flowPosition = max(0, min(flowPosition, found.count - 1))
    }

    // MARK: rows

    /// The first click on a column sorts up, the second one down, the third one brings the first order back.
    func sort(by column: String) {
        sorting = sorting?.column != column ? (column, true) : sorting!.isUp ? (column, false) : nil
        buildRows()
    }

    func buildRows() {
        shown = []
        switch listKind {
        case .artists: buildArtists()
        case .albums: buildAlbums()
        case .songs: buildSongs()
        case .files:
            columns = [
                ListColumn(id: "file", title: "File", weight: 5), ListColumn(id: "reason", title: "Reason", weight: 4, role: .second),
            ]
            var files = content.skipped  // in the order of their paths
            if sorting?.column == "reason" { files = files.stableSorted { isBefore($0.reason, $1.reason) ?? false } }
            rows = turned(files).map { ListRow(id: $0.path, cells: [$0.path, $0.reason.prefix(1).uppercased() + $0.reason.dropFirst()]) }
        case .videos:
            columns = [
                ListColumn(id: "file", title: "File", weight: 1),
                ListColumn(id: "size", title: "Size", width: 110, isRight: true, role: .second),
            ]
            var videos = content.videos  // in the order of their paths
            if sorting?.column == "size" { videos = videos.stableSorted { $0.size < $1.size } }
            rows = turned(videos).map { ListRow(id: $0.path, cells: [$0.path, fileSize($0.size)]) }
        }
        let there = Set(rows.map(\.id))
        if !picked.isSubset(of: there) { picked.formIntersection(there) }
    }

    private func turned<T>(_ list: [T]) -> [T] { sorting?.isUp == false ? list.reversed() : list }

    private func buildArtists() {
        var counts: [String: Int] = [:]
        for song in placeSongs { counts[song.artist, default: 0] += 1 }
        var names = counts.keys.sorted { isBefore($0, $1) ?? false }
        if sorting?.column == "songs" { names = names.stableSorted { counts[$0]! < counts[$1]! } }
        columns = [
            ListColumn(id: "artist", title: "Artist", weight: 1),
            ListColumn(id: "songs", title: "Songs", width: 110, isRight: true, role: .second),
        ]
        rows = turned(names).map { ListRow(id: $0, cells: [$0, counts[$0]!.formatted()], opens: true) }
    }

    private func buildAlbums() {
        var list = albums
        if sorting?.column == "artist" { list.sort { isBefore($0.artist, $1.artist) ?? isBefore($0.name, $1.name) ?? false } }
        if sorting?.column == "songs" { list = list.stableSorted { $0.songCount < $1.songCount } }
        columns = [
            ListColumn(id: "album", title: "Album", weight: 5), ListColumn(id: "artist", title: "Artist", weight: 4, role: .second),
            ListColumn(id: "songs", title: "Songs", width: 90, isRight: true, role: .second),
        ]
        rows = turned(list).map {
            ListRow(id: $0.id, cells: [$0.name, $0.artist, $0.songCount.formatted()], cover: $0.cover, showsCover: true, opens: true)
        }
    }

    private func buildSongs() {
        var list = placeSongs
        if showsFlow, albums.indices.contains(flowPosition) {
            let id = albums[flowPosition].id
            list = list.filter { $0.albumID == id }.sorted {
                isBefore($0.trackOrder, $1.trackOrder) ?? isBefore($0.title, $1.title) ?? false
            }
        }
        // An order belongs to a column. A list without that column has its usual order.
        if let column = sorting?.column, !songColumns(for: list).contains(where: { $0.id == column }) { sorting = nil }
        switch sorting?.column {
        case "title": list.sort { isBefore($0.title, $1.title) ?? false }
        case "artist": list.sort { isBefore($0.artist, $1.artist) ?? isBefore($0.title, $1.title) ?? false }
        case "album": list.sort { isBefore($0.album, $1.album) ?? isBefore($0.trackOrder, $1.trackOrder) ?? false }
        case "folder": list.sort { isBefore($0.path, $1.path) ?? false }
        case "year": list.sort { $0.year != $1.year ? $0.year < $1.year : isBefore($0.title, $1.title) ?? false }
        case "time": list = list.stableSorted { $0.seconds < $1.seconds }
        default: break
        }
        shown = turned(list)
        columns = songColumns(for: shown)
        rows = shown.map { song in
            ListRow(
                id: song.id, cells: columns.map { cell(song, $0.id) }, cover: song.cover, showsCover: !showsFlow,
                isQuiet: song.isLocked && !isOnCard,
                mark: starred.contains(song.id) ? "★" : nil)
        }
    }

    /// Columns that would say the same in every row are left out.
    private func songColumns(for list: [Song]) -> [ListColumn] {
        var isOneAlbum = showsFlow
        var isOneArtist = false
        var isOneFolder = false
        if search.isEmpty {
            switch place {
            case .album: isOneAlbum = true
            case .artist: isOneArtist = true
            case .folder: isOneFolder = Set(list.map(\.folder)).count < 2
            default: break
            }
        }
        if isOneAlbum { isOneArtist = Set(list.map(\.artist)).count < 2 }
        var new = [ListColumn(id: "title", title: "Title", weight: 5)]
        if !isOneArtist { new.append(ListColumn(id: "artist", title: "Artist", weight: 3.4, role: .second)) }
        if !isOneAlbum { new.append(ListColumn(id: "album", title: "Album", weight: 3, role: .second)) }
        if !isOneFolder { new.append(ListColumn(id: "folder", title: "Folder", weight: 2.6, role: .second)) }
        return new + [
            ListColumn(id: "year", title: "Year", width: 58, role: .second),
            ListColumn(id: "time", title: "Time", width: 76, isRight: true, role: .second),
        ]
    }

    private func cell(_ song: Song, _ column: String) -> String {
        switch column {
        case "title": song.title
        case "artist": song.artist
        case "album": song.album
        case "folder": song.folder.isEmpty ? "" : readable(folder: song.folder)
        case "year": String(song.year.prefix(4))
        default: song.seconds > 0 ? clock(song.seconds) : ""
        }
    }
}

extension Array {
    /// Songs that are equal keep their order. Swift's own `sort` doesn't promise that.
    fileprivate func stableSorted(_ areInOrder: (Element, Element) -> Bool) -> [Element] {
        enumerated().sorted { areInOrder($0.element, $1.element) || !areInOrder($1.element, $0.element) && $0.offset < $1.offset }.map(
            \.element)
    }
}
