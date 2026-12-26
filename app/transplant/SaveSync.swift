// Keeps the saves and launch options of games the same on this Mac and the devices it is paired with. The code that decides and sends is the one
// that the devices run (ios/SyncLink.h). Here is which games and devices there are, and what the person sees of it.
//
// The Mac has a copy of every synced game's saves, and passes it on between devices that are not open at the same time. The Mac game itself uses
// them only if the person turns that on for the game: its saves are another app's data, and macOS asks before Transplant may read those.
import AppKit
import Network
import SwiftUI

@MainActor @Observable final class SaveSync {
    static let shared = SaveSync()

    /// The Mac game's own folder, as it was when it was last looked at.
    enum Folder: Equatable { case unknown, ready, notOpened, refused }
    struct Head: Equatable {
        var files = 0, bytes: Int64 = 0, at = Date.distantPast, on = ""
        init(files: Int, bytes: Int64, at: Date, on: String) { self.files = files; self.bytes = bytes; self.at = at; self.on = on }
        init(_ h: [AnyHashable: Any]?) {
            func n(_ k: String) -> Int64 { (h?[k] as? NSNumber)?.int64Value ?? 0 }
            files = Int(n("files")); bytes = n("bytes"); at = Date(timeIntervalSince1970: Double(n("at"))); on = h?["on"] as? String ?? ""
        }
        var words: String { files == 0 ? "No saves" : "\(at.formatted(date: .abbreviated, time: .shortened))\n\(files) \(files == 1 ? "file" : "files"), \(bytes.formatted(.byteCount(style: .file)))" }
    }
    struct State: Equatable {
        enum Kind { case alone, same, sending, waiting, coming, split, failed }
        var kind = Kind.alone, peer = "", name = "", mine = Head(nil), theirs = Head(nil), last: Date?, problem = ""
    }
    /// The one question that syncing asks. play: the person was about to.
    struct Choice: Identifiable { var port: Port, state: State, play = false; var id: String { port.place.path } }

    private(set) var states = [String: State]()             // by the game's bundle ID
    private(set) var linked = Set<String>()                 // devices it is connected with
    private(set) var folders = [String: Folder]()
    private(set) var off = Set(UserDefaults.standard.stringArray(forKey: "SyncOffDevices") ?? [])       // devices
    private(set) var here = Set(UserDefaults.standard.stringArray(forKey: "SyncMacGames") ?? [])        // games whose Mac app has them too

    @ObservationIgnored private weak var library: Library?
    @ObservationIgnored private var began = false
    @ObservationIgnored private var told = [Told]()
    @ObservationIgnored private var near = [String: Near]()
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var looking = false
    @ObservationIgnored private let lines = Lines()
    private struct Told: Equatable { var id: String, title: String, bundle: String, root: URL?, manifest: URL? }
    private struct Near: Equatable { var name: String, key: Data, to: NWEndpoint }
    /// Launch options, for the queue that sends them.
    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var all = [String: [String: Any]]()
        func set(_ new: [String: [String: Any]]) { lock.withLock { all = new } }
        func get() -> [String: [String: Any]] { lock.withLock { all } }
    }

    nonisolated static let folder = ProcessInfo.processInfo.environment["TRANSPLANT_SYNC"].map { URL(fileURLWithPath: $0) } ?? URL.applicationSupportDirectory.appending(path: "Transplant")
    nonisolated static func backups(_ game: String) -> URL { folder.appending(path: "Save Backups/" + game) }
    private nonisolated static let containers = ProcessInfo.processInfo.environment["TRANSPLANT_CONTAINERS"].map { URL(fileURLWithPath: $0) } ?? URL.libraryDirectory.appending(path: "Containers")

    /// Once, when the app opens.
    func start(_ library: Library) {
        guard !began, !Demo.on, let sync = DaisySync.shared else { return }
        began = true; self.library = library
        let mac = Nearby.shared.mac, lines = lines
        sync.start(as: mac.id, called: mac.name, notes: Self.folder.appending(path: "Synced Saves")) { Self.backups($0 ?? "unknown") }
        sync.off = off
        sync.options = { lines.get() }
        sync.takeOptions = { game, line, at in
            Task { @MainActor in SaveSync.shared.library?.ports.first { $0.appID == game }?.takeLaunch(line, at: at) }
        }
        NotificationCenter.default.addObserver(forName: .DaisySyncChanged, object: nil, queue: .main) { _ in MainActor.assumeIsolated { SaveSync.shared.changed() } }
    }

    /// Every second, from the library.
    func tick() {
        guard began, let library, let sync = DaisySync.shared else { return }
        let ports = library.ports.filter { $0.appID != nil }
        var options = [String: [String: Any]]()
        for p in ports { if let c = p.launchChange() { options[p.appID!] = c.line.map { ["line": $0, "at": c.at] } ?? ["at": c.at] } }
        lines.set(options)

        let nearby = Nearby.shared
        var now = [String: Near]()
        for d in nearby.devices where nearby.savers.contains(d.id) { if let to = nearby.here[d.id] { now[d.id] = Near(name: d.name, key: d.key, to: to) } }
#if SNAPSHOT
        if let port = Snapshot.port { for d in nearby.devices { now[d.id] = Near(name: d.name, key: d.key, to: .hostPort(host: "127.0.0.1", port: port)) } }
#endif
        if now != near {
            for gone in Set(near.keys).union(linked) where !nearby.devices.contains(where: { $0.id == gone }) { sync.forget(gone) }
            near = now
            sync.near(now.compactMapValues { n -> [AnyHashable: Any]? in
#if SNAPSHOT
                if case .hostPort(_, let port) = n.to { return ["name": n.name, "key": n.key, "to": nw_endpoint_create_host("127.0.0.1", "\(port)")] }
#endif
                guard case .service(let name, let type, let domain, _) = n.to else { return nil }
                return ["name": n.name, "key": n.key, "to": nw_endpoint_create_bonjour_service(name, type, domain)]
            })
        }

        ticks += 1
        if ticks % 3 == 1 { games(ports) }
        if ticks % 15 == 0 { sync.look() }
    }

    /// The game's Mac app, where it keeps its files, and the list of those that came with it if they are not in the app.
    private nonisolated static func place(_ app: URL) -> (bundle: String, root: URL, manifest: URL?)? {
        guard let info = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist")), let bundle = info["CFBundleIdentifier"] as? String,
              let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String else { return nil }
        let inside = app.appending(path: "Contents/Resources"), list = inside.appending(path: "GameFiles.plist"), disk = FileManager.default
        let apart = disk.fileExists(atPath: list.path) && !disk.fileExists(atPath: inside.appending(path: "data").path)
        return (bundle, containers.appending(path: bundle + "/Data/Library/Application Support/" + name, directoryHint: .isDirectory), apart ? list : nil)
    }
    /// macOS asks the person here, the first time.
    private nonisolated static func look(_ root: URL, apart: Bool) -> Folder {
        guard let d = opendir(root.path) else { return errno == ENOENT ? .notOpened : .refused }
        closedir(d)
        return FileManager.default.fileExists(atPath: root.appending(path: apart ? ".daisy-import.plist" : "data").path) ? .ready : .notOpened
    }
    private func games(_ ports: [Port]) {
        guard !looking else { return }
        looking = true
        let all = ports.map { p in (id: p.appID!, title: p.settings.title, app: here.contains(p.appID!) ? p.macApp : nil) }
        Task.detached(priority: .utility) {
            var told = [Told](), folders = [String: Folder]()
            for g in all where !told.contains(where: { $0.id == g.id }) {
                var one = Told(id: g.id, title: g.title, bundle: "", root: nil, manifest: nil)
                if let app = g.app, let at = Self.place(app) {
                    let is_ = Self.look(at.root, apart: at.manifest != nil)
                    folders[g.id] = is_
                    if is_ == .ready { one.bundle = at.bundle; one.root = at.root; one.manifest = at.manifest }
                }
                told.append(one)
            }
            await SaveSync.shared.found(told, folders)
        }
    }
    private func found(_ new: [Told], _ looked: [String: Folder]) {
        looking = false
        if looked != folders { folders = looked }
        guard new != told else { return }
        told = new
        DaisySync.shared.setGames(new.map { t in
            let g = DaisySyncGame()
            g.ident = t.id; g.title = t.title; g.root = t.root; g.manifest = t.manifest
            if t.root != nil { let bundle = t.bundle; g.open = { NSRunningApplication.runningApplications(withBundleIdentifier: bundle).contains { !$0.isTerminated } } }
            return g
        })
    }

    private func changed() {
        guard let sync = DaisySync.shared else { return }
        var all = [String: State]()
        for t in told {
            guard let s = sync.status(of: t.id) else { continue }
            let kind: State.Kind = switch s.is { case .SyncSame: .same; case .SyncSending: .sending; case .SyncWaiting: .waiting; case .SyncComing: .coming; case .SyncSplit: .split; case .SyncFailed: .failed; default: .alone }
            all[t.id] = State(kind: kind, peer: s.peer ?? "", name: s.name ?? "", mine: Head(s.mine), theirs: Head(s.theirs), last: s.last, problem: s.problem ?? "")
        }
        if all != states { states = all }
        let now = Set(sync.linked() ?? [])
        if now != linked { linked = now }
    }

    // MARK: what the person does

    func state(_ port: Port) -> State { port.appID.flatMap { states[$0] } ?? State() }
    func usedHere(_ port: Port) -> Bool { port.appID.map(here.contains) ?? false }
    func use(_ on: Bool, here port: Port) {
        guard let id = port.appID else { return }
        if on { here.insert(id) } else { here.remove(id) }
        if Demo.on { return }
        UserDefaults.standard.set(here.sorted(), forKey: "SyncMacGames")
        ticks = 0
    }
    func sync(_ on: Bool, with d: Device) {
        if on { off.remove(d.id) } else { off.insert(d.id) }
        if Demo.on { return }
        UserDefaults.standard.set(off.sorted(), forKey: "SyncOffDevices")
        DaisySync.shared.off = off
    }
    func keepMine(_ port: Port) { if let id = port.appID, !Demo.on { DaisySync.shared.keepMine(id) } }
    func take(_ port: Port, from peer: String) { if let id = port.appID, !Demo.on { DaisySync.shared.take(id, from: peer) } }

    /// Before the Mac game opens. false: the person was asked something, and opens it from there, or saves are being put there.
    func ready(_ port: Port) async -> Bool {
        guard began, let id = port.appID, folders[id] == .ready else { return true }
        let s = state(port)
        if s.kind == .split, later != id { library?.choosing = Choice(port: port, state: s, play: true); return false }
        if s.kind == .waiting || s.kind == .coming, later != id {
            let ask = NSAlert()
            ask.messageText = "Newer saves of \(port.title) are on \(s.name)"
            ask.informativeText = s.kind == .coming ? "They are on their way. If you play now, you have to choose between the two afterwards."
                : "They come when the game is closed there. If you play now, you have to choose between the two afterwards."
            ask.addButton(withTitle: "Wait"); ask.addButton(withTitle: "Play Anyway")
            guard ask.runModal() == .alertSecondButtonReturn else { return false }
        }
        later = nil
        for _ in 0..<50 { if DaisySync.shared.hold(id) { return true }; try? await Task.sleep(for: .milliseconds(100)) }
        port.problem = "Saves are being put in place. Try again in a moment"
        return false
    }
    @ObservationIgnored private var later: String?          // the game that the person plays before choosing
    func playFirst(_ port: Port) { later = port.appID; Task { await port.open(); later = nil } }
    func closed(_ port: Port) { if began, let id = port.appID { DaisySync.shared.free(id) } }

    func showBackups(_ port: Port) {
        guard let id = port.appID, !Demo.on else { return }
        try? FileManager.default.createDirectory(at: Self.backups(id), withIntermediateDirectories: true)
        NSWorkspace.shared.open(Self.backups(id))
    }
    func useBackup(_ port: Port) {
        guard let id = port.appID, !Demo.on else { return }
        try? FileManager.default.createDirectory(at: Self.backups(id), withIntermediateDirectories: true)
        let p = NSOpenPanel()
        p.allowedContentTypes = [.zip]; p.directoryURL = Self.backups(id)
        p.message = "Choose a backup of \(port.title). It becomes the latest on all your devices, and the saves of now are kept as a backup"; p.prompt = "Use Backup"
        guard p.runModal() == .OK, let url = p.url else { return }
        DaisySync.shared.use(url, of: id) { e in MainActor.assumeIsolated { if let e { port.problem = e.localizedDescription } } }
    }

    /// Made-up states, for pictures.
    func show(_ states: [String: State], linked: Set<String>, here: Set<String>) { self.states = states; self.linked = linked; self.here = here; folders = Dictionary(uniqueKeysWithValues: here.map { ($0, .ready) }) }
}

/// Of a game that was played on two sides, on its page.
struct SavesNotice: View {
    var port: Port, library: Library
    var body: some View {
        let s = SaveSync.shared.state(port)
        if s.kind == .split {
            Notice(symbol: "exclamationmark.triangle.fill", color: .orange, title: "Saves differ", text: "\(port.title) was played on \(SavesSheet.mine(port, s)) and on \(s.name). Nothing changes until you choose.") {
                Button("Choose…") { library.choosing = .init(port: port, state: s) }
            }
        }
    }
}

struct SavesSheet: View {
    var choice: SaveSync.Choice
    @Environment(\.dismiss) private var dismiss
    /// The saves on the Mac are its own game's, or a device's that it keeps to pass on.
    static func mine(_ port: Port, _ s: SaveSync.State) -> String { SaveSync.shared.folders[port.appID ?? ""] == .ready || s.mine.on.isEmpty ? "this Mac" : s.mine.on }

    var body: some View {
        let s = choice.state, mine = Self.mine(choice.port, s)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Which saves of \(choice.port.title)?").font(.title3.bold())
                Text("The game was played on both since they had the same saves. All your devices then have the ones you choose. The others are kept as a backup.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 12) {
                side(mine == "this Mac" ? "This Mac" : mine, mine == "this Mac" ? "macbook" : Device.symbol(mine), s.mine) { SaveSync.shared.keepMine(choice.port) }
                side(s.name, Device.symbol(s.name), s.theirs) { SaveSync.shared.take(choice.port, from: s.peer) }
            }
            HStack {
                if choice.play { Button("Play and Choose Later") { dismiss(); SaveSync.shared.playFirst(choice.port) } }
                Spacer()
                Button("Not Now", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 500)
    }
    private func side(_ name: String, _ symbol: String, _ head: SaveSync.Head, _ use: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 28)).foregroundStyle(.tint).frame(height: 34).accessibilityHidden(true)
            Text(name).fontWeight(.semibold).lineLimit(2).multilineTextAlignment(.center)
            Text(head.words).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).monospacedDigit()
            Button("Use These") { use(); dismiss() }.controlSize(.large).accessibilityLabel("Use the saves of \(name)")
        }
        .frame(maxWidth: .infinity).padding(16)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

/// In a game's settings.
struct SavesSection: View {
    var port: Port
    var sync = SaveSync.shared, nearby = Nearby.shared

    var body: some View {
        let s = sync.state(port), id = port.appID
        Section {
            LabeledContent {
                HStack {
                    if s.kind == .split { Button("Choose…") { Delegate.library.choosing = .init(port: port, state: s) } }
                    else if id != nil, nearby.devices.isEmpty { Button("Pair a Device…") { Delegate.library.show(.new) } }
                    else { Text(words(s)).foregroundStyle(.secondary) }
                }
            } label: {
                Text(s.kind == .split ? "Saves differ" : "Synced")
                Text(note(s)).fixedSize(horizontal: false, vertical: true)
            }
            if let id, port.macApp != nil {
                Toggle(isOn: Binding { sync.usedHere(port) } set: { sync.use($0, here: port) }) {
                    Text("Sync the saves of the game on this Mac")
                    Text(here(id)).fixedSize(horizontal: false, vertical: true)
                }
            }
            if id != nil {
                LabeledContent("Backups") {
                    Button("Show in Finder") { sync.showBackups(port) }
                    Button("Use a Backup…") { sync.useBackup(port) }.disabled(port.playing)
                }
            }
        } header: { Text("Saves") }
    }
    private func here(_ id: String) -> String {
        guard sync.usedHere(port) else { return "Play on this Mac, and go on from there on your devices. macOS may ask whether Transplant can read the game’s files." }
        switch sync.folders[id] ?? .unknown {
        case .unknown, .ready: return "They go over when the game is closed."
        case .notOpened: return "Open the game on this Mac once first, and give it its files if it asks."
        case .refused: return "macOS does not let Transplant read this game’s files. You can change that in System Settings > Privacy & Security."
        }
    }
    private func words(_ s: SaveSync.State) -> String {
        guard port.appID != nil else { return "Not yet" }
        switch s.kind {
        case .same: return "Same as \(s.name)"
        case .sending: return "Going to \(s.name)"
        case .waiting: return "Newer on \(s.name)"
        case .coming: return "Coming from \(s.name)"
        case .failed: return "Not sent to \(s.name)"
        case .split: return ""
        case .alone:
            if nearby.devices.allSatisfy({ sync.off.contains($0.id) }) { return "Off" }
            return s.last.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "When a device is near"
        }
    }
    private func note(_ s: SaveSync.State) -> String {
        if port.appID == nil { return "Build the game for iPhone and iPad. Its saves are then the same on all your devices." }
        switch s.kind {
        case .split: return "Played on \(SavesSheet.mine(port, s)) and on \(s.name)."
        case .failed: return s.problem
        case .waiting: return "They come when the game is closed there."
        default: return "Saves and launch options are the same on your devices. They go over when Transplant is open on both."
        }
    }
}
