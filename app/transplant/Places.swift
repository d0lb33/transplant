// Where the shared folder and everything in it is. tools/places.py decides, and this app asks it, so both always agree.
import AppKit
import Observation

enum Places {
    struct Answer: Decodable, Equatable {
        var id = "", home = "", games = "", cache = "", logs = "", phoneApp = "", support = "", usual = "", containers = "", gamePrefix = ""
        var cacheLimit: Int64 = 0, problem = ""
    }
    /// The tools and the Python that came with this app (bundle.py).
    static let engine = Bundle.main.resourceURL!.appending(path: "Engine")
    static let python = Bundle.main.resourceURL!.appending(path: "Python/bin/python3")
    static let id = Bundle.main.bundleIdentifier ?? "io.github.d0lb33.transplant"
    static let version: String = {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let made = (try? String(contentsOf: engine.appending(path: "version.txt"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return made.isEmpty ? short : "\(short) (\(made))"
    }()

    nonisolated(unsafe) private(set) static var now = ask()
    static func look() { now = ask() }

    /// It answers in a moment, and nothing can be shown before it has.
    private static func ask() -> Answer {
        if Demo.on { return Answer(id: id, home: "/Users/you/Transplant", games: "/Users/you/Transplant/Games", cache: "", logs: NSTemporaryDirectory(), support: NSTemporaryDirectory(), usual: "/Users/you/Transplant", containers: NSTemporaryDirectory(), cacheLimit: 60 << 30) }
        let p = Process(), out = Pipe()
        p.executableURL = python; p.arguments = ["-I", "-B", engine.path + "/tools/places.py"]
        p.environment = environment
        p.standardOutput = out; p.standardError = out; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return Answer(problem: "A part of Transplant is missing. Delete the app, then download it and drag it to Applications again.") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        return (try? JSONDecoder().decode(Answer.self, from: data)) ?? Answer(problem: String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"; env["PYTHONUTF8"] = "1"; env["TRANSPLANT_ID"] = id
        return env
    }

    /// The app runs from the installer's window, or from a hidden copy that macOS makes of an app that was never moved. Builds
    /// would point at a place that is gone the next time.
    static var notInstalled: Bool {
        let path = Bundle.main.bundlePath
        guard !Demo.on else { return false }
        let readOnly = (try? Bundle.main.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
        return path.contains("/AppTranslocation/") || (path.hasPrefix("/Volumes/") && readOnly)
    }
}

/// Moves the shared folder, and says how large its parts are.
@MainActor @Observable final class SharedFolder {
    static let shared = SharedFolder()
    struct Sizes: Equatable { var games: Int64 = 0, builds: Int64 = 0, cache: Int64 = 0 }
    private(set) var place = Places.now
    private(set) var sizes: Sizes?
    private(set) var moving = false
    private(set) var clearing = false
    private(set) var fraction = 0.0
    private(set) var words = ""
    var problem = ""
    private var running: Process?
    @ObservationIgnored var changed: () -> Void = {}         // the library reads its games again
    @ObservationIgnored var busy: () -> Bool = { false }     // a build or a move of one game

    func look() { Places.look(); place = Places.now; changed() }

    func measure() async {
        guard !Demo.on, place.problem.isEmpty else { sizes = Sizes(games: 42_600_000_000, builds: 9_100_000_000, cache: 14_200_000_000); return }
        let p = place
        sizes = await Task.detached(priority: .utility) {
            let games = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: p.games), includingPropertiesForKeys: nil)) ?? []
            return Sizes(games: Self.size(games.map { $0.appending(path: "Original").path }), builds: Self.size(games.map { $0.appending(path: "Builds").path } + [p.phoneApp]), cache: Self.size([p.cache]))
        }.value
    }
    private nonisolated static func size(_ paths: [String]) -> Int64 {
        let there = paths.filter(FileManager.default.fileExists(atPath:))
        guard !there.isEmpty else { return 0 }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/du"); p.arguments = ["-sk"] + there
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return 0 }
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").compactMap { $0.split(separator: "\t").first.flatMap { Int64($0) } }.reduce(0, +) * 1024
    }

    func choose() {
        guard !moving, !busy() else { problem = "Wait for the build or move that is running, then try again."; return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.message = "Choose a folder or drive. Transplant makes a folder named Transplant in it"; p.prompt = "Use This Place"
        if p.runModal() == .OK, let url = p.url { Task { await move(to: url) } }
    }
    func move(to url: URL) async {
        guard !moving, !Demo.on else { return }
        moving = true; fraction = 0; words = "Moving your games"; problem = ""
        defer { moving = false; running = nil }
        do {
            let p = try Tool.process([url.path], tool: "places.py", before: ["move"]), out = Pipe(), err = Pipe()
            p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
            let ended = try Tool.start(p)
            running = p
            for try await line in out.fileHandleForReading.bytes.lines where line.hasPrefix("@P ") {
                let part = line.split(separator: " ", maxSplits: 3).map(String.init)
                if part.count == 4 { fraction = Double(part[2]) ?? 0; words = part[3] }
            }
            let said = err.fileHandleForReading.readDataToEndOfFile()
            await withCheckedContinuation { c in DispatchQueue.global().async { ended.wait(); c.resume() } }
            if p.terminationStatus != 0, p.terminationReason == .exit { problem = String(decoding: said, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? "The folder could not be moved. Nothing was changed." }
        } catch { problem = error.localizedDescription }
        look(); await measure()
    }
    func stopMoving() { running?.terminate() }

    /// Nil lets Transplant choose. Kept in the shared folder, where the tools read it.
    var cacheGB: Int? {
        get { access(keyPath: \.cacheGB); return (Port.savedJSON(URL(fileURLWithPath: place.home), "preferences.json")?["cacheGB"] as? NSNumber)?.intValue }
        set {
            withMutation(keyPath: \.cacheGB) {
                let home = URL(fileURLWithPath: place.home)
                var all = Port.savedJSON(home, "preferences.json") ?? [:]
                all["cacheGB"] = newValue
                do {
                    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
                    try JSONSerialization.data(withJSONObject: all).write(to: home.appending(path: "preferences.json"), options: .atomic)
                } catch { problem = "The limit could not be saved: \(error.localizedDescription)" }
            }
        }
    }
    func clearCache() async {
        guard !clearing, !busy(), !Demo.on else { if busy() { problem = "Wait for the build that is running, then try again." }; return }
        clearing = true; defer { clearing = false }
        let cache = URL(fileURLWithPath: place.cache)
        let why = await Task.detached { () -> String? in
            do { for f in try FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil) { try FileManager.default.removeItem(at: f) }; return nil }
            catch CocoaError.fileReadNoSuchFile { return nil }
            catch { return error.localizedDescription }
        }.value
        problem = why ?? ""
        await measure()
    }
}
