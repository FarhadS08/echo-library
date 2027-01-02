import EchoLibraryCore
import SwiftUI

/// Every list of songs, artists or albums, with Cover Flow above it when it is switched on.
struct SongsPage: View {
    @Bindable var store: Store

    var body: some View {
        GeometryReader { area in
            VStack(spacing: 0) {
                if store.showsFlow, !store.albums.isEmpty {
                    CoverFlow(albums: store.albums, theme: store.theme, isActive: store.panel == nil, position: $store.flowPosition) {
                        if let first = store.shown.first { store.player.play(first, in: store.shown) }
                    }
                    .frame(height: max(200, min(540, area.size.height * 0.6)))
                    Line(theme: store.theme)
                }
                if store.rows.isEmpty { EmptyPage(store: store) } else { list }
                ListFooter(store: store)
            }
        }
    }

    private var list: some View {
        let listID = [store.place.id, store.showsFlow ? "\(store.flowPosition)" : "", store.search].joined(separator: "\u{2}")
        return ListView(
            id: listID, name: store.title, rows: store.rows, columns: store.columns, theme: store.theme, picked: $store.picked,
            allowsSeveral: store.listKind == .songs || store.listKind == .videos, showsTitles: true,
            isDraggable: store.listKind == .songs && store.place != .removed && !store.isOnCard,
            rowHeight: store.rows.first?.showsCover == true ? 88 : 28, sorting: store.sorting,
            actions: ListActions(
                open: { store.enter($0) }, sort: { store.sort(by: $0) }, side: side,
                space: {
                    if store.player.song != nil { store.player.toggle() } else if let first = store.chosen.first { store.enter(first.id) }
                },
                delete: { if store.panel == nil, store.place != .removed, !store.isBusy { store.remove(store.changeable) } }, menu: menu)
        )
        .frame(minHeight: 150)
    }

    private func side(_ direction: Int) {
        if store.showsFlow {
            store.flip(by: direction)
        } else if direction < 0 {
            store.goBack()
        } else if store.listKind != .songs, let row = store.picked.first {
            store.enter(row)
        }
    }

    // MARK: the menu of a row

    private func menu(_ id: String) -> [MenuChoice] {
        switch store.listKind {
        case .artists, .albums: return [MenuChoice(title: "Open") { store.enter(id) }]
        case .files: return [showInFinder(store.content.root + "/" + id)]
        case .videos:
            return [
                MenuChoice(title: "Make" + (store.picked.count > 1 ? several : " song"), isEnabled: !store.isBusy) {
                    store.makeSongs(from: store.chosenVideos)
                }, .line, showInFinder(store.content.root + "/" + id),
            ]
        case .songs: return store.place == .removed ? removedMenu(id) : store.songsByID[id].map(songMenu) ?? []
        }
    }

    private func showInFinder(_ file: String) -> MenuChoice {
        MenuChoice(title: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)]) }
    }

    private var several: String { several(store.picked.count) }

    /// " 3 songs" behind an entry when more than one row is chosen. `count` is how many of them the entry is for: a chosen song that can't
    /// be edited is not one of the songs that "Edit" opens.
    private func several(_ count: Int) -> String {
        store.picked.count > 1 ? " " + counted(count > 0 ? count : store.picked.count, "song") : ""
    }

    private func removedMenu(_ id: String) -> [MenuChoice] {
        let ids = store.chosen.map(\.id)
        return [
            MenuChoice(title: "Play") { store.enter(id) }, .line,
            MenuChoice(title: "Put back" + several, isEnabled: !store.isBusy) { store.putBack(ids) },
            MenuChoice(title: "Put back into…", isEnabled: !store.isBusy) { store.panel = .move(ids, isPuttingBack: true) }, .line,
            MenuChoice(title: "Move\(several) to the Trash…", isEnabled: !store.isBusy) { store.panel = .confirmTrash(ids) },
        ]
    }

    private func songMenu(_ song: Song) -> [MenuChoice] {
        let play = MenuChoice(title: "Play") { store.enter(song.id) }
        let places = [
            MenuChoice(title: "Go to artist") { store.go(to: .artist(song.artist)) },
            MenuChoice(title: "Go to album") { store.go(to: .album(song.albumID)) },
            MenuChoice(title: "Go to folder") { store.go(to: .folder(song.folder)) }, showInFinder(song.file),
        ]
        let favorite = MenuChoice(title: store.title(of: .favorite), isEnabled: !store.isBusy) { store.star(store.chosen.map(\.id)) }
        if store.isOnCard { return [play, favorite, .line] + places }
        let canChange = !store.changeable.isEmpty && !store.isBusy
        return [
            play, favorite, .line,
            MenuChoice(title: "Edit" + several(store.editable.count), isEnabled: !store.editable.isEmpty) { store.isEditing = true },
            MenuChoice(title: "Move\(several(store.changeable.count)) to…", isEnabled: canChange) {
                store.panel = .move(store.changeable, isPuttingBack: false)
            },
            MenuChoice(title: "Delete" + several(store.changeable.count), isEnabled: canChange) { store.remove(store.changeable) }, .line,
        ] + places
    }
}

/// How much is in the list, and what can be done with the chosen songs.
struct ListFooter: View {
    @Bindable var store: Store

    var body: some View {
        HStack(spacing: 8) {
            Text(summary).font(.inter(12.5)).foregroundStyle(store.theme[.second]).lineLimit(1)
            Spacer()
            if store.listKind == .songs {
                Group {
                    if store.isOnCard { favoriteButton } else if store.place == .removed { removedButtons } else { songButtons }
                }
                .fixedSize()
            }
            if store.listKind == .videos {
                let videos = store.chosenVideos
                Button(videos.count == 1 ? "Make song" : "Make \(counted(videos.count, "song"))") { store.makeSongs(from: videos) }
                    .disabled(videos.isEmpty || store.isBusy)
                    .fixedSize()
            }
        }
        .buttonStyle(EchoButton(theme: store.theme))
        .padding(.horizontal, 12)
        .frame(height: 44)
        .overlay(alignment: .top) { Line(theme: store.theme) }
    }

    @ViewBuilder private var removedButtons: some View {
        let ids = store.chosen.map(\.id)
        Button("Move to the Trash…") { store.panel = .confirmTrash(ids) }
            .disabled(ids.isEmpty || store.isBusy)
        Button("Put back") { store.putBack(ids) }.disabled(ids.isEmpty || store.isBusy)
    }

    private var favoriteButton: some View {
        let ids = store.chosen.map(\.id)
        return Button(store.areChosenStarred ? "★ Favorite" : "☆ Favorite") { store.star(ids) }
            .disabled(ids.isEmpty || store.isBusy)
    }

    @ViewBuilder private var songButtons: some View {
        let canChange = !store.changeable.isEmpty && !store.isBusy
        favoriteButton
        Button("Edit") { store.isEditing.toggle() }.disabled(store.editable.isEmpty)
        Button("Move to…") { store.panel = .move(store.changeable, isPuttingBack: false) }
            .disabled(!canChange)
        Button("Delete") { store.remove(store.changeable) }.disabled(!canChange)
    }

    private var summary: String {
        if store.rows.isEmpty { return "" }
        switch store.listKind {
        case .artists: return counted(store.rows.count, "artist")
        case .albums: return counted(store.rows.count, "album")
        case .files:
            return counted(store.rows.count, "file")
                + (store.isOnCard ? "" : ". Echo Library leaves them where they are and doesn't copy them to the card.")
        case .videos:
            if store.isBusy, let progress = store.progress {
                return progress.text + (progress.part.map { ", \(Int($0 * 100))%" } ?? "")
            }
            return counted(store.rows.count, "video") + ". The Echo plays only sound. Make a song from it, and the video stays as it is."
        case .songs: break
        }
        let chosen = store.chosen
        let songs = chosen.isEmpty ? store.shown : chosen
        let seconds = songs.reduce(0) { $0 + $1.seconds }
        let minutes = seconds / 60
        let size = fileSize(songs.reduce(0) { $0 + $1.size })
        let time = minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : minutes > 0 ? "\(minutes) min" : "\(seconds) s"
        let sum = "\(time), \(size)"
        if chosen.isEmpty {
            return "\(counted(songs.count, "song")), \(sum)"
                + (store.place == .removed ? ". They stay on the drive until you move them to the Trash." : "")
        }
        let locked = store.isOnCard ? 0 : chosen.filter(\.isLocked).count
        let fixed = store.place == .removed ? 0 : chosen.filter { !$0.isLocked && !$0.isEditable }.count
        return "\(chosen.count.formatted()) of \(store.shown.count.formatted()) selected, \(sum)"
            + limit("locked", locked) + limit("can't be edited", fixed)
    }

    /// "locked" when it is true for all chosen songs, "3 locked" when it is true for some of them.
    private func limit(_ text: String, _ count: Int) -> String {
        count == 0 ? "" : count == store.chosen.count ? ", \(text)" : ", \(count.formatted()) \(text)"
    }
}

struct EmptyPage: View {
    var store: Store

    var body: some View {
        VStack(spacing: 8) {
            Text(text.title).font(.inter(17, isBold: true))
            Text(text.hint).foregroundStyle(store.theme[.second])
        }
        .multilineTextAlignment(.center)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var text: (title: String, hint: String) {
        if !store.search.isEmpty { return ("Nothing found for “\(store.search)”", "Try fewer letters. Accents don't matter.") }
        if store.isOnCard {
            return store.place == .favorites
                ? ("No favorites on the card", "Choose a song and press ☆ Favorite, or add it to Favorite Tracks on the Echo.")
                : ("No songs here", store.songs.isEmpty ? "There is no music on this card yet." : "")
        }
        switch store.place {
        case .favorites:
            return (
                "No favorites yet",
                "Choose a song and press ☆ Favorite. A connected card gets it at once, otherwise with the next card update."
            )
        case .removed: return ("Nothing removed", "Songs you delete wait here, and you can put them back.")
        default:
            return (
                "No songs here",
                store.songs.isEmpty ? "Put music into the folder “\(store.content.root.fileName)”, and it shows up here." : ""
            )
        }
    }
}
