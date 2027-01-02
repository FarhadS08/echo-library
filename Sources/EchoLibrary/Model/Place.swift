import EchoLibraryCore
import Foundation

/// What the window can show.
enum Place: Hashable {
    case coverFlow, favorites, artists, albums, songs, removed, videos, unreadable, echo
    case folder(String)
    case artist(String)
    case album(String)

    private static let fixed: [String: Place] = [
        "coverFlow": .coverFlow, "favorites": .favorites, "artists": .artists, "albums": .albums, "songs": .songs, "removed": .removed,
        "videos": .videos, "unreadable": .unreadable, "echo": .echo,
    ]
    private static let folderMark = "folder:"

    /// The name of the place in a list.
    var id: String {
        switch self {
        case .folder(let path): Self.folderMark + path
        case .artist(let name): "artist:" + name
        case .album(let id): "album:" + id
        default: Self.fixed.first { $0.value == self }!.key
        }
    }

    /// Only places that have a row in the sidebar.
    init?(sidebarID id: String) {
        if let place = Self.fixed[id] {
            self = place
        } else if id.hasPrefix(Self.folderMark) {
            self = .folder(String(id.dropFirst(Self.folderMark.count)))
        } else {
            return nil
        }
    }
}

/// What can open above the window.
enum Panel: Equatable {
    case move([String], isPuttingBack: Bool)
    case themes(isSending: Bool)
    case card
    case problem(String)
    case confirmRemoval([String])
    case confirmTrash([String])
    case confirmEchoRemoval(EchoDrive.Kind, String)

    /// Whether the panel is about the songs or the drives of the library that is open. Then it closes with that library.
    var belongsToLibrary: Bool {
        switch self {
        case .themes, .problem: false
        default: true
        }
    }
}

/// A place that "back" returns to, with what was chosen there and the album that was in the middle of Cover Flow.
struct Step: Equatable {
    var place: Place
    var picked: Set<String> = []
    var flowPosition = 0
}

enum CardStep: Equatable {
    case looking, working
    case plan(CardPlan)
    case upToDate(CardPlan)
    case done(CardResult)
    case compared(CardComparison)
    case failed(String)
}

/// A short message at the bottom of the window that goes away by itself.
struct Notice: Equatable {
    var text: String
    var offersUndo = false
    var id = UUID()
}
