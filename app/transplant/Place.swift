// Where a game's files are: moving them to another folder or drive and back, and a drive that is away. tools/game_place.py does the work.
import AppKit
import SwiftUI

/// What tools/port_setup.py says after a move, and files.json as far as the app needs it.
struct Whereabouts: Decodable { var state: String, folder: String, drive: String, moved: Bool, home: String, left: [String]? }
struct PlaceNote: Decodable, Equatable {
    struct Drive: Decodable, Equatable { var name: String, uuid: String, mount: String }
    struct Home: Decodable, Equatable { var folder: String }
    var drive: Drive?, home: Home?, place: String?
}

enum Disk {
    static func mounted(_ path: String) -> Bool { FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil)?.contains { $0.standardizedFileURL.path == URL(fileURLWithPath: path).standardizedFileURL.path } ?? false }
    static func name(of path: String) -> String? {
        let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeNameKey, .volumeIsInternalKey, .volumeIsRootFileSystemKey])
        return v?.volumeIsRootFileSystem == true || path.hasPrefix(NSHomeDirectory()) ? nil : v?.volumeName
    }
    static func free(_ url: URL) -> Int64? {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return v?.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil } ?? v?.volumeAvailableCapacity.map(Int64.init)      // only the Mac's own disk has the first
    }
    /// The drive this path is on, if that is not connected. A game on it is not a game that is gone.
    static func away(_ path: String, _ note: PlaceNote?) -> String? {
        if FileManager.default.fileExists(atPath: path) { return nil }
        if let d = note?.drive, (path + "/").hasPrefix(d.mount + "/") {
            guard mounted(d.mount) else { return d.name }
            let now = try? URL(fileURLWithPath: d.mount).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            return now != nil && !d.uuid.isEmpty && now != d.uuid ? d.name : nil       // another one with its name
        }
        let parts = (path as NSString).pathComponents
        return parts.count > 3 && parts[1] == "Volumes" && !mounted("/Volumes/" + parts[2]) ? parts[2] : nil
    }
}

/// Moves games one after another. Only one runs at a time, because they would slow each other down on the same drive.
@MainActor @Observable final class Mover {
    static let shared = Mover()
    struct Job: Identifiable { let port: Port, to: URL?; var id: ObjectIdentifier { ObjectIdentifier(port) } }
    private(set) var waiting = [Job]()
    private(set) var now: Job?
    private(set) var fraction = 0.0
    private(set) var words = ""
    private(set) var stopping = false
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var running = false
    var busy: Bool { now != nil || !waiting.isEmpty }

    func moves(_ port: Port) -> Bool { now?.port === port || waiting.contains { $0.port === port } }
    func add(_ ports: [Port], to: URL?) {
        if !busy { fraction = 0 }
        let new = ports.filter { !moves($0) }
        new.forEach { $0.moveEnded = nil }
        waiting += new.map { Job(port: $0, to: to) }
        if !running { running = true; Task { await run(); running = false } }
    }
    func stop(_ port: Port? = nil) {
        waiting.removeAll { port == nil || $0.port === port }
        if let now, port == nil || now.port === port { stopping = true; process?.terminate() }
    }

    private func run() async {
        while !waiting.isEmpty {
            let job = waiting.removeFirst()
            now = job; fraction = 0; words = "Looking at the game's files"; stopping = false
            job.port.moveEnded = nil
            job.port.moveEnded = await move(job)
        }
        now = nil
    }

    private func move(_ job: Job) async -> MoveEnd? {
        let port = job.port
        if Demo.on {
            for i in 0...40 { if stopping { return nil }; fraction = Double(i) / 40; words = i < 20 ? "Copying level\(i).pak" : "Checking level\(i - 20).pak"; try? await Task.sleep(for: .milliseconds(100)) }
            return .init(good: true, text: job.to.map { "They are in \($0.path) now." } ?? "They are where they were first.")
        }
        guard !port.building else { return .init(good: false, text: "The game is being built. Move it when that is done.") }
        guard await port.save() else { return .init(good: false, text: port.problem) }
        if stopping { return nil }
        let (done, failure) = await Tool.follow(["move", port.place.path] + (job.to.map { ["--to", $0.path] } ?? ["--back"]), as: Whereabouts.self) { p in
            self.process = p
            if self.stopping { p.terminate() }
        } told: { fraction, words in self.fraction = fraction; self.words = words }
        process = nil
        port.filesMoved()
        if let done {
            let left = done.left ?? []
            return .init(good: true, text: "They are in \((done.folder as NSString).abbreviatingWithTildeInPath) now."
                         + (left.isEmpty ? "" : " \(left.count == 1 ? "One file at the old place" : "\(left.count) files at the old place") changed meanwhile or could not be removed, and stayed there: \(left.prefix(3).map { ($0 as NSString).lastPathComponent }.formatted())."))
        }
        return stopping ? nil : .init(good: false, text: failure)
    }
}
struct MoveEnd: Equatable { var good: Bool, text: String }

extension Tool {
    /// Runs a tool that tells how far it is (@P) and what came of it (@DONE). Returns that, or the last line, which says why not.
    @MainActor static func follow<T: Decodable>(_ arguments: [String], as: T.Type, started: (Process) -> Void, told: @escaping (Double, String) -> Void) async -> (T?, String) {
        do {
            let p = try process(arguments), pipe = Pipe()
            p.standardOutput = pipe; p.standardError = pipe; p.standardInput = FileHandle.nullDevice
            let ended = try start(p)
            started(p)
            var last = "The tools stopped without saying why", out: T?
            for try await line in pipe.fileHandleForReading.bytes.lines {
                if line.hasPrefix("@P ") {
                    let part = line.split(separator: " ", maxSplits: 3).map(String.init)
                    if part.count == 4 { told(Double(part[2]) ?? 0, part[3]) }
                } else if line.hasPrefix("@DONE ") { out = try? JSONDecoder().decode(T.self, from: Data(line.dropFirst(6).utf8)) } else if !line.isEmpty { last = line }
            }
            await withCheckedContinuation { c in DispatchQueue.global().async { ended.wait(); c.resume() } }
            return (p.terminationStatus == 0 ? out : nil, last)
        } catch { return (nil, error.localizedDescription) }
    }
}

extension Port {
    var moving: Bool { Mover.shared.moves(self) }
    /// What a move takes along.
    var movable: Int64 {
        let zips = zipFiles.compactMap { (try? FileManager.default.attributesOfItem(atPath: $0))?[.size] as? Int64 }.reduce(0, +)
        return scan.bytes + zips
    }
    /// The zips made from this game that are known (zip.json).
    var zipFiles: [String] {
        guard let d = try? Data(contentsOf: place.appending(path: "zip.json")), let all = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        return (all["zip"] != nil ? [all] : all.values.compactMap { $0 as? [String: Any] }).compactMap { $0["zip"] as? String }
    }
    var canMove: Bool { !building && !looking && !moving && away == nil && !sending }
    var sending: Bool { Nearby.shared.job.map { !$0.over && $0.title == title } ?? false }

    func chooseMove() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.message = "Choose a folder or drive for the files of \(title). They go in a folder of their own there"; p.prompt = "Choose"
        guard p.runModal() == .OK, let url = p.url, Mover.ask([self], to: url) else { return }
        Mover.shared.add([self], to: url)
    }
    func moveBack() { if Mover.ask([self], to: nil) { Mover.shared.add([self], to: nil) } }
}

extension Mover {
    static func ask(_ ports: [Port], to: URL?) -> Bool {
        let bytes = ports.map(\.movable).reduce(0, +), one = ports.count == 1 ? ports[0].title : "\(ports.count) games"
        let ask = NSAlert()
        ask.messageText = to == nil ? "Move the files of \(one) back?" : "Move the files of \(one) to \(to!.lastPathComponent)?"
        var text = "\(bytes.formatted(.byteCount(style: .file))) are copied and checked, and only then are the old files removed. Until that is done, the game stays where it is."
        if let to, let free = Disk.free(to) { text += " \(free.formatted(.byteCount(style: .file))) is free there." }
        text += "\n\nBuilds, settings and saves stay on this Mac."
        if ports.contains(where: { $0.macApp != nil && !$0.zipFiles.isEmpty }) { text += " A Mac game that plays from its zip may ask once for the zip at its new place." }
        ask.informativeText = text
        ask.addButton(withTitle: "Move"); ask.addButton(withTitle: "Cancel")
        return Demo.on || ask.runModal() == .alertFirstButtonReturn
    }
}

/// On the game's page: a move that runs, how the last one ended, and a drive that is away.
struct PlaceNotices: View {
    var port: Port
    var body: some View {
        if port.moving { MoveProgress(port: port).card() }
        else if let name = port.away {
            Notice(symbol: "externaldrive.badge.questionmark", color: .orange, title: "Not connected",
                   text: "The files of this game are on \(name). Connect it again to build or to send its files. Settings, builds and saves are still here.")
        }
        if let end = port.moveEnded, !port.moving {
            Notice(symbol: end.good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", color: end.good ? .green : .orange,
                   title: end.good ? "The game's files were moved" : "The game's files were not moved", text: end.text) { Button("OK") { port.moveEnded = nil } }
        }
    }
}

struct MoveProgress: View {
    var port: Port
    var body: some View {
        let mover = Mover.shared, mine = mover.now?.port === port
        HStack(spacing: 12) {
            Image(systemName: "externaldrive").font(.title3).foregroundStyle(.secondary).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack { Text("Moving the game's files").fontWeight(.semibold); Spacer(); if mine { Text("\(Int(mover.fraction * 100))%").monospacedDigit().foregroundStyle(.secondary) } }
                ProgressView(value: mine ? mover.fraction : 0).accessibilityLabel("Moving")
                Text(mine ? mover.words : "Waiting for another game").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Button("Cancel") { mover.stop(port) }.disabled(mine && mover.stopping)
        }
    }
}

/// In the settings: where the files are.
struct LocationSection: View {
    var port: Port
    var body: some View {
        Section {
            LabeledContent {
                HStack {
                    if port.away == nil { Button("Show") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: port.settings.folder) } }
                    if port.placeNote?.home != nil { Button("Move Back…") { port.moveBack() }.disabled(!port.canMove) }
                    Button("Move…") { port.chooseMove() }.disabled(!port.canMove)
                }
            } label: {
                Label(port.away ?? Disk.name(of: port.settings.folder) ?? "This Mac", systemImage: port.away != nil ? "externaldrive.badge.questionmark" : Disk.name(of: port.settings.folder) == nil ? "macbook" : "externaldrive")
                Text((port.away != nil ? "Not connected. " : "") + (port.settings.folder as NSString).abbreviatingWithTildeInPath).lineLimit(2).truncationMode(.middle)
            }
        } header: { Text("Location") } footer: {
            Text("The game's folder and its zips can be in another folder or on a drive. Builds and saves stay on this Mac.").foregroundStyle(.secondary)
        }
    }
}

/// Where the games of the library are, and moving all of them.
struct LocationSheet: View {
    var library: Library
    @Environment(\.dismiss) private var dismiss
    @AppStorage("libraryLocation") private var chosen = ""
    var body: some View {
        let mover = Mover.shared, there = library.ports.filter { $0.isIn(chosen) }, others = library.ports.filter { !$0.isIn(chosen) && $0.canMove }, moved = library.ports.filter { $0.placeNote?.home != nil && $0.canMove }
        VStack(alignment: .leading, spacing: 14) {
            Text("Library Location").font(.title2.bold())
            Text("Keep the game folders and zips of the whole library in one place, such as an external drive. Each game is copied and checked before its old files are removed. Settings, builds and saves stay on this Mac.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Label(chosen.isEmpty ? "Each game is where you added it" : (chosen as NSString).abbreviatingWithTildeInPath, systemImage: chosen.isEmpty ? "folder" : "externaldrive").lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(chosen.isEmpty ? "Choose…" : "Change…") { choose() }.disabled(mover.busy)
            }
            .card()
            List(library.ports) { port in
                HStack {
                    CoverView(port: port, radius: 4).frame(width: 20, height: 30).accessibilityHidden(true)
                    VStack(alignment: .leading) {
                        Text(port.title).lineLimit(1)
                        Text(state(port)).font(.callout).foregroundStyle(port.moveEnded?.good == false ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).lineLimit(2)
                    }
                    Spacer()
                    if mover.now?.port === port { ProgressView(value: mover.fraction).frame(width: 90).accessibilityLabel("Moving \(port.title)") }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(20).frame(minWidth: 520, idealWidth: 580, minHeight: 380, idealHeight: 460)
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                if mover.busy { Button("Stop Moving") { mover.stop() }.disabled(mover.stopping) }
                else {
                    if !moved.isEmpty { Button("Move All Back…") { if Mover.ask(moved, to: nil) { chosen = ""; mover.add(moved, to: nil) } } }
                    if !chosen.isEmpty, !others.isEmpty {
                        Button("Move \(others.count) \(others.count == 1 ? "Game" : "Games")…") { let to = URL(fileURLWithPath: chosen); if Mover.ask(others, to: to) { mover.add(others, to: to) } }
                            .disabled(!FileManager.default.fileExists(atPath: chosen)).help("\(there.count) \(there.count == 1 ? "is" : "are") there already")
                    }
                }
            }
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
    private func state(_ p: Port) -> String {
        if Mover.shared.now?.port === p { return Mover.shared.words }
        if p.moving { return "Waiting" }
        if let e = p.moveEnded, !e.good { return e.text }
        return p.away.map { "On \($0). Not connected" } ?? (p.settings.folder as NSString).abbreviatingWithTildeInPath
    }
    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.message = "Choose the folder or drive for the library's game files. Nothing moves yet"; p.prompt = "Choose"
        if p.runModal() == .OK, let url = p.url { chosen = url.path }
    }
}
extension Port {
    func isIn(_ folder: String) -> Bool { !folder.isEmpty && placeNote?.place.map { ($0 as NSString).deletingLastPathComponent == folder } ?? false }
}
