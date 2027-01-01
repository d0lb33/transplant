// A game in the app: what tools/port_setup.py found in its folder, the person's choices, and the build that is running.
import AppKit
import Observation
import UniformTypeIdentifiers

struct GameFile: Codable, Hashable, Identifiable {
    var name: String, path: String, bytes: Int64, on: Bool
    var askedBy: [String]   // files that ask for this one when they start
    var own: Bool           // Transplant has its own version, which it uses first
    var id: String { name.lowercased() }
    enum CodingKeys: String, CodingKey { case name, path, bytes, on, askedBy = "asked_by", own }
}

struct FileGroup: Codable, Hashable, Identifiable { var id: String, title: String, detail: String, files: [GameFile] }

struct Scan: Codable {
    struct Program: Codable, Hashable {
        var exe: String, why: String
        var opens: [String]?    // the programs it names, the likeliest game first
        var launcher: Bool?     // its name says it starts another program
        var problem: String?    // why it cannot start a game here, or empty
    }
    struct Steam: Codable {
        var files: [GameFile], appID: Int, choices: [String: String]
        enum CodingKeys: String, CodingKey { case files, appID = "app_id", choices }
    }
    struct Suggested: Codable {
        var steam: String, launch: String, touch: String, menuEscape: Bool, launcher: String?, libraries: [String: Bool]?
        enum CodingKeys: String, CodingKey { case steam, launch, touch, menuEscape = "menu_escape", launcher, libraries }
    }
    /// A library that the game needs and does not have.
    struct Lacking: Codable, Hashable, Identifiable {
        var name: String, product: String   // the Microsoft download it is part of, or ""
        var askedBy: [String], source: String   // where Transplant takes it from, or "" when it is nowhere
        var coming: Bool?                       // not here yet: the next build gets it from source
        var id: String { name }
        enum CodingKeys: String, CodingKey { case name, product, askedBy = "asked_by", source, coming }
    }
    struct Runtime: Codable { var needs: [Lacking], missing: [Lacking], absent: [String] }    // absent: parts of Windows

    var macProfile: String?
    var macArch: String?
    var runtime: Runtime?       // of a 32-bit game
    var folder: String, title: String, bits: Int, engine: String, bytes: Int64, count: Int, exe: String
    var programs: [Program], groups: [FileGroup], stop: String, notes: [String], preset: String
    var steam: Steam, suggested: Suggested, port: String
    var launcher: String?, launcherFiles: [GameFile]?   // what this scan looked at as the launcher, and its libraries
    var starterOptions: [String]?   // what an Unreal game's starter gives it (tools/unreal_starter.py)
    var libraries: Libraries?   // of a 64-bit game (Libraries.swift).
    enum CodingKeys: String, CodingKey {
        case folder, title, bits, engine, bytes, count, exe, programs, groups, stop, notes, preset, steam, suggested, port, launcher
        case launcherFiles = "launcher_files", starterOptions = "starter_options", runtime, libraries, macProfile = "mac_profile", macArch = "mac_arch"
    }
}

/// Values edited in the form. The tools merge them into the versioned configuration.
struct Settings: Codable, Equatable {
    var folder: String, exe: String, title: String, bits: Int, files: [String]
    var steam: String, steamAppID: Int, launch: String, touch: String, menuEscape: Bool
    var gameFiles: String   // blocks, plain, none or inside
    // Left out of the file for a game without a launcher
    var launcher: String?, skipLauncher: Bool?, launcherFiles: [String]?
    var macProfile: String?
    var macArch: String?
    var preparedShaders: Bool?      // left out: yes
    var deviceShaders: Bool?        // left out: no
    var libraries: [String: Bool]?  // of a 64-bit game: what differs from the suggestion.
    enum CodingKeys: String, CodingKey {
        case folder, exe, title, bits, files, steam, steamAppID = "steam_app_id", launch, touch
        case menuEscape = "menu_escape", gameFiles = "game_files"
        case launcher, skipLauncher = "skip_launcher", launcherFiles = "launcher_files"
        case preparedShaders = "prepared_shaders", deviceShaders = "device_shaders", libraries, macProfile = "mac_profile", macArch = "mac_arch"
    }
}

struct Finished: Codable {
    var app: String, ipa: String, zip: String, steam: String, added: [String]
    var zipBytes: Int64, gameFiles: String
    // Optional: only in a build for the Transplant app
    var variant: String?
    var package: String?, packageBytes: Int64?, packageID: String?, packageVersion: String?
    enum CodingKeys: String, CodingKey {
        case app, ipa, zip, steam, added, zipBytes = "zip_bytes", gameFiles = "game_files"
        case variant, package, packageBytes = "package_bytes", packageID = "package_id", packageVersion = "package_version"
    }
    var target: String { !(package ?? "").isEmpty ? "library" : app.isEmpty ? "iphone" : "mac" }
    /// What was made.
    var file: String { target == "library" ? package! : target == "mac" ? app : ipa }
    var isThere: Bool { Demo.on || FileManager.default.fileExists(atPath: file) }
}

/// How the Mac app's last run ended, from its log.
struct Ending: Codable, Equatable { var title: String, detail: String, advice: String, said: String, when: String }

struct Failure: LocalizedError { var errorDescription: String? }

/// Runs the tools that came with this app.
enum Tool {
    static func process(_ arguments: [String], tool: String = "port_setup.py", before: [String] = []) throws -> Process {
        let script = Places.engine.path + "/tools/" + tool
        guard FileManager.default.fileExists(atPath: script), FileManager.default.isExecutableFile(atPath: Places.python.path) else {
            throw Failure(errorDescription: "A part of Transplant is missing. Delete the app, then download it and drag it to Applications again.")
        }
        let places = MacPlaces(), p = Process()
        p.executableURL = Places.python
        p.arguments = ["-I", "-B", "-u", script] + before + arguments
        var env = Places.environment
        if env["DEVELOPER_DIR"] == nil, let xcode = places.developer, xcode != places.selected { env["DEVELOPER_DIR"] = xcode }     // Apple's command line tools are selected
        p.environment = env
        return p
    }

    /// Starts it. The semaphore is signaled when it ends: waitUntilExit can miss that on a thread that is not the main one, and
    /// then waits for good.
    static func start(_ p: Process) throws -> DispatchSemaphore {
        let ended = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in ended.signal() }
        try p.run()
        return ended
    }

    static func run(_ arguments: [String], input: Data? = nil) async throws -> Data {
        let p = try process(arguments), out = Pipe(), err = Pipe(), stdin = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = stdin
        let ended = try start(p)
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global().async {
                if let input { try? stdin.fileHandleForWriting.write(contentsOf: input) }
                try? stdin.fileHandleForWriting.close()
                nonisolated(unsafe) var said = Data()
                let reading = DispatchGroup()
                DispatchQueue.global().async(group: reading) { said = err.fileHandleForReading.readDataToEndOfFile() }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                reading.wait()
                ended.wait()
                if p.terminationStatus == 0 { done.resume(returning: data); return }
                let last = String(decoding: said, as: UTF8.self).split(separator: "\n").last.map(String.init)
                done.resume(throwing: Failure(errorDescription: last ?? "The tools stopped without saying why"))
            }
        }
    }
}

/// One long part of a build, such as compressing the game's files. unit: "count" or "percent", else bytes.
struct Step: Decodable, Equatable {
    var done: Int64, total: Int64, left: Int?, unit: String? = nil
    var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
    var words: String {
        let size = switch unit {
        case "count": "\(done.formatted()) of \(total.formatted())"
        case "percent": "\(Int(fraction * 100))%"
        default: "\(done.formatted(.byteCount(style: .file))) of \(total.formatted(.byteCount(style: .file)))"
        }
        guard let left else { return size }
        if left >= 7200 { return size + ", about \((Double(left) / 3600).formatted(.number.precision(.fractionLength(0...1)))) hours left" }
        return size + (left < 60 ? ", less than a minute left" : ", about \((left + 30) / 60) min left")
    }
}

/// progress.json in a port folder (tools/port_setup.py, Status): how far a build is, whoever started it, and how it ended.
struct Progress: Decodable {
    var target: String, pid: Int32, started: String, fraction: Double, words: String, log: Bool
    var done: Finished?, error: String?, stopped: Bool?, step: Step?
    enum CodingKeys: String, CodingKey { case target = "for", pid, started, fraction, words, log, done, error, stopped, step }

    var id: String { "\(pid) \(started)" }
    var ended: Bool { done != nil || error != nil || stopped == true }
    /// Whether the process that wrote it still runs. A later process with the same number began after the last write.
    func runs(written: Date) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && Double(info.pbi_start_tvsec) <= written.timeIntervalSince1970 + 1
    }
}

@MainActor @Observable final class Port: Identifiable, Hashable {
    enum Phase { case idle, building, done(Finished), failed(String) }

    var scan: Scan
    var readOnly = ""
    var configurationVersion = Port.schema
    var configuring = false
    var history = [String]()
    var configurationLocked: Bool { !readOnly.isEmpty || configuring }
    var activeSet: String { fileSet?.active ?? "" }
    var setError = ""
    var editingSet = false
    var fileSet: FileSet?
    private func readActiveSet() {
        fileSet = isMacGame ? nil : FileSet.kept(at: place, scan: scan, settings: settings)
    }
    var settings: Settings { didSet { if settings != oldValue, !reading { saveSoon() } } }
    var target = "mac"
    var phase = Phase.idle
    var fraction = 0.0
    var words = ""
    var step: Step?
    var log = [String]()
    var problem = ""       // the settings cannot be saved as they are
    var looking = false
    let place: URL
    private(set) var outside: Progress?    // a build that a terminal or an agent started, while it runs
    @ObservationIgnored private var seen: String?          // the build in progress.json that has been shown, or was over when the app opened
    @ObservationIgnored private var read = (file: Date.distantPast, log: UInt64(0), part: Data())
    @ObservationIgnored private var reading = false        // the settings come from the port folder, so they are not saved again
    private var running: Process?
    private var stopped = false
    private var removed = false
    private(set) var cover: Cover?          // the picture in the port folder. Without one, a cover is drawn from the title
    @ObservationIgnored private var coverDate: Date?
    private(set) var placeNote: PlaceNote?      // where the files were moved to (Place.swift)
    private(set) var away: String?              // the drive with them, while it is not connected
    private(set) var zipOnly = false            // the person had the folder removed, and the compressed zip has the game
    var moveEnded: MoveEnd?
    private(set) var made = [String: Finished]()         // the last finished build for each target, while its app or IPA is there
    private var saving: Task<Void, Never>?

    nonisolated static func == (a: Port, b: Port) -> Bool { a === b }
    nonisolated func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }

    init(scan: Scan) {
        self.scan = scan
        place = URL(fileURLWithPath: scan.port)
        let old = Port.kept(place)
        settings = old?.folder == scan.folder && old?.exe == scan.exe ? old! : Port.first(scan)
        target = Port.usual(scan)
        checkConfiguration()
        readActiveSet()
        lookForCover()
        lookForName()
        if !configurationLocked { saveSoon() }
    }

    /// A made-up game (Demo.swift). Nothing about it is saved.
    init(demo scan: Scan, settings: Settings, place: URL) {
        self.scan = scan; self.settings = settings; self.place = place
        target = scan.bits == 64 ? "library" : "mac"
    }

    init?(saved: URL) {
        guard let a = try? Data(contentsOf: saved.appending(path: "scan.json")), let scan = try? JSONDecoder().decode(Scan.self, from: a),
              FileManager.default.fileExists(atPath: saved.appending(path: "port.json").path)
        else { return nil }
        self.scan = scan; settings = Port.kept(saved) ?? Port.first(scan); place = saved
        checkConfiguration()
        target = Port.usual(scan)
        readActiveSet()
        lookForBuilds()
        lookForFiles()
        if made[target] == nil, let built = targets.first(where: { made[$0] != nil }) { target = built }
        lookForCover()
        lookForName()
    }

    /// This Mac first: it is there, and a build can be tried at once. A Mac game is for a device.
    static func usual(_ scan: Scan) -> String { scan.macProfile != nil ? "library" : "mac" }

    private func lookForBuilds() {
        for t in targets {
            if let d = try? Data(contentsOf: place.appending(path: "done-\(t).json")), let f = try? JSONDecoder().decode(Finished.self, from: d), f.isThere { made[t] = f }
        }
    }
    /// Library asks every few seconds, so a drive that comes or goes is seen without looking through it.
    func lookForFiles() {
        if Demo.on { return }
        let note = (try? Data(contentsOf: place.appending(path: "files.json"))).flatMap { try? JSONDecoder().decode(PlaceNote.self, from: $0) }
        if note != placeNote { placeNote = note }
        let only = !FileManager.default.fileExists(atPath: settings.folder) && FileManager.default.fileExists(atPath: place.appending(path: "kept.json").path)
        if only != zipOnly { zipOnly = only }
        let name = Disk.away(only ? blocksZip ?? settings.folder : settings.folder, note)
        if name != away { away = name }
    }
    func showAway(_ name: String) { away = name }        // Demo.swift
    func showZipOnly(_ on: Bool) { zipOnly = on }
    /// A move that was cut off, or a drive that may have another name now.
    var unsettled: Bool { ["moving.json", "leftovers.json", "unzipped"].contains { FileManager.default.fileExists(atPath: place.appending(path: $0).path) } }
    func settle() async {
        guard !configurationLocked, !building, !moving, !Demo.on else { return }
        _ = try? await Tool.run(["settle", place.path])
        filesMoved()
    }
    /// The tools changed where the settings and the finished builds say the files are.
    func filesMoved() {
        saving?.cancel()
        reading = true
        if let kept = Port.kept(place) { settings = kept }
        if let a = try? Data(contentsOf: place.appending(path: "scan.json")), let new = try? JSONDecoder().decode(Scan.self, from: a) { scan = new }
        reading = false
        readActiveSet()
        lookForBuilds()
        if case .done(let f) = phase, let now = made[f.target] { phase = .done(now) }
        lookForFiles()
    }

    static let schema = 3
    static func savedJSON(_ place: URL, _ file: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: place.appending(path: file)) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    func readHistory() {
        let folder = place.appending(path: "history")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        history = names.filter { name in
            !name.isEmpty && name.allSatisfy(\.isNumber) && FileManager.default.fileExists(atPath: folder.appending(path: name + "/port.json").path)
        }.sorted(by: >)
    }

    private func checkConfiguration() {
        let update = FileManager.default.fileExists(atPath: place.appending(path: ".configuration-pending").path)
        for file in ["port.json", "variants64.json"] where FileManager.default.fileExists(atPath: place.appending(path: file).path) {
            guard let json = Port.savedJSON(place, file) else { readOnly = "Cannot read \(file)."; return }
            let version = json["schemaVersion"] as? Int ?? 1
            if version > Port.schema {
                configurationVersion = version
                readOnly = "\(file) uses schema \(version). This app supports up to \(Port.schema). Open in a newer version of Transplant to edit."
                return
            }
        }
        readHistory()
        if update {
            configuring = true
            Task { await configure() }
        } else if FileManager.default.fileExists(atPath: place.appending(path: "port.json").path), Port.kept(place) == nil {
            readOnly = "This game’s settings could not be read."
        }
    }

    func configure(restore: String? = nil) async {
        guard !Demo.on, readOnly.isEmpty else { return }
        configuring = true
        defer { configuring = false }
        saving?.cancel()
        await saving?.value
        do {
            var args = ["configuration", place.path]
            if let restore { args += ["--restore", restore] }
            _ = try await Tool.run(args)
            filesMoved()
            if restore != nil { phase = .idle; problem = ""; setError = "" }
            readHistory()
        } catch {
            if restore == nil { readOnly = error.localizedDescription }
            else { problem = error.localizedDescription }
        }
    }

    /// The settings in a port folder. They stay there when a game leaves the list.
    static func kept(_ place: URL) -> Settings? {
        guard var values = savedJSON(place, "port.json") else { return nil }
        if let mode = values["steam"] as? [String: Any] { values["steam"] = mode["mode"] }
        if let arch = values["architecture"] as? String {
            values["bits"] = ["x64": 64, "x86": 32, "mac-arm64": 64, "mac-x86_64": 64][arch]
            if arch == "mac-x86_64" { values["mac_arch"] = "x86_64" }
        }
        guard let c = try? JSONSerialization.data(withJSONObject: values) else { return nil }
        return try? JSONDecoder().decode(Settings.self, from: c)
    }

    static func first(_ s: Scan) -> Settings {
        Settings(folder: s.folder, exe: s.exe, title: s.title, bits: s.bits,
                 files: (s.groups.flatMap(\.files) + s.steam.files).filter { $0.on && $0.id != "steam_api.dll" }.map(\.name),
                 steam: s.suggested.steam, steamAppID: s.steam.appID, launch: s.suggested.launch, touch: s.suggested.touch,
                 menuEscape: s.suggested.menuEscape, gameFiles: s.macProfile == nil ? "blocks" : "inside", macProfile: s.macProfile,
                 macArch: s.macArch == "x86_64" ? s.macArch : nil, libraries: s.suggested.libraries)
    }

    /// The program that runs before the game in a build, or "".
    var launcher: String { settings.skipLauncher == true ? "" : settings.launcher ?? "" }
    var launcherGroup: FileGroup? {
        guard !launcher.isEmpty, let files = scan.launcherFiles, !files.isEmpty else { return nil }
        return FileGroup(id: "launcher", title: "Launcher files", detail: "For \((launcher as NSString).lastPathComponent). Files of the game that it does not mention start switched off", files: files)
    }
    /// Programs that can start this one. One that cannot run here is left out, and the scan's notes say why.
    var starters: [Scan.Program] { scan.bits == 32 ? scan.programs.filter { $0.exe != settings.exe && $0.problem ?? "" == "" } : [] }
    /// A launcher to offer, and the game it would start: the program picked now, if it names another, else the scan's guess.
    var offer: (launcher: String, game: String)? {
        guard settings.launcher == nil, scan.bits == 32 else { return nil }
        if let now = scan.programs.first(where: { $0.exe == settings.exe }), now.launcher == true, now.problem == "", let game = now.opens?.first { return (now.exe, game) }
        guard let guess = scan.suggested.launcher, !guess.isEmpty else { return nil }
        return (guess, settings.exe)
    }

    enum Status: String { case notBuilt = "Not built", building = "Building", ready = "Ready", attention = "Needs attention", away = "Not connected", moving = "Moving" }
    var status: Status {
        if building { return .building }
        if moving { return .moving }
        if away != nil { return .away }
        if !readOnly.isEmpty || !problem.isEmpty || !buildProblem.isEmpty { return .attention }
        if case .failed = phase { return .attention }
        if made.values.contains(where: { ($0.variant ?? "") == activeSet }) || macApp != nil { return .ready }
        return missing.isEmpty ? .notBuilt : .attention
    }
    var buildProblem: String {
        if activeSet.isEmpty { return scan.stop }
        if fileSet?.steam == "bridge" { return "The Mac client bridge needs the desktop Mac builder (--for desktop). Choose another Steam option to build here." }
        if let set = fileSet, set.active == activeSet {
            if set.steam == "account" && (set.appID ?? 0) <= 0 { return "Enter the Steam App ID in Settings." }
            if set.deferred != true && !set.problem.isEmpty { return set.problem }
        }
        if settings.gameFiles == "none", fileSet?.files?.isEmpty == false { return "Under Game Files, choose a zip or Inside the app, so that the added files go along." }
        return ""
    }
    var canBuild: Bool { !configurationLocked && !editingSet && !building && !looking && !moving && away == nil && buildProblem.isEmpty }
    /// What a game can be built for.
    var isMacGame: Bool { scan.macProfile != nil }
    var targets: [String] { isMacGame ? ["library"] : ["mac", "library", "iphone"] }
    /// What the picker calls each target.
    static func name(_ target: String) -> String { ["mac": "This Mac", "library": "iPhone and iPad", "iphone": "Separate App"][target] ?? target }
    /// The finished game for the Transplant app, and its files if they are apart, ready to send.
    var parcels: [Parcel] {
        guard let f = finished("library"), f.isThere, let id = f.packageID else { return [] }
        let version = f.packageVersion ?? ""
        return [Parcel(kind: .game, file: URL(fileURLWithPath: f.file), game: id, version: version)]
            + (f.zip.isEmpty || !(Demo.on || FileManager.default.fileExists(atPath: f.zip)) ? [] : [Parcel(kind: .files, file: URL(fileURLWithPath: f.zip), game: id, version: version)])
    }
    /// The game's name in the Transplant app on a device.
    var appID: String? { made["library"]?.packageID }
    func finished(_ target: String) -> Finished? {
        guard let result = made[target], (result.variant ?? "") == activeSet else { return nil }
        return result
    }
    /// Whether there is something to open or show for the target that is picked.
    var hasResult: Bool { target == "mac" ? macApp != nil : finished(target) != nil }
    func finish(_ f: Finished) {
        phase = .done(f)
        made[f.target] = f
        Task { await SpaceUse.shared.look(after: true) }
    }

    /// What the person calls the game. settings.title stays: builds are named after it, and a game keeps its saves under that name.
    /// Kept with when it was chosen, as a cover is, and the later one wins between this Mac and a device (Nearby.names).
    private(set) var named: GameName?
    private var nameFile: URL { place.appending(path: "name.json") }
    var title: String { named.flatMap { $0.name.isEmpty ? nil : $0.name } ?? settings.title }
    var renamed: Bool { title != settings.title }
    private func lookForName() { named = (try? Data(contentsOf: nameFile)).flatMap { try? JSONDecoder().decode(GameName.self, from: $0) } }
    /// An empty name is the first one again.
    func rename(_ text: String) {
        let clean = GameName.clean(text), name = clean == settings.title ? "" : clean
        guard name != named?.name ?? "" else { return }
        keep(GameName(name: name, at: max(Int64(Date.now.timeIntervalSince1970 * 1000), (named?.at ?? 0) + 1)))
    }
    func takeName(_ n: GameName) { if n.at > named?.at ?? 0 { keep(GameName(name: GameName.clean(n.name), at: n.at)) } }
    private func keep(_ n: GameName) {
        do {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try JSONEncoder().encode(n).write(to: nameFile, options: .atomic)
            named = n
        } catch { problem = "The name could not be saved: \(error.localizedDescription)" }
    }

    /// When the launch options were changed, so that the later change wins between this Mac and a device (SaveSync.swift). They are in
    /// what is built here, and a device can start its game with others. own: a device went back to the ones the game was built with.
    private struct LaunchNote: Codable, Equatable { var line: String, at: Int64, own: Bool? = nil }
    private var launchFile: URL { place.appending(path: "launch-changed.json") }
    @ObservationIgnored private var launchNote: LaunchNote?
    @ObservationIgnored private var typed: String?       // they were these a second ago, so the person is done typing
    /// Asked every second. nil: never changed.
    func launchChange() -> (line: String?, at: Int64)? {
        guard !isMacGame else { return nil }
        let line = settings.launch
        var note = launchNote ?? (try? Data(contentsOf: launchFile)).flatMap { try? JSONDecoder().decode(LaunchNote.self, from: $0) } ?? LaunchNote(line: line, at: 0)
        if note.line != line, typed == line { note = LaunchNote(line: line, at: max(Int64(Date.now.timeIntervalSince1970 * 1000), note.at + 1)) }
        typed = line
        keep(note)
        return note.at > 0 ? (note.own == true ? nil : note.line, note.at) : nil
    }
    func takeLaunch(_ line: String?, at: Int64) {
        guard launchNote != nil, at > launchNote!.at, !building, !moving else { return }        // it comes again
        if let line { settings.launch = line }
        typed = nil
        keep(LaunchNote(line: settings.launch, at: at, own: line == nil ? true : nil))
    }
    private func keep(_ note: LaunchNote) {
        if note != launchNote { try? JSONEncoder().encode(note).write(to: launchFile, options: .atomic) }
        launchNote = note
    }

    /// The cover is a copy in the port folder, which Git ignores. tools/port_setup.py gives it to the build.
    private var coverFile: URL { place.appending(path: "cover.jpg") }
    /// When the cover was chosen, in ms since 1970, less than 0 if it was taken away then, and 0 if there never was one. The later
    /// one wins between this Mac and a device (Nearby.covers). It is kept with the file's date, which tells of a cover that something else put there.
    private struct CoverNote: Codable, Equatable { var at: Int64, file: Int64? }
    private var coverNoteFile: URL { place.appending(path: "cover-changed.json") }
    @ObservationIgnored private var coverNote: CoverNote?
    var coverAt: Int64 { coverNote?.at ?? 0 }
    private var coverPicture: URL? { ["cover.jpg", "cover.png", "cover.heic"].map { place.appending(path: $0) }.first { FileManager.default.fileExists(atPath: $0.path) } }
    private func noteCover(_ at: Int64? = nil) {
        let file = coverPicture.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }.map { Int64($0.timeIntervalSince1970 * 1000) }
        let was = coverNote ?? (try? Data(contentsOf: coverNoteFile)).flatMap { try? JSONDecoder().decode(CoverNote.self, from: $0) }
        var note = was ?? CoverNote(at: file ?? 0, file: file)
        if let at { note = CoverNote(at: at, file: file) } else if let was, was.file != file {
            let now = max(Int64(Date.now.timeIntervalSince1970 * 1000), Int64(was.at.magnitude) + 1)
            note = CoverNote(at: file == nil ? -now : now, file: file)
        }
        coverNote = note
        if note != was, note.at != 0 { try? JSONEncoder().encode(note).write(to: coverNoteFile, options: .atomic) }
    }
    /// For a device: a JPEG, whatever the person put there.
    var coverData: Data? {
        guard let u = coverPicture, let d = try? Data(contentsOf: u) else { return nil }
        return u.pathExtension == "jpg" && d.count < 2 << 20 ? d : Cover.jpeg(d)
    }
    /// The one a device has. The picture it replaces goes to the Trash.
    func takeCover(_ data: Data?, at: Int64) {
        if let data, Cover(data) == nil { return }
        let kept = problem
        removeCover()
        if let data { do { try data.write(to: coverFile, options: .atomic) } catch { problem = "The cover from your device could not be saved: \(error.localizedDescription)"; return } }
        problem = kept
        noteCover(at)
        coverDate = nil
        lookForCover()
    }
    func lookForCover() {
        if !Demo.on { noteCover() }
        let file = ["cover.jpg", "cover.png", "cover.heic"].map { place.appending(path: $0) }.first { FileManager.default.fileExists(atPath: $0.path) }
        let date = file.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }
        guard date != coverDate || (date == nil && cover != nil) else { return }
        coverDate = date
        cover = file.flatMap { try? Data(contentsOf: $0) }.flatMap(Cover.init)
    }
    func setCover(_ data: Data?) {
        guard let data, let jpeg = Cover.jpeg(data) else { problem = "That is not a picture Transplant can read"; return }
        do {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try jpeg.write(to: coverFile, options: .atomic)
            for other in ["cover.png", "cover.heic"] { try? FileManager.default.removeItem(at: place.appending(path: other)) }
            coverDate = nil
            problem = ""
            lookForCover()
        } catch { problem = "The cover could not be saved: \(error.localizedDescription)" }
    }
    /// To the Trash: a picture that was pasted may be nowhere else.
    func removeCover() {
        do {
            for name in ["cover.jpg", "cover.png", "cover.heic"] {
                let file = place.appending(path: name)
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                if Demo.on { try FileManager.default.removeItem(at: file) } else { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
            }
            lookForCover()
        } catch { problem = "The cover could not be removed: \(error.localizedDescription)" }
    }
    func chooseCover() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.message = "Choose a cover for \(title). Transplant keeps its own copy"; p.prompt = "Use as Cover"
        if p.runModal() == .OK, let url = p.url { setCover(try? Data(contentsOf: url)) }
    }
    func pasteCover() { setCover(Cover.pasted()) }

    var building: Bool { if case .building = phase { true } else { false } }
    func isOn(_ f: GameFile) -> Bool { settings.files.contains { $0.lowercased() == f.id } }
    /// The files being translated that ask for this one when they start, unless Transplant answers for it.
    func askers(_ f: GameFile) -> [String] {
        f.own ? [] : f.askedBy.filter { a in a == (settings.exe as NSString).lastPathComponent.lowercased() || settings.files.contains { $0.lowercased() == a } }
    }
    func set(_ f: GameFile, _ on: Bool) {
        settings.files.removeAll { $0.lowercased() == f.id }
        if on { settings.files.append(f.name) }
    }
    func set(_ g: FileGroup, _ on: Bool) {
        var files = settings.files.filter { n in !g.files.contains { $0.id == n.lowercased() } }
        if on { files += g.files.map(\.name) }
        settings.files = files
    }
    func isOnForLauncher(_ f: GameFile) -> Bool { (settings.launcherFiles ?? []).contains { $0.lowercased() == f.id } }
    func setForLauncher(_ files: [GameFile], _ on: Bool) {
        let kept = (settings.launcherFiles ?? []).filter { n in !files.contains { $0.id == n.lowercased() } }
        settings.launcherFiles = kept + (on ? files.map(\.name) : [])
    }
    func launcherAskers(_ f: GameFile) -> [String] {
        f.own ? [] : f.askedBy.filter { a in a == (launcher as NSString).lastPathComponent.lowercased() || (settings.launcherFiles ?? []).contains { $0.lowercased() == a } }
    }
    var total: Int { 1 + settings.files.count + (settings.steam == "game" ? 1 : 0) + (launcher.isEmpty ? 0 : 1 + (settings.launcherFiles ?? []).count) }

    /// The program, launcher and files of the build, by lowercase name.
    private var translated: Set<String> {
        var names = settings.files + [(settings.exe as NSString).lastPathComponent]
        if settings.steam == "game" { names.append("steam_api.dll") }
        names += includedLibraries.map(\.name)
        if !launcher.isEmpty { names += (settings.launcherFiles ?? []) + [(launcher as NSString).lastPathComponent] }
        return Set(names.map { $0.lowercased() })
    }
    /// Those that a file which is on asks for, or another of these does.
    private func wanted(_ all: [Scan.Lacking]) -> [Scan.Lacking] {
        let on = translated.union((scan.runtime?.needs ?? []).map(\.name))
        return all.filter { !on.isDisjoint(with: $0.askedBy) }
    }
    var added: [Scan.Lacking] { wanted(scan.runtime?.needs ?? []).filter { !$0.source.isEmpty && $0.coming != true } }
    /// The next build gets these from Microsoft (tools/ms_download.py).
    var coming: [Scan.Lacking] { wanted(scan.runtime?.needs ?? []).filter { $0.coming == true } }
    /// Microsoft's, and what the program itself asks for.
    var missing: [Scan.Lacking] { wanted((scan.runtime?.needs ?? []).filter(\.source.isEmpty) + (scan.runtime?.missing ?? []).filter { $0.askedBy.contains(program) }) }
    /// Asked for by a part of the game only. Many games ship without some.
    var unsure: [Scan.Lacking] { wanted((scan.runtime?.missing ?? []).filter { !$0.askedBy.contains(program) }) }
    private var program: String { (settings.exe as NSString).lastPathComponent.lowercased() }

    /// Microsoft's installer, or the library itself, for one that is missing. Nothing goes in the game folder.
    func addMissing() async {
        if Demo.on { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = ["exe", "msi", "cab", "dll"].compactMap { UTType(filenameExtension: $0) }
        let missing = missing + coming, products = Set(missing.map(\.product).filter { !$0.isEmpty }).sorted()
        p.message = products.isEmpty ? "Choose \(missing.map(\.name).formatted())" : "Choose the installer of \(products.formatted()), or the file itself"
        p.prompt = "Add"
        guard p.runModal() == .OK, let url = p.url else { return }
        await addMissing(from: url)
    }
    func addMissing(from url: URL) async {
        saving?.cancel()
        guard await save() else { return }
        do { _ = try await Tool.run(["add", place.path, url.path]); await look() } catch { problem = error.localizedDescription }
    }

    /// The app that the last Mac build made.
    var macApp: URL? {
        if !activeSet.isEmpty {
            guard let done = finished("mac"), done.isThere else { return nil }
            return URL(fileURLWithPath: done.app)
        }
        if Demo.on { return finished("mac").map { URL(fileURLWithPath: $0.app) } }
        let products = game.appending(path: "Builds/macOS/App/Derived/Build/Products/Release-maccatalyst")
        return (try? FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil))?.first { $0.pathExtension == "app" }
    }
    var playing = false     // the game that open() started
    var closed = false      // it was, and has ended since
    var ending: Ending?
    var asking = false
    private var watch: Task<Void, Never>?

    /// The game takes its launch options from here (ios/LaunchOptions.h), so changing them needs no new build. mods: false leaves them out once.
    func open(mods: Bool = true) async {
        guard let app = macApp, !playing else { return }
        let files = Demo.on ? .none : macFiles
        if let why = files.trouble {
            let ask = NSAlert()
            ask.messageText = why.title; ask.informativeText = why.text
            ask.addButton(withTitle: "Cancel"); ask.addButton(withTitle: "Open Anyway")
            guard ask.runModal() == .alertSecondButtonReturn else { return }
        }
        guard await SaveSync.shared.ready(self) else { return }
        ending = nil; closed = false; problem = ""
        if Demo.on { playing = true; try? await Task.sleep(for: .seconds(3)); playing = false; closed = true; return }
        do {
            let game = try await NSWorkspace.shared.openApplication(at: app, configuration: opening(mods, files.url))
            let id = game.processIdentifier      // -1 once it has ended
            watch?.cancel()
            playing = true
            // The process itself is asked. A notification of its end can be missed, and Open would stay off
            watch = Task { [weak self] in
                while id > 0, !game.isTerminated, kill(id, 0) == 0 {
                    try? await Task.sleep(for: .seconds(1))
                    if Task.isCancelled { return }
                }
                self?.playing = false; self?.closed = true
                if let self { SaveSync.shared.closed(self) }
            }
        } catch { SaveSync.shared.closed(self); problem = "The game could not be opened: \(error.localizedDescription)" }
    }

    struct MacFiles { var url: URL?, trouble: (title: String, text: String)?; static var none: MacFiles { .init() } }
    /// Where the last Mac build's game files are, unless they are inside the app: the zip it made, else an earlier one or the folder.
    var macFiles: MacFiles {
        guard let d = try? Data(contentsOf: place.appending(path: "done-mac.json")), let f = try? JSONDecoder().decode(Finished.self, from: d), f.gameFiles != "inside" else { return .none }
        let there = FileManager.default.fileExists(atPath:)
        guard !f.zip.isEmpty else { return .init(url: (zipFiles.first(where: there) ?? (there(settings.folder) ? settings.folder : nil)).map { URL(fileURLWithPath: $0) }) }
        if there(f.zip) { return .init(url: URL(fileURLWithPath: f.zip)) }
        if let drive = Disk.away(f.zip, placeNote) { return .init(trouble: ("Connect \(drive) to play \(title)", "The game’s zip is on that drive.")) }
        return .init(trouble: ("The zip of \(title) is gone", "It was at \((f.zip as NSString).abbreviatingWithTildeInPath). Put it back, or choose Build Again to make a new one."))
    }

    /// What the game shows and how it runs on this Mac (Picture), by the names of the game's own settings. One that is not here stays as it was in the game.
    var picture: [String: Int] {
        get { chosenPicture ?? [:] }
        set {
            chosenPicture = newValue
            do { try JSONEncoder().encode(newValue).write(to: pictureFile, options: .atomic) } catch { problem = "The picture settings could not be saved: \(error.localizedDescription)" }
        }
    }
    private var pictureFile: URL { place.appending(path: "picture.json") }
    private var chosenPicture: [String: Int]?
    func readPicture() { if chosenPicture == nil { chosenPicture = (try? Data(contentsOf: pictureFile)).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } } }
    /// macOS lets arguments stand in front of what an app has saved, so that a game that is built already takes them too.
    var pictureArguments: [String] { Picture.all.flatMap { one in picture[one.key].map { ["-" + one.key, String($0)] } ?? [] } }

    private func opening(_ mods: Bool, _ files: URL?) -> NSWorkspace.OpenConfiguration {
        let how = NSWorkspace.OpenConfiguration()
        how.environment = ["DAISY_OPTIONS": settings.launch]
        readPicture()
        how.arguments = pictureArguments
        // The game is in a sandbox. A bookmark carries this app's permission for the file along (DaisyGameSource given)
        if let mark = try? files?.bookmarkData() { how.environment["DAISY_GAME_FILES"] = mark.base64EncodedString() }
        if !mods { how.environment["DAISY_NO_MODS"] = "1" }
        return how
    }

    /// Reads the game's log. macOS can ask first, since that is another app's data, so this waits for the person's click.
    func findOut() async {
        asking = true
        defer { asking = false }
        if Demo.on { ending = Demo.ending; closed = false; return }
        do { ending = try JSONDecoder().decode(Ending.self, from: try await Tool.run(["why", place.path])); closed = false; problem = "" }
        catch { problem = error.localizedDescription }
    }

    private func saveSoon() {
        guard !configurationLocked else { return }
        saving?.cancel()
        saving = Task { try? await Task.sleep(for: .milliseconds(400)); if !Task.isCancelled { _ = await save() } }
    }

    /// A first edit can arrive before the new port or its Steam settings have been saved.
    func flushSettings() async -> Bool {
        saving?.cancel()
        await saving?.value
        if Port.kept(place) == settings && FileManager.default.fileExists(atPath: place.appending(path: "scan.json").path) { return true }
        return await save()
    }

    func save() async -> Bool {
        if configurationLocked || removed { return false }
        if Demo.on { problem = settings.title.trimmingCharacters(in: .whitespaces).isEmpty ? "Give the game a name" : ""; return problem.isEmpty }
        var sent = settings
        if sent.steam != "game" { sent.files.removeAll { n in scan.steam.files.contains { $0.id == n.lowercased() } } }
        do {
            struct Form: Encodable { var settings: Settings; var scan: Scan }
            _ = try await Tool.run(["save", place.path], input: JSONEncoder().encode(Form(settings: sent, scan: scan)))
            if removed { return false }
            readHistory()
            problem = ""
            Task { await foresee() }
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    /// Run a program before the game, or none (""). The game stays the one picked if the launcher names it, or names none.
    func start(with first: String) async {
        let names = scan.programs.first { $0.exe == first }?.opens ?? []
        await look(program: first.isEmpty || names.isEmpty || names.contains(settings.exe) ? nil : names[0], launcher: first)
    }

    /// Look at the folder again. Choices that still apply stay. Another program starts from its own suggestions.
    func look(program: String? = nil, launcher: String? = nil, skip: Bool? = nil) async {
        guard !configurationLocked else { return }
        looking = true
        defer { looking = false }
        if Demo.on { try? await Task.sleep(for: .seconds(1)); if let program { settings.exe = program }; return }
        do {
            let game = program ?? settings.exe, first = (launcher ?? settings.launcher).flatMap { $0.isEmpty || $0 == game ? nil : $0 }
            let skipping = first != nil && (skip ?? (first == settings.launcher && settings.skipLauncher == true))
            var asked = ["scan", settings.folder, "--exe", game, "--port", place.path]
            if let first, !skipping { asked += ["--launcher", first] }
            var found = try JSONDecoder().decode(Scan.self, from: try await Tool.run(asked))
            found.port = place.path
            let old = settings, before = Set((scan.groups.flatMap(\.files) + scan.steam.files).map(\.id))
            var new = Port.first(found)
            if program == nil {
                let now = found.groups.flatMap(\.files) + found.steam.files
                new.files = now.filter { f in before.contains(f.id) ? isOn(f) : f.on && f.id != "steam_api.dll" }.map(\.name)
                let fallback = found.suggested.steam
                new.steam = found.steam.choices[old.steam] == "" ? old.steam : (found.steam.choices[fallback] == "" ? fallback : "none")
                new.steamAppID = found.steam.appID != 0 ? found.steam.appID : old.steamAppID
                new.launch = old.launch; new.touch = old.touch
                new.menuEscape = old.menuEscape
                new.libraries = old.libraries
            }
            new.title = old.title; new.gameFiles = old.gameFiles; new.preparedShaders = old.preparedShaders; new.deviceShaders = old.deviceShaders
            if let first, found.bits == 32 {
                new.launcher = first; new.skipLauncher = skipping ? true : nil
                let same = first == old.launcher && old.launcherFiles != nil
                let known = scan.launcher == first ? Set((scan.launcherFiles ?? []).map(\.id)) : nil     // nil: skipped until now
                new.launcherFiles = skipping ? (same ? old.launcherFiles : nil)
                    : (found.launcherFiles ?? []).filter { f in same && known?.contains(f.id) ?? true ? isOnForLauncher(f) : f.on }.map(\.name)
            }
            scan = found; settings = new
            readActiveSet()
            saveSoon()
        } catch { problem = error.localizedDescription }
    }

    /// Looks for a build that this app did not start, or how far it is. Library asks every second.
    func follow() {
        guard outside != nil || !building, !removed, !Demo.on else { return }
        let file = place.appending(path: "progress.json")
        guard let written = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else {
            if outside != nil { over(.failed("The build's progress is gone")) } else { seen = seen ?? "" }
            return
        }
        guard outside != nil || written != read.file else { return }     // nothing new, and nothing runs
        guard let now = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode(Progress.self, from: $0) }) else { return }
        read.file = written
        let runs = !now.ended && now.runs(written: written)
        if now.id != seen {
            let first = seen == nil
            seen = now.id
            if first && !runs {                 // it was over before the app opened
                if let done = now.done, done.isThere { target = now.target; finish(done) }
                else if let why = now.error { target = now.target; phase = .failed(why) }
                return
            }
            saving?.cancel()
            reading = true                      // what it builds, which may have been changed outside too
            if let kept = Port.kept(place) { settings = kept }
            if let a = try? Data(contentsOf: place.appending(path: "scan.json")), let new = try? JSONDecoder().decode(Scan.self, from: a) { scan = new }
            reading = false
            target = now.target; phase = .building; fraction = 0; log = []; ending = nil; closed = false; problem = ""
            read.log = 0; read.part = Data()
            outside = now
        }
        guard outside != nil else { return }
        fraction = now.fraction; words = now.words; step = now.step
        if now.log { readLog(now.target) }
        if let done = now.done { over(.done(done)) }
        else if let why = now.error { over(.failed(why)) }
        else if now.stopped == true { over(.idle) }
        else if runs { outside = now }
        else { over(.failed("The build was ended before it finished")) }
    }
    private func over(_ how: Phase) { outside = nil; if case .done(let f) = how { finish(f) } else { phase = how } }

    /// The end of the last build's log, for one that was over before the app opened.
    func openLog() {
        guard log.isEmpty, !Demo.on else { return }
        read.log = 0; read.part = Data()
        readLog(target)
    }

    /// The lines that the log has gained.
    private func readLog(_ target: String) {
        guard let file = try? FileHandle(forReadingFrom: place.appending(path: target + ".log")) else { return }
        defer { try? file.close() }
        let end = (try? file.seekToEnd()) ?? 0
        if end < read.log { read.log = 0; read.part = Data() }
        if end - read.log > 300_000 { read.log = end - 300_000; read.part = Data() }
        try? file.seek(toOffset: read.log)
        guard let new = try? file.readToEnd(), !new.isEmpty else { return }
        read.log += UInt64(new.count)
        read.part += new
        guard let last = read.part.lastIndex(of: 10) else { return }
        log += String(decoding: read.part[..<last], as: UTF8.self).components(separatedBy: "\n")
        read.part = Data(read.part[(last + 1)...])
        if log.count > 1500 { log.removeFirst(log.count - 1000) }
    }

    /// What a build for each system would find in the cache.
    private(set) var forecasts: [String: Forecast] = [:]
    var forecast: Forecast? { forecasts[target] }
    func foresee() async {
        guard !isMacGame, !building else { return }
        if Demo.on { forecasts = Demo.forecasts(self); return }
        if let d = try? await Tool.run(["forecast", place.path]), let f = try? JSONDecoder().decode([String: Forecast].self, from: d) { forecasts = f }
    }

    /// asked: the queue asked about the cache when the game was added (Queue.swift). False: it did not begin.
    @discardableResult func build(asked: Bool = false) async -> Bool {
        guard !building, !moving, await ThisMac.shared.ready(), !building, !moving else { return false }
        if !asked, !isMacGame, !Demo.on {
            await foresee()
            guard await BuildCache.shared.roomFor(adds: forecast?.adds ?? 0), !building, !moving else { return false }
        }
        saving?.cancel()
        phase = .building; fraction = 0; words = "Reading the game"; step = nil; log = []; stopped = false; ending = nil; closed = false
        guard await save() else { phase = .failed(problem); return true }
        if stopped { phase = .idle; return true }
        if Demo.on { await Demo.build(self); if stopped { phase = .idle } else if title == Demo.failing { phase = .failed("Could not translate physics.dll") } else { finish(Demo.finished(target, settings.title)) }; return true }
        do {
            let p = try Tool.process(["build", place.path, "--for", target]), pipe = Pipe()
            p.standardOutput = pipe; p.standardError = pipe; p.standardInput = FileHandle.nullDevice
            let ended = try Tool.start(p)
            running = p
            var last = "", finished: Finished?
            for try await line in pipe.fileHandleForReading.bytes.lines {
                if line.hasPrefix("@P ") {
                    let part = line.split(separator: " ", maxSplits: 3).map(String.init)
                    if part.count == 4 { fraction = max(fraction, Double(part[2]) ?? 0); words = part[3]; step = nil }
                } else if line.hasPrefix("@S ") {
                    struct Now: Decodable { var fraction: Double, words: String }
                    let data = Data(line.dropFirst(3).utf8)
                    if let now = try? JSONDecoder().decode(Now.self, from: data) { fraction = max(fraction, now.fraction); words = now.words; step = try? JSONDecoder().decode(Step.self, from: data) }
                } else if line.hasPrefix("@DONE ") {
                    finished = try? JSONDecoder().decode(Finished.self, from: Data(line.dropFirst(6).utf8))
                } else {
                    last = line
                    log.append(line)
                    if log.count > 1500 { log.removeFirst(500) }
                }
            }
            await withCheckedContinuation { c in DispatchQueue.global().async { ended.wait(); c.resume() } }
            running = nil
            follow(own: p.processIdentifier)
            if stopped { phase = .idle } else if p.terminationStatus == 0, let finished { finish(finished) } else { phase = .failed(last) }
        } catch { running = nil; phase = .failed(error.localizedDescription) }
        return true
    }

    /// This app's own build is in progress.json too, and is not to be shown again as one from outside.
    private func follow(own pid: Int32) {
        guard let data = try? Data(contentsOf: place.appending(path: "progress.json")),
              let now = try? JSONDecoder().decode(Progress.self, from: data), now.pid == pid else { return }
        seen = now.id
    }

    func stop() {
        if let build = outside {
            let ask = NSAlert()
            ask.messageText = "Stop this build of \(title)?"
            ask.informativeText = "A terminal or an agent started it, and may be waiting for it. Finished parts are kept."
            ask.addButton(withTitle: "Keep building"); ask.addButton(withTitle: "Stop")
            if ask.runModal() == .alertSecondButtonReturn, outside?.id == build.id { kill(build.pid, SIGTERM) }
        } else { stopped = true; running?.terminate() }
    }

    var exporting = false
    /// Settings, logs and a summary in one zip, for someone who can help. No game files.
    func export() async {
        if Demo.on { return }
        let p = NSSavePanel()
        let day = Date.now.formatted(.iso8601.year().month().day())
        p.nameFieldStringValue = title.replacing("/", with: "-").replacing(":", with: "-") + " report " + day + ".zip"
        p.allowedContentTypes = [.zip]
        p.message = "Settings and logs, without game files"; p.prompt = "Export"
        guard p.runModal() == .OK, let url = p.url else { return }
        if await export(to: url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
    func export(to url: URL) async -> Bool {
        exporting = true
        defer { exporting = false }
        if !building { saving?.cancel(); guard await save() else { return false } }
        do {
            _ = try await Tool.run(["export", place.path, url.path, "--replace"])   // the panel asked about an existing file
            return true
        } catch { problem = "The export failed: \(error.localizedDescription)"; return false }
    }

    /// Everything of this game in the shared folder: its copy, settings and builds.
    var game: URL { place.lastPathComponent == "Settings" ? place.deletingLastPathComponent() : place }
    var hasBuild: Bool { FileManager.default.fileExists(atPath: game.path) }

    /// Off the list. Everything stays, or goes to the Trash together. The folder the game came from is never touched.
    func remove(trash: Bool) async throws {
        guard !configurationLocked else { throw Failure(errorDescription: "The configuration is read-only.") }
        if Demo.on { return }
        removed = true
        saving?.cancel()
        await saving?.value
        do {
            let list = place.appending(path: "scan.json")   // what puts a game on the list. Adding the game makes it again
            if trash && hasBuild { try FileManager.default.trashItem(at: game, resultingItemURL: nil) }
            else if FileManager.default.fileExists(atPath: list.path) { try FileManager.default.removeItem(at: list) }
        } catch { removed = false; throw error }
    }
}

@MainActor @Observable final class Library {
    /// What the library shows when no game is open.
    enum Shelf: String, CaseIterable, Identifiable {
        case all = "All Games", ready = "Ready", notBuilt = "Not Built", attention = "Needs Attention"
        var id: String { rawValue }
        var symbol: String { ["All Games": "square.grid.2x2", "Ready": "checkmark.circle", "Not Built": "hammer"][rawValue] ?? "exclamationmark.triangle" }
        @MainActor func holds(_ p: Port) -> Bool {
            switch self {
            case .all: true
            case .ready: p.status == .ready
            case .notBuilt: p.status == .notBuilt || p.status == .building || p.status == .moving
            case .attention: p.status == .attention || p.status == .away
            }
        }
    }
    struct Sheet: Identifiable { enum Kind { case log, send, mods }; var kind: Kind, port: Port; var id: String { "\(kind)" } }

    var ports = [Port]()
    var selected: Port? { didSet { device = nil; page = nil } }      // the game whose page is open, or nil for the library
    enum Place: Hashable { case new, one(String) }
    private(set) var device: Place?     // the page of a device is open instead
    var deviceTab = DevicePage.Tab.send
    var forgetting: Device?
    func show(_ d: Place) { selected = nil; device = d }
    enum Page { case builds, storage }
    private(set) var page: Page?        // one of these is open instead
    var addingBuilds = false            // the sheet that takes many games
    func showBuilds() { show(.builds) }
    func showStorage() { show(.storage) }
    private func show(_ p: Page) {
        selected = nil; search = ""; page = p
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.makeKeyAndOrderFront(nil)
    }
    var shelf = Shelf.all
    var search = ""
    var removing: Port?      // the one being asked about
    var sheet: Sheet?
    var choosing: SaveSync.Choice?       // the saves that the person is asked about
    var welcoming = false    // the first pages again, from the Help menu
    struct Newer { var url: URL, title: String }
    var newer: Newer?        // a different version of a game that is here was dropped
    var gettingApp = false   // the sheet with the app for iPhone and iPad
    var adding: String?      // the folder being looked through
    var problem: String? { didSet { problemTitle = "Something Went Wrong" } }
    private(set) var problemTitle = "Something Went Wrong"
    private var games: URL { URL(fileURLWithPath: Places.now.games) }

    init() {
        if Demo.on { ports = Demo.ports(); return }
        look()
        SharedFolder.shared.busy = { [weak self] in Mover.shared.busy || PhoneApp.shared.making || BuildQueue.shared.busy || self?.ports.contains(where: \.building) == true || self?.adding != nil }
        SharedFolder.shared.changed = { [weak self] in self?.selected = nil; self?.ports = []; self?.look() }
        let near = Nearby.shared
        near.covers = { [weak self] in Dictionary((self?.ports ?? []).compactMap { p in p.appID.map { ($0, p.coverAt) } }) { a, _ in a } }
        near.cover = { [weak self] id in self?.ports.first { $0.appID == id }?.coverData }
        near.engine = { await PhoneApp.shared.fresh($0) }
        near.ready = { [weak self] in (self?.ports ?? []).filter { !$0.moving && !$0.parcels.isEmpty }.map { ($0.title, $0.parcels) } }
        near.names = { [weak self] in Dictionary((self?.ports ?? []).compactMap { p in p.appID.flatMap { id in p.named.map { (id, $0) } } }) { a, _ in a } }
        near.takeName = { [weak self] id, n in self?.ports.first { $0.appID == id }?.takeName(n); self?.sort() }
        near.takeCover = { [weak self] id, data, at in self?.ports.first { $0.appID == id }?.takeCover(data, at: at) }
        Task { [weak self] in
            var count = 0
            if let self { SaveSync.shared.start(self) }
            while let self {
                self.ports.forEach { $0.follow() }
                SaveSync.shared.tick()
                try? await Task.sleep(for: .seconds(1))
                count += 1
                if count % 3 == 0, !SharedFolder.shared.moving { self.look(); self.ports.forEach { $0.lookForCover(); $0.lookForFiles() } }
            }
        }
        Task { for p in ports where p.unsettled { await p.settle() } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in for p in self?.ports ?? [] { p.lookForFiles(); if p.away != nil || p.unsettled { await p.settle() } } }
        }
    }

    var renaming: Port?      // the one being asked about
    func rename(_ port: Port, _ name: String) { port.rename(name); sort() }
    private func sort() {
        let now = ports.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        if now != ports { ports = now }
    }

    /// Lists the games that are set up, also those that a terminal or an agent added since.
    private func look() {
        guard adding == nil, Places.now.problem.isEmpty, !SharedFolder.shared.moving else { return }
        let titles = (try? FileManager.default.contentsOfDirectory(at: games, includingPropertiesForKeys: nil)) ?? []
        let known = Set(ports.map { $0.place.standardizedFileURL.path })
        let new = titles.map { $0.appending(path: "Settings") }.filter { !known.contains($0.standardizedFileURL.path) }.compactMap { Port(saved: $0) }
        if new.isEmpty { return }
        ports = (ports + new).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// The small game that comes with the app.
    private static let sample = Places.engine.appending(path: "games/sample/Little Sprout")
    var hasSample: Bool { Demo.on || FileManager.default.fileExists(atPath: Self.sample.path) }
    func addSample() { Task { await add(Self.sample) } }

    /// Takes a dropped game into the shared folder (tools/bring.py). It is only read where it was.
    func add(_ url: URL, update: Bool = false) async {
        guard adding == nil else { return }
        adding = url.lastPathComponent
        defer { adding = nil }
        if Demo.on { try? await Task.sleep(for: .seconds(2)); let port = Demo.port(url.lastPathComponent); ports.append(port); selected = port; return }
        do {
            struct Brought: Decodable { var brought: String }
            let data = try await Tool.run(["bring", url.path] + (update ? ["--update"] : []))
            let found = try JSONDecoder().decode(Scan.self, from: data), how = try JSONDecoder().decode(Brought.self, from: data).brought
            if let known = ports.first(where: { $0.place.path == found.port }) {
                if how == "newer" { newer = Newer(url: url, title: known.title) }
                else if update { known.settings.folder = found.folder; known.settings.exe = found.exe; await known.look() }
                selected = known
                return
            }
            let port = Port(scan: found)
            if port.launcher != found.launcher ?? "" { await port.look() }   // settings kept from before it left the list
            ports.append(port); sort(); selected = port
        } catch { problem = error.localizedDescription; problemTitle = "\(url.lastPathComponent) Could Not Be Added" }
    }

    func remove(_ port: Port, trash: Bool) async {
        guard !port.building, !port.moving, ports.contains(port) else { return }
        do {
            BuildQueue.shared.remove(port)
            try await port.remove(trash: trash)
            ports.removeAll { $0 == port }
            if selected == port { selected = nil }
        } catch { problem = "\(port.title) could not be removed: \(error.localizedDescription)" }
    }

    func choose() {
        guard adding == nil else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = true
        p.message = "Choose the folder of a Windows game, or a Mac game as an app, folder, ZIP or DMG"; p.prompt = "Add Game"
        if p.runModal() == .OK, let url = p.url { Task { await add(url) } }
    }
}
