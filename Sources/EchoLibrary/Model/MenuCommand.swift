import EchoLibraryCore
import SwiftUI

/// Everything the menu bar offers.
///
/// What an item is called, when it can be used and what it does are all decided here, so that the menus only lay them out, and so that
/// the tests use the very same items as a person does.
enum MenuCommand: CaseIterable {
    case openFolder, undo, find
    case playPause, nextSong, previousSong, favorite, edit, move, delete
    case updateCard, compareCard, listen, eject
    case theme, coverFlow, back

    var shortcut: KeyboardShortcut? {
        switch self {
        case .openFolder: KeyboardShortcut("o")
        case .undo: KeyboardShortcut("z")
        case .find: KeyboardShortcut("f")
        case .nextSong: KeyboardShortcut(.rightArrow)
        case .previousSong: KeyboardShortcut(.leftArrow)
        case .favorite: KeyboardShortcut("d")
        case .edit: KeyboardShortcut("e")
        case .move: KeyboardShortcut("m", modifiers: [.command, .shift])
        case .delete: KeyboardShortcut(.delete)
        case .updateCard: KeyboardShortcut("u")
        case .listen: KeyboardShortcut("l")
        case .theme: KeyboardShortcut("t")
        case .coverFlow: KeyboardShortcut("k")
        case .back: KeyboardShortcut("[")
        case .playPause, .compareCard, .eject: nil
        }
    }
}

extension Store {
    func title(of command: MenuCommand) -> String {
        switch command {
        case .openFolder: "Open Music Folder…"
        case .undo: "Undo"
        case .find: "Find"
        case .playPause: player.isPlaying ? "Pause" : "Play"
        case .nextSong: "Next Song"
        case .previousSong: "Previous Song"
        case .favorite: areChosenStarred ? "Remove from Favorites" : "Add to Favorites"
        case .edit: "Edit"
        case .move: "Move to…"
        case .delete: "Delete"
        case .updateCard: "Update Card"
        case .compareCard: "Compare Whole Card"
        case .listen: !isOnCard ? "Listen from the Card" : lastFolder == nil ? "Choose Music Folder…" : "Back to Music Folder"
        case .eject: "Eject"
        case .theme: "Theme…"
        case .coverFlow: "Cover Flow for This List"
        case .back: "Back"
        }
    }

    /// Whether the item can be used now. While a panel is open, only the panel can be used.
    func can(_ command: MenuCommand) -> Bool {
        let isFree = phase == .ready && panel == nil
        let hasSongs = isFree && place != .removed && !chosen.isEmpty
        let canChange = hasSongs && !changeable.isEmpty && !isBusy
        return switch command {
        case .openFolder: panel == nil && !isBusy
        case .undo: isFree && content.canUndo && !isBusy
        case .find: isFree
        case .playPause: player.song != nil || !chosen.isEmpty
        case .nextSong, .previousSong: player.song != nil
        case .favorite: hasSongs && !isOnCard && !isBusy
        case .edit: hasSongs && !editable.isEmpty
        case .move, .delete: canChange
        case .updateCard, .compareCard: isFree && card != nil && !isBusy
        case .listen: isOnCard ? isFree && !isBusy : panel == nil && phase != .opening && pluggedCard != nil && !isBusy
        case .eject: isFree && !isBusy && (card != nil || echo != nil || isOnCard)
        case .theme: panel == nil
        // On the page that is Cover Flow itself there is nothing to switch, as long as nothing is searched there.
        case .coverFlow: isFree && canShowFlow && (place != .coverFlow || !search.isEmpty)
        case .back: isFree && (!trail.isEmpty || !search.isEmpty)
        }
    }

    /// Does what the item says. A key can arrive in the moment when its item has just been switched off; then nothing happens.
    func perform(_ command: MenuCommand) {
        guard can(command) else { return }
        switch command {
        case .openFolder: isChoosingFolder = true
        case .undo: undo()
        case .find: searchRequests += 1
        case .playPause: if player.song != nil { player.toggle() } else if let song = chosen.first { enter(song.id) }
        case .nextSong: player.step(1)
        case .previousSong: player.step(-1)
        case .favorite: star(chosen.map(\.id))
        case .edit: isEditing.toggle()
        case .move: panel = .move(changeable, isPuttingBack: false)
        case .delete: remove(changeable)
        case .updateCard: planCard()
        case .compareCard: compareCard()
        case .listen: if isOnCard { backToMusicFolder() } else { listenToCard() }
        case .eject: eject()
        case .theme: panel = .themes(isSending: false)
        case .coverFlow: showsCovers.toggle()
        case .back: goBack()
        }
    }

    /// Leaves the card. Somebody who never chose a music folder is asked for one.
    func backToMusicFolder() { if lastFolder == nil { isChoosingFolder = true } else { leaveCard() } }
}
