// Transplant for the Mac: a library of Windows and Mac games. Add a game's folder, give it a cover, choose its settings, and build it.
//   TRANSPLANT_DEMO=1: made-up games (Demo.swift). Nothing is read, built or saved
import SwiftUI

final class Delegate: NSObject, NSApplicationDelegate {
    @MainActor static let library = Library()
    func application(_ app: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL { Task { @MainActor in await Delegate.library.add(url) } }
    }
#if SNAPSHOT
    func applicationDidFinishLaunching(_ n: Notification) { Task { @MainActor in await Snapshot.run(Delegate.library) } }
#else
    func applicationDidFinishLaunching(_ n: Notification) { if !Demo.on { Nearby.shared.restore() }; Updates.shared.start(); Task { @MainActor in await ThisMac.shared.look() } }
#endif
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        let busy = Delegate.library.ports.filter { $0.building && $0.outside == nil && !Demo.on }      // one from outside goes on without the app
        let phone = PhoneApp.shared.making && !Demo.on
        if let job = Nearby.shared.job, !job.over, job.phase != .paused, !Demo.on {
            let ask = NSAlert()
            ask.messageText = "Quit while sending \(job.title) to \(job.device.name)?"
            ask.informativeText = "It goes on from the same place when you open Transplant again."
            ask.addButton(withTitle: "Keep Sending"); ask.addButton(withTitle: "Quit")
            guard ask.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        if let job = Mover.shared.now, !Demo.on {
            let ask = NSAlert()
            if case .move = job.work { ask.messageText = "Stop moving the files of \(job.port.title)?" } else { ask.messageText = "Quit while Transplant works on the files of \(job.port.title)?" }
            ask.informativeText = "The game stays whole as it is, and anything unfinished is removed."
            ask.addButton(withTitle: "Go On"); ask.addButton(withTitle: "Stop and Quit")
            guard ask.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            Mover.shared.stop()
        }
        if SharedFolder.shared.moving {
            let ask = NSAlert()
            ask.messageText = "Stop moving your Transplant folder?"
            ask.informativeText = "It stays whole where it is now, and the unfinished copy is removed."
            ask.addButton(withTitle: "Go On"); ask.addButton(withTitle: "Stop and Quit")
            guard ask.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            SharedFolder.shared.stopMoving()
        }
        let waiting = Demo.on ? 0 : BuildQueue.shared.waiting.count
        guard phone || !busy.isEmpty || waiting > 0 else { return .terminateNow }
        let ask = NSAlert()
        ask.messageText = busy.isEmpty && !phone ? "Quit and empty the build queue?" : "Stop building \(busy.first?.title ?? "Transplant for iPhone and iPad")?"
        ask.informativeText = (busy.isEmpty && !phone ? "" : "Finished parts are kept, so the next build continues from there.") + (waiting == 0 ? "" : " \(waiting == 1 ? "One build that is" : "\(waiting) builds that are") waiting will not be made.")
        ask.addButton(withTitle: "Keep Building"); ask.addButton(withTitle: "Stop and Quit")
        guard ask.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        BuildQueue.shared.clear()
        busy.forEach { $0.stop() }
        if phone { PhoneApp.shared.stop() }
        return .terminateNow
    }
}

@main struct TransplantApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    /// An update asks the new app for its version before it takes this one's place, to see that it starts.
    init() {
        if CommandLine.arguments.contains("--version") { print(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""); exit(0) }
    }
    var body: some Scene {
        Window("Transplant", id: "main") { Main(library: Delegate.library).frame(minWidth: 720, minHeight: 500) }
            .defaultSize(width: 1080, height: 760)
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("Add Game…") { Delegate.library.choose() }.keyboardShortcut("o")
                    Button("Add Builds…") { Delegate.library.addingBuilds = true }.disabled(Delegate.library.ports.isEmpty)
                    Divider()
                    Button("Get Transplant for iPhone and iPad…") { Delegate.library.gettingApp = true }
                    Divider()
                    Button("Check This Mac…") { ThisMac.shared.asking = true }
                }
                CommandGroup(replacing: .appInfo) { About(); Button("Check for Updates…") { Updates.shared.check() } }
                CommandGroup(replacing: .help) { HelpCommands() }
                CommandGroup(after: .textEditing) {
                    Button("Find Game") { findGame() }.keyboardShortcut("f")
                }
                CommandGroup(before: .toolbar) {
                    Button("Devices") { let n = Nearby.shared.devices; Delegate.library.show(n.first.map { .one($0.id) } ?? .new) }.keyboardShortcut("d", modifiers: [.command, .shift])
                    Button("Builds") { Delegate.library.showBuilds() }.keyboardShortcut("b", modifiers: [.command, .shift])
                    Button("Storage") { Delegate.library.showStorage() }.keyboardShortcut("s", modifiers: [.command, .shift])
                    Button("Library") { Delegate.library.selected = nil }.keyboardShortcut("[")
                    Divider()
                }
                CommandMenu("Game") { GameCommands(library: Delegate.library) }
            }
        Window("Transplant Guide", id: "guide") { Guide() }.defaultSize(width: 860, height: 640)
        SwiftUI.Settings { Preferences() }
    }
    @MainActor private func findGame() {
        NSApp.keyWindow?.toolbar?.items.compactMap { $0 as? NSSearchToolbarItem }.first?.beginSearchInteraction()
    }
}

private struct About: View {
    @Environment(\.openSettings) private var open
    @AppStorage("settingsTab") private var tab = "storage"
    var body: some View { Button("About Transplant") { tab = "about"; open() } }
}
private struct HelpCommands: View {
    @Environment(\.openWindow) private var open
    var body: some View {
        Button("Transplant Guide") { open(id: "guide") }.keyboardShortcut("?")
        Button("Welcome to Transplant") { Delegate.library.welcoming = true }
        Divider()
        Link("Report a Problem", destination: URL(string: "https://github.com/d0lb33/transplant/issues")!)
    }
}

/// The Game menu: everything the open game's page can do, with its shortcuts.
struct GameCommands: View {
    var library: Library
    var body: some View {
        if let port = library.selected {
            Button(BuildQueue.shared.waits ? "Add to Build Queue" : "Build") { port.queue() }.keyboardShortcut("b").disabled(!port.canBuild || !BuildQueue.shared.takes(port, port.target))
            Button("Stop Building") { port.stop() }.keyboardShortcut(".").disabled(!port.building)
            Button("Play") { Task { await port.open() } }.keyboardShortcut("r").disabled(port.macApp == nil || port.playing || port.building)
            Button("Find Out Why It Closed") { Task { await port.findOut() } }.disabled(port.macApp == nil || port.asking || port.playing || port.building)
            Divider()
            Button("Rename…") { library.renaming = port }
            CoverCommands(port: port)
            Divider()
            Button("Move Game Files…") { port.chooseMove() }.disabled(!port.canMove)
            Button("Move Game Files Back…") { port.moveBack() }.disabled(!port.canMove || port.placeNote?.home == nil)
            if port.zipOnly { Button("Restore Game Folder") { port.restoreFolder() }.disabled(!port.canMove) }
            else { Button("Keep Only the Zip…") { port.chooseKeepZip() }.disabled(!port.canKeepZip) }
            Divider()
            Button("Show Log") { library.sheet = .init(kind: .log, port: port) }.keyboardShortcut("l")
            Button("Send to iPhone or iPad…") { library.sheet = .init(kind: .send, port: port) }
            Button("Export Settings and Logs…") { Task { await port.export() } }.disabled(port.exporting)
            Divider()
            Button("Remove…") { library.removing = port }.keyboardShortcut(.delete).disabled(port.building || port.moving)
        } else {
            Text("Open a game to use this menu")
        }
    }
}
