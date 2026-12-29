import Foundation
import Testing

@testable import EchoLibraryCore

/// A music folder or a card can come from somebody else. Notes and links in it must not lead the app to files outside of it.
@Suite struct SafetyTests {
    let folder = TemporaryFolder()
    var root: String { folder.path / "Music" }
    var notes: String { root / ".echo-library" }
    var outside: String { folder.path / "Outside" }

    private func open() throws -> Library {
        let library = try Library(root)
        try library.scan()
        return library
    }

    /// Leaves the journal of a move that was interrupted before its first song, with other places written into it.
    private func prepareJournal(to place: (String) -> String) throws {
        makeSong(root / "A/one.mp3", "One", "A")
        let library = try open()
        DiskTrouble.$current.withValue(DiskTrouble(.powerCut, after: 3)) { try? library.move(Array(library.songs.keys), to: "B") }
        let journal = notes / "change.json"
        var note = try #require(try JSONSerialization.jsonObject(with: Data(read(journal))) as? [String: Any])
        var change = try #require(note["change"] as? [String: Any])
        var steps = try #require(change["steps"] as? [[String: Any]])
        #expect(steps.count == 1 && steps[0]["to"] as? String == "B/one.mp3")
        steps[0]["to"] = place("one.mp3")
        change["steps"] = steps
        note["change"] = change
        try JSONSerialization.data(withJSONObject: note).write(to: URL(fileURLWithPath: journal))
    }

    private func everything(below top: String) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: top)) ?? []).filter { !$0.hasPrefix("Music/.echo-library") }.sorted()
    }

    @Test(arguments: [
        "../Outside/", "../", "/tmp/echo-library-safety-test-", "B/../../Outside/", "./B/", "B//", "../\u{301}x/../Outside/", "B\0/",
    ])
    func aPreparedJournalMovesNothingOutOfTheFolder(_ place: String) throws {
        try FileSystem.makeFolder(outside)
        try prepareJournal { place + $0 }
        let before = everything(below: folder.path)
        let library = try open()
        #expect(everything(below: folder.path) == before, "nothing was moved")
        #expect(!FileSystem.exists("/tmp/echo-library-safety-test-one.mp3"))
        #expect(library.songs.values.map(\.path) == ["A/one.mp3"])
        #expect(!FileSystem.exists(notes / "change.json"), "the journal is not tried again and again")
        try library.move(Array(library.songs.keys), to: "B")
        #expect(library.songs.values.map(\.path) == ["B/one.mp3"], "the library works as before")
    }

    /// A folder inside the music folder can be a link to somewhere else.
    @Test func aPreparedJournalDoesNotFollowLinkedFolders() throws {
        try FileSystem.makeFolder(outside)
        try prepareJournal { "Link/" + $0 }
        #expect(symlink(outside, root / "Link") == 0)
        let library = try open()
        #expect(everything(below: outside).isEmpty)
        #expect(library.songs.values.map(\.path) == ["A/one.mp3"])
    }

    /// Moving songs into a folder that is a link to somewhere else is refused, with a sentence that says why.
    @Test func songsAreNotMovedThroughALinkedFolder() throws {
        makeSong(root / "A/one.mp3", "One", "A")
        let library = try open()
        try FileSystem.makeFolder(outside)
        #expect(symlink(outside, root / "Link") == 0)
        #expect(throws: Refusal("Link is a link to another folder, so songs can't be moved there.")) {
            try library.move(Array(library.songs.keys), to: "Link")
        }
        #expect(everything(below: outside).isEmpty && FileSystem.exists(root / "A/one.mp3"))
        #expect(!FileSystem.exists(notes / "change.json"))
        try library.move(Array(library.songs.keys), to: "B")
        #expect(library.songs.values.map(\.path) == ["B/one.mp3"])
    }

    /// The note about a song that was being written says which bytes to put back. It must not be able to name any file of the Mac.
    @Test(arguments: ["../victim.txt", "Link/victim.txt", "A/../../victim.txt"])
    func aPreparedRepairNoteChangesNothingOutside(_ place: String) throws {
        makeSong(root / "A/one.mp3", "One", "A")
        _ = try open()
        try FileSystem.makeFolder(outside)
        #expect(symlink(folder.path, root / "Link") == 0)
        let victim = folder.path / "victim.txt"
        let words = Array("NEW! and the rest of a file that is not a song".utf8)
        try FileSystem.save([(victim, words)])
        let note: [String: Any] = [
            "path": place, "size": words.count,
            "parts": [["offset": 0, "old": Data("OLD!".utf8).base64EncodedString(), "new": Data("NEW!".utf8).base64EncodedString()]],
        ]
        try JSONSerialization.data(withJSONObject: note).write(to: URL(fileURLWithPath: notes / "pending.json"))
        let library = try open()
        #expect(read(victim) == words)
        #expect(library.songs.count == 1)
    }

    /// Parts that don't fit the file are refused, also for a song of the library itself.
    @Test(arguments: [(-4, "OLD!", "NEW!", 0), (0, "OLD!!", "NEW!", 0), (1 << 40, "OLD!", "NEW!", 0), (Int.max, "OLD!", "NEW!", Int.min)])
    func aRepairNoteThatDoesNotFitIsLeftAlone(_ offset: Int, _ old: String, _ new: String, _ size: Int) throws {
        makeSong(root / "A/one.mp3", "One", "A")
        _ = try open()
        let song = root / "A/one.mp3"
        let before = read(song)
        let note: [String: Any] = [
            "path": "A/one.mp3", "size": size == 0 ? before.count : size,
            "parts": [["offset": offset, "old": Data(old.utf8).base64EncodedString(), "new": Data(new.utf8).base64EncodedString()]],
        ]
        try JSONSerialization.data(withJSONObject: note).write(to: URL(fileURLWithPath: notes / "pending.json"))
        let library = try open()
        #expect(read(song) == before && library.songs.count == 1)
    }

    /// The app tidies up in its own notes. Notes that are links would make it tidy up somewhere else.
    @Test(arguments: ["", "change", "cards"]) func notesThatAreLinksAreNotUsed(_ name: String) throws {
        makeSong(root / "A/one.mp3", "One", "A")
        if !name.isEmpty { _ = try open() }
        try FileSystem.makeFolder(outside / "deeper")
        try FileSystem.save([(outside / "1.json", [1]), (outside / "deeper/kept.txt", [2])])
        let before = everything(below: outside)
        #expect(symlink(outside, name.isEmpty ? notes : notes / name) == 0)
        #expect(throws: Refusal(Library.linkedNotes)) { try open() }
        #expect(everything(below: outside) == before)
    }

    /// A link where the app is about to write a file is taken away, not followed.
    @Test func writingNeverGoesThroughALink() throws {
        try FileSystem.makeFolder(root)
        let victim = folder.path / "victim.txt"
        let words = Array("somebody's own file".utf8)
        try FileSystem.save([(victim, words)])

        let link = root / "new file"
        #expect(symlink(victim, link) == 0)
        try OpenFile(creating: link).write([1, 2, 3], at: 0)
        #expect(read(victim) == words && read(link) == [1, 2, 3] && !FileSystem.isLink(link))

        #expect(unlink(link) == 0 && symlink(victim, link) == 0)
        #expect(throws: (any Error).self) { try OpenFile(updating: link) }
        #expect(read(victim) == words)

        // Files are saved under another name first. A link with that name is in nobody's way.
        let saved = root / "saved.json"
        #expect(symlink(victim, saved + ".part") == 0)
        try FileSystem.save([(saved, [4, 5, 6])])
        #expect(read(victim) == words && read(saved) == [4, 5, 6])

        // A link that leads nowhere is still a link.
        let nowhere = root / "nowhere"
        #expect(symlink(folder.path / "not there", nowhere) == 0)
        try OpenFile(creating: nowhere).write([7], at: 0)
        #expect(!FileSystem.exists(folder.path / "not there") && read(nowhere) == [7])
    }
}
