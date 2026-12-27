// Where a game's files are: moving them to another folder or drive and back, a drive that is away, and keeping only the compressed zip.
// tools/game_place.py and tools/game_kept.py do the work.
import AppKit
import SwiftUI

/// What tools/port_setup.py says after a move, and files.json as far as the app needs it.
struct Whereabouts: Decodable { var state: String, folder: String, drive: String, moved: Bool, home: String, left: [String]?, freed: Int64? }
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

/// What can be done with a game's files. Each copies or compares all of them.
enum FileWork: Equatable {
    case move(URL?)         // nil: back where they were first
    case keepZip, restore
    var arguments: [String] {
        switch self { case .move(let to): ["move"] + (to.map { ["--to", $0.path] } ?? ["--back"]); case .keepZip: ["keep-zip"]; case .restore: ["restore"] }
    }
    var title: String { switch self { case .move: "Moving the game's files"; case .keepZip: "Comparing the folder with the zip"; case .restore: "Restoring the game's folder" } }
    var good: String { switch self { case .move: "The game's files were moved"; case .keepZip: "Only the zip is kept now"; case .restore: "The game's folder is back" } }
    var bad: String { switch self { case .move: "The game's files were not moved"; case .keepZip: "The game's folder was not removed"; case .restore: "The game's folder was not restored" } }
}

/// Works on games one after another. Only one runs at a time, because they would slow each other down on the same drive.
@MainActor @Observable final class Mover {
    static let shared = Mover()
    struct Job: Identifiable { let port: Port, work: FileWork; var id: ObjectIdentifier { ObjectIdentifier(port) } }
    private(set) var waiting = [Job]()
    private(set) var now: Job?
    private(set) var fraction = 0.0
    private(set) var words = ""
    private(set) var stopping = false
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var running = false
    var busy: Bool { now != nil || !waiting.isEmpty }

    func moves(_ port: Port) -> Bool { now?.port === port || waiting.contains { $0.port === port } }
    func work(on port: Port) -> FileWork? { now?.port === port ? now?.work : waiting.first { $0.port === port }?.work }
    func add(_ ports: [Port], to: URL?) { add(ports, .move(to)) }
    func add(_ ports: [Port], _ work: FileWork) {
        if !busy { fraction = 0 }
        let new = ports.filter { !moves($0) }
        new.forEach { $0.moveEnded = nil }
        waiting += new.map { Job(port: $0, work: work) }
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
            job.port.moveEnded = await run(job)
        }
        now = nil
    }

    private func run(_ job: Job) async -> MoveEnd? {
        let port = job.port, work = job.work
        func end(_ good: Bool, _ text: String) -> MoveEnd { .init(good: good, title: good ? work.good : work.bad, text: text) }
        if Demo.on {
            for i in 0...40 { if stopping { return nil }; fraction = Double(i) / 40; words = i < 20 ? "Copying level\(i).pak" : "Checking level\(i - 20).pak"; try? await Task.sleep(for: .milliseconds(100)) }
            switch work {
            case .move(let to): return end(true, to.map { "They are in \($0.path) now." } ?? "They are where they were first.")
            case .keepZip: port.showZipOnly(true); return end(true, port.trashed(port.scan.bytes))
            case .restore: port.showZipOnly(false); return end(true, "It is in \(port.settings.folder).")
            }
        }
        guard !port.building else { return end(false, "The game is being built. Try again when that is done.") }
        guard await port.save() else { return end(false, port.problem) }
        if stopping { return nil }
        let (done, failure) = await Tool.follow([work.arguments[0], port.place.path] + work.arguments.dropFirst(), as: Whereabouts.self) { p in
            self.process = p
            if self.stopping { p.terminate() }
        } told: { fraction, words in self.fraction = fraction; self.words = words }
        process = nil
        port.filesMoved()
        if let done {
            if work == .keepZip { return end(true, port.trashed(done.freed ?? port.scan.bytes)) }
            if work == .restore { return end(true, "It is in \((done.folder as NSString).abbreviatingWithTildeInPath). The zip is kept too.") }
            let left = done.left ?? []
            return end(true, "They are in \((done.folder as NSString).abbreviatingWithTildeInPath) now."
                         + (left.isEmpty ? "" : " \(left.count == 1 ? "One file at the old place" : "\(left.count) files at the old place") changed meanwhile or could not be removed, and stayed there: \(left.prefix(3).map { ($0 as NSString).lastPathComponent }.formatted())."))
        }
        return stopping ? nil : end(false, failure)
    }
}
struct MoveEnd: Equatable { var good: Bool, title: String, text: String }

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
        return (zipOnly ? 0 : scan.bytes) + zips
    }
    func trashed(_ bytes: Int64) -> String { "Every file was the same in the zip, so the folder is in the Trash. Empty the Trash to free \(bytes.formatted(.byteCount(style: .file)))." }
    /// The compressed zip made from this game, which can stand in for its folder.
    var blocksZip: String? {
        guard let d = try? Data(contentsOf: place.appending(path: "zip.json")), let all = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return (all["zip"] ?? (all["blocks"] as? [String: Any])?["zip"]) as? String
    }
    var canKeepZip: Bool { canMove && !zipOnly && (Demo.on ? !made.isEmpty : blocksZip.map(FileManager.default.fileExists) ?? false) }
    /// The zips made from this game that are known (zip.json).
    var zipFiles: [String] {
        guard let d = try? Data(contentsOf: place.appending(path: "zip.json")), let all = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        return (all["zip"] != nil ? [all] : all.values.compactMap { $0 as? [String: Any] }).compactMap { $0["zip"] as? String }
    }
    var canMove: Bool { !isMacGame && !configurationLocked && !editingSet && !building && !looking && !moving && away == nil && !sending }
    var sending: Bool { Nearby.shared.job.map { !$0.over && $0.title == title } ?? false }

    func chooseMove() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.message = "Choose a folder or drive for the files of \(title). They go in a folder of their own there"; p.prompt = "Choose"
        guard p.runModal() == .OK, let url = p.url, Mover.ask([self], to: url) else { return }
        Mover.shared.add([self], to: url)
    }
    func chooseKeepZip() {
        let size = scan.bytes.formatted(.byteCount(style: .file)), ask = NSAlert()
        ask.messageText = "Keep only the compressed zip of \(title)?"
        var text = "This moves the game's folder to the Trash. Emptying the Trash then frees \(size)."
        text += "\n\nFirst every file in the folder is compared with the zip by checksum. If anything is missing or different, the folder stays and you see why."
        text += "\n\nThe zip is then the only copy of the game that Transplant has, so keep a backup of it. A build unzips the game for a while and needs \(size) of free space for that. You can restore the folder at any time."
        if macApp != nil { text += "\n\nThe Mac app you built does not need the folder. If you have not opened it yet and it asks for the game's files, give it the zip." }
        ask.informativeText = text
        ask.addButton(withTitle: "Keep Only the Zip"); ask.addButton(withTitle: "Cancel")
        if Demo.on || ask.runModal() == .alertFirstButtonReturn { Mover.shared.add([self], .keepZip) }
    }
    func restoreFolder() { Mover.shared.add([self], .restore) }
    func showFiles() {
        if zipOnly, let zip = blocksZip { NSWorkspace.shared.selectFile(zip, inFileViewerRootedAtPath: "") } else { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: settings.folder) }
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
                   title: end.title, text: end.text) { Button("OK") { port.moveEnded = nil } }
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
                HStack { Text((mover.work(on: port) ?? .move(nil)).title).fontWeight(.semibold); Spacer(); if mine { Text("\(Int(mover.fraction * 100))%").monospacedDigit().foregroundStyle(.secondary) } }
                ProgressView(value: mine ? mover.fraction : 0).accessibilityLabel((mover.work(on: port) ?? .move(nil)).title)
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
                    if port.away == nil { Button("Show") { port.showFiles() } }
                    if port.placeNote?.home != nil { Button("Move Back…") { port.moveBack() }.disabled(!port.canMove) }
                    Button("Move…") { port.chooseMove() }.disabled(!port.canMove)
                }
            } label: {
                Label(port.away ?? Disk.name(of: port.settings.folder) ?? "This Mac", systemImage: port.away != nil ? "externaldrive.badge.questionmark" : Disk.name(of: port.settings.folder) == nil ? "macbook" : "externaldrive")
                Text((port.away != nil ? "Not connected. " : "") + (port.settings.folder as NSString).abbreviatingWithTildeInPath).lineLimit(2).truncationMode(.middle)
            }
            LabeledContent {
                if port.zipOnly { Button("Restore Folder…") { port.restoreFolder() }.disabled(!port.canMove) }
                else { Button("Keep Only the Zip…") { port.chooseKeepZip() }.disabled(!port.canKeepZip) }
            } label: {
                Text(port.zipOnly ? "Only the compressed zip is kept" : "Game folder")
                Text(port.zipOnly ? "A build unzips the game and cleans up after it. The folder takes \(port.scan.bytes.formatted(.byteCount(style: .file)))."
                     : port.blocksZip == nil && !Demo.on ? "It can go once a build has made a compressed zip." : "It can go to the Trash if the compressed zip has every file. That frees \(port.scan.bytes.formatted(.byteCount(style: .file))).")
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
