import EchoLibraryCore
import Foundation

/// Listening straight from the Echo's card, when the music folder is somewhere else or there is none.
///
/// The window then shows the card the way it shows a library. There is no `Engine` behind it, so nothing can be changed.
extension Store {
    /// The music folder that the app goes back to.
    var lastFolder: String? { folder ?? settings.string(forKey: Setting.library) }

    func lookForCard() {
        let volumes = volumes
        Task { pluggedCard = await away { Card.find(volumes) } }
    }

    /// Shows the songs on the card and plays them from there. The music folder stays the one it was, for the way back.
    func listenToCard() {
        guard phase != .opening, !isBusy else { return }
        phase = .opening
        isReadingCard = true
        progress = nil
        panel = nil
        let old = engine
        engine = nil
        clear()
        let (volumes, memory, stop) = (volumes, memory, StopSignal())
        cardStop = stop
        let onProgress: @Sendable (WorkProgress) -> Void = { [weak self] step in
            Task { @MainActor in if self?.isReadingCard == true { self?.progress = step } }
        }
        Task {
            await old?.close()
            let result = await away {
                Result { try CardMusic.read(volumes: volumes, memory: memory, stop: stop, onProgress: onProgress) }
            }
            isReadingCard = false
            progress = nil
            switch result {
            // "Cancel" may come when the last song has just been read.
            case .success(let (card, content)) where !stop.isSet:
                listeningCard = card
                phase = .ready
                show(content)
            case .success, .failure(is CancellationError):
                phase = .welcome
                if nextFolder == nil { openLastFolder() }
            case .failure(let error): phase = .closed(error.localizedDescription)
            }
            if let next = nextFolder {
                nextFolder = nil
                open(next)
            }
        }
    }

    /// Goes back to the music folder, or to the page that says where it is. While the card is still being read, this gives up reading.
    func leaveCard() {
        if isReadingCard { cardStop.isSet = true }
        guard isOnCard else { return }
        clear()
        openLastFolder()
    }

    func leaveIfUnplugged(_ card: Card) {
        let volumes = volumes
        Task { if await !away({ volumes.isConnected(card.path) }), listeningCard?.path == card.path { leaveCard() } }
    }

    /// While listening from the card, a star goes straight into the Echo's own list of favorites.
    func star(_ ids: [String], _ isStarred: Bool, on card: Card) {
        let (volumes, songs) = (volumes, content.songs)
        runningTasks += 1
        Task {
            let result = await away { Result { try CardMusic.star(ids, isStarred, on: card, songs: songs, volumes: volumes) } }
            runningTasks -= 1
            guard listeningCard?.path == card.path else { return }
            switch result {
            case .success(let stars):
                var new = content.connections
                new.stars = stars
                show(new)
            case .failure(let error): report(error.localizedDescription)
            }
        }
    }

    /// The player lets go of the card first, because a drive that is in use can't be ejected.
    func eject(_ card: Card) {
        player.stop()
        let volumes = volumes
        runningTasks += 1
        Task {
            let result = await away { Result { try CardMusic.eject(card, volumes: volumes) } }
            runningTasks -= 1
            switch result {
            case .success(let (ejected, isLast)):
                if listeningCard?.path == card.path { leaveCard() }
                lookForCard()
                sayEjected(ejected, isLast: isLast)
            case .failure(let error): report(error.localizedDescription)
            }
        }
    }
}
