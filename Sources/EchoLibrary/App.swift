import SwiftUI

@main
struct EchoLibraryApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = makeStore()

    var body: some Scene {
        SwiftUI.Window("Echo Library", id: "main") {
            MainWindow(store: store).onAppear { delegate.store = store }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 800)
        .commands { Menus(store: store) }
    }

    /// For trying out the app without touching the real library: ECHO_LIBRARY is the folder with practice music, ECHO_DRIVES are folders that
    /// stand for connected drives, separated by colons. Such a run is silent and has settings of its own.
    private static func makeStore() -> Store {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment["ECHO_LIBRARY"], let settings = UserDefaults(suiteName: "echo-library-practice") else {
            return Store(memory: memoryFolder)
        }
        settings.removePersistentDomain(forName: "echo-library-practice")
        if !folder.isEmpty { settings.set(folder, forKey: Store.Setting.library) }
        let drives = environment["ECHO_DRIVES"]?.split(separator: ":").map(String.init) ?? []
        let store = Store(settings: settings, volumes: .only(drives))
        store.player.isMuted = true
        return store
    }
}

/// What the app remembers about a card can be read from the card again, so it is kept with the things macOS may clear away.
private var memoryFolder: String? {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first.map {
        $0.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Echo Library").path(percentEncoded: false)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var store: Store?
    /// Asks whether the app should really quit while the card is being updated.
    var wantsToQuitDuringUpdate: () -> Bool = {
        let question = NSAlert()
        question.messageText = "The card is still being updated."
        question.informativeText = "If you quit now, the update stops at a safe place. You can finish it later."
        question.addButton(withTitle: "Keep going")
        question.addButton(withTitle: "Quit")
        return question.runModal() == .alertSecondButtonReturn
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// The app never quits in the middle of a change. An update of the card stops at a safe place, everything else is finished first.
    /// The question is only asked while songs are written to the card: comparing and planning change nothing on it.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store, store.isBusy else { return .terminateNow }
        if store.isCardBusy, store.cardStep == .working, !store.isComparing, !wantsToQuitDuringUpdate() {
            store.window?.makeKeyAndOrderFront(nil)
            return .terminateCancel
        }
        store.stop()
        Task {
            while store.isBusy { try? await Task.sleep(for: .milliseconds(50)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct Menus: Commands {
    let store: Store

    var body: some Commands {
        CommandGroup(replacing: .newItem) { item(.openFolder) }
        CommandGroup(replacing: .undoRedo) { item(.undo) }
        CommandGroup(after: .textEditing) { item(.find) }
        CommandMenu("Song") {
            item(.playPause)
            item(.nextSong)
            item(.previousSong)
            Divider()
            item(.favorite)
            item(.edit)
            item(.move)
            item(.delete)
        }
        CommandMenu("Echo") {
            item(.updateCard)
            item(.compareCard)
            item(.listen)
            item(.eject)
        }
        CommandGroup(after: .toolbar) {
            item(.theme)
            item(.coverFlow)
            item(.back)
        }
    }

    private func item(_ command: MenuCommand) -> some View {
        Button(store.title(of: command)) { store.perform(command) }
            .keyboardShortcut(command.shortcut)
            .disabled(!store.can(command))
    }
}
