import EchoLibraryCore
import SwiftUI

/// Edits the details of one song or of many.
struct Editor: View {
    /// What is in the fields, and the songs that they were filled from.
    struct Draft: Equatable {
        var songs: [Song] = []
        var title = ""
        var artist = ""
        var album = ""
        var year = ""
        var cover: [UInt8]?
    }

    @Bindable var store: Store
    @State private var draft = Draft()
    @State private var isChoosingCover = false

    private var songs: [Song] { draft.songs }
    private var isOne: Bool { store.editable.count == 1 }

    var body: some View {
        let theme = store.theme
        VStack(spacing: 0) {
            HStack {
                Text(isOne ? "Edit song" : "Edit \(store.editable.count) songs")
                    .font(.inter(14.5, isBold: true))
                Spacer()
                SignButton(sign: "×", name: "Close", size: 19) { store.isEditing = false }
            }
            .padding(.leading, 14).padding(.trailing, 8).frame(height: 38).overlay(alignment: .bottom) { Line(theme: theme) }
            ScrollView { fields.padding(14) }.scrollIndicators(.never)
            Line(theme: theme)
            HStack(spacing: 8) {
                Button("Reset") { draft = Draft(store.editable) }.buttonStyle(EchoButton(theme: theme)).disabled(draft.edit.isEmpty)
                Spacer()
                Button("Save") { store.edit(songs.map(\.id), draft.edit) }
                    .keyboardShortcut("s")
                    .buttonStyle(EchoButton(theme: theme, isMain: true))
                    .disabled(draft.edit.isEmpty || store.isBusy || store.panel != nil)
            }
            .padding(12)
        }
        .background(theme[.background], ignoresSafeAreaEdges: [])
        .onAppear(perform: fill)
        .onChange(of: store.editable) { fill() }
        // What was saved is no longer typed text, also when the save is taken back later and the songs are as they were before.
        .onChange(of: store.saves) { draft = Draft(store.editable) }
        .onDisappear(perform: keep)
        .fileImporter(isPresented: $isChoosingCover, allowedContentTypes: [.image]) { if case .success(let file) = $0 { use(file) } }
    }

    private var fields: some View {
        let theme = store.theme
        return VStack(alignment: .leading, spacing: 12) {
            coverButton
            if isOne { field("Title", $draft.title, "") }
            field("Artist", $draft.artist, "Different artists")
            field("Album", $draft.album, "Different albums")
            field("Year", $draft.year, "Different years")
            labeled("Folder") {
                HStack {
                    Text(draft.common(\.folder).map(readable) ?? "Different folders")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Move to…") { store.panel = .move(songs.map(\.id), isPuttingBack: false) }
                        .buttonStyle(EchoButton(theme: theme))
                        .disabled(store.isBusy)
                }
            }
        }
    }

    private var coverButton: some View {
        Button {
            isChoosingCover = true
        } label: {
            ZStack(alignment: .bottom) {
                if let cover = draft.cover, let picture = NSImage(data: Data(cover)) {
                    Image(nsImage: picture).resizable().aspectRatio(1, contentMode: .fit)
                } else if let same = draft.common(\.details.cover?.length), same != nil || isOne {
                    Cover(source: songs.first?.cover, pixels: 600, theme: store.theme)
                } else {
                    Rectangle()
                        .fill(store.theme[.header])
                        .aspectRatio(1, contentMode: .fit)
                        .overlay {
                            Text(songs.allSatisfy { $0.cover == nil } ? "No covers" : "Different covers")
                                .foregroundStyle(store.theme[.second])
                        }
                }
                Text("Change cover")
                    .font(.inter(12.5))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                    .background(.black.opacity(0.62), ignoresSafeAreaEdges: [])
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dropDestination(for: URL.self) { files, _ in
            if let file = files.first { use(file) }
            return !files.isEmpty
        }
        .help("Choose a picture, or drop one here")
    }

    private func field(_ name: String, _ text: Binding<String>, _ hint: String) -> some View {
        labeled(name) { EntryField(theme: store.theme, name: name, text: text, hint: isOne ? "" : hint) }
    }

    private func labeled(_ name: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.inter(12)).foregroundStyle(store.theme[.second])
            content()
        }
    }

    // MARK: values

    private func fill() {
        keep()
        let songs = store.editable
        let ids = Set(songs.map(\.id))
        // The same songs can come again while the editor is open: when they are moved, or when another program touches their files.
        let kept = store.drafts.removeValue(forKey: ids) ?? (ids == Set(draft.songs.map(\.id)) ? draft : nil)
        // What was typed for these songs before is only good as long as the songs still have the same details.
        draft = kept?.songs.map(\.details) == songs.map(\.details) ? kept! : Draft(songs)
        draft.songs = songs
    }

    /// Keeps what was typed when other songs are chosen or the editor is closed.
    private func keep() {
        let ids = Set(songs.map(\.id))
        let isStillOpen = store.isEditing && ids == Set(store.editable.map(\.id))
        // A song that is not there right now was not saved: the window may show the card for a while, and then the music folder again.
        let isSaved = songs.contains { song in store.songsByID[song.id].map { $0.details != song.details } ?? false }
        if !isStillOpen, !isSaved, !draft.edit.isEmpty { store.drafts[ids] = draft }
    }

    private func use(_ file: URL) {
        let ids = songs.map(\.id)
        Task {
            let picture = await away { Covers.jpegForEcho(from: file) }
            guard ids == songs.map(\.id) else { return }
            if let picture { draft.cover = picture } else { store.report("This file is not a picture that I can use.") }
        }
    }
}

extension Editor.Draft {
    init(_ songs: [Song]) {
        self.songs = songs
        title = songs.first?.title ?? ""
        artist = common(\.details.artist) ?? ""
        album = common(\.details.album) ?? ""
        year = common(\.year) ?? ""
    }

    /// The value that all songs have, or nil when they differ.
    func common<T: Equatable>(_ value: (Song) -> T) -> T? {
        guard let first = songs.first.map(value), songs.allSatisfy({ value($0) == first }) else { return nil }
        return first
    }

    /// Only what was really changed.
    var edit: Edit {
        func changed(_ text: String, from old: String?) -> String? { text.trimmingCharacters(in: .whitespaces) == old ?? "" ? nil : text }
        return Edit(
            title: songs.count == 1 ? changed(title, from: songs[0].title) : nil, artist: changed(artist, from: common(\.details.artist)),
            album: changed(album, from: common(\.details.album)),
            year: changed(year, from: common(\.year)), cover: cover)
    }
}
