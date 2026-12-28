import Foundation

/// What has to happen on the card so that it has the same songs as the library.
public struct CardPlan: Equatable, Sendable {
    public struct Move: Equatable, Sendable {
        public var id: String
        public var from: String
    }

    /// The card this plan was made for: its number and its name.
    public var card = ""
    public var name = ""

    /// Songs that are copied completely.
    public var copy: [String] = []
    /// Those of them that the card already has in an older version.
    public var again: Set<String> = []
    /// Songs whose sound is already there. Only the details around it are written.
    public var patch: [String] = []
    public var move: [Move] = []
    /// Files that are taken off the card, because their songs were removed or replaced in the library.
    public var remove: [String] = []
    /// Files that somebody else has put there and that are replaced by the same song of the library.
    public var replace: [String] = []
    /// Songs on the card that the library doesn't know. They stay unless the person decides otherwise.
    public var others: [String] = []
    public var favorites = false
    /// Playlists of the person with songs that get another place.
    public var lists = 0

    /// How much is copied, and how much room there has to be for it on the card.
    public var bytes = 0
    var room = 0
    /// How much room the copies take in the end.
    var growth = 0
    /// Songs that were already there when the app saw the card for the first time. Only parts of them were compared, because that is quick.
    public var sampled = 0

    public var count: Int { copy.count + patch.count + move.count + remove.count + lists + (favorites ? 1 : 0) }
}

public struct CardResult: Equatable, Sendable {
    public var songs: Int
    public var checked: Int
    public var sampled: Int
    /// macOS checked the file system of the card, too.
    public var isDiskChecked: Bool
    public var others: [String]
}

public struct CardComparison: Equatable, Sendable {
    public var compared: Int
    public var different: [String]
    public var others: [String]
}

/// Set from another thread when the person presses Stop.
public final class StopSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    public init() {}
    public var isSet: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
