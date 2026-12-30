// What answers a game's Steam calls, and the files that someone adds to a game or puts in place of its own.
// A port keeps its own imported copies. Nothing here writes into the game's folder.
import SwiftUI
import UniformTypeIdentifiers

struct FileSet: Decodable {
    struct Selection: Decodable {
        let exe, steam: String
        let appID: Int?
        let files, choices: [String: String]
        let label: String?
    }
    struct Plan: Decodable {
        struct Module: Decodable {
            let path, reason: String
            let supplied: Bool
            let forwards: [String: String]
        }
        let modules: [Module]
        let host, absent, limits, suggestions: [String]
    }
    let active: String
    let names, candidates: [String]
    let problem: String
    let deferred: Bool?
    let appID: Int?
    let exe, steam: String?
    let files, choices: [String: String]?
    let plan: Plan?
    let sets: [String: Selection]?
    let builtin: [String]?
    var preparation: [String]? = nil
    var programs: [String] { candidates.filter { $0.lowercased().hasSuffix(".exe") } }
    var modules: [String] { candidates.filter { Self.library($0) } }
    static func library(_ path: String) -> Bool { ["dll", "asi"].contains((path as NSString).pathExtension.lowercased()) }
}

extension FileSet {
    // Read only the small saved settings on launch. Scanning a game waits until the
    // user opens the list of files, especially when the game is on a removable drive.
    @MainActor static func kept(at place: URL, scan: Scan, settings: Settings) -> FileSet? {
        struct Saved: Decodable {
            let variants: [String: Selection]
        }
        guard let data = try? Data(contentsOf: place.appending(path: "variants64.json")),
              let state = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
        let selected = Port.savedJSON(place, "port.json")?["activeFileSet"] as? String ?? ""
        let active = selected == "Original" ? "" : selected
        let v = state.variants[active]
        let cached = (try? Data(contentsOf: place.appending(path: "candidates64.json")))
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) }
        var paths = Set(cached ?? scan.programs.map(\.exe))
        if let v { paths.formUnion(v.files.keys); paths.insert(v.exe) }
        return FileSet(active: active, names: state.variants.keys.sorted(), candidates: paths.sorted(),
                       problem: "", deferred: nil, appID: v?.appID ?? settings.steamAppID, exe: v?.exe,
                       steam: v?.steam, files: v?.files, choices: v?.choices, plan: nil, sets: state.variants, builtin: nil)
    }
}

extension Port {
    var original: Bool { activeSet.isEmpty }
    var steamMode: String { fileSet?.steam ?? settings.steam }
    var selectedProgram: String { scan.bits == 32 ? settings.exe : fileSet?.exe ?? settings.exe }

    /// A set that only holds a Steam choice is no set to the person: the choice itself shows it (tools/variants64.py, plain).
    func plain(_ name: String) -> Bool {
        guard scan.bits == 64, let v = fileSet?.sets?[name], (v.label ?? "").isEmpty else { return false }
        return name.range(of: "^Custom( [0-9]+)?$", options: .regularExpression) != nil && ["game", "off", "bridge"].contains(v.steam)
            && v.files.isEmpty && v.choices.isEmpty && v.exe.lowercased() == settings.exe.lowercased()
    }
    var customSets: [String] { (fileSet?.names ?? []).filter { !plain($0) }.sorted { setTitle($0).localizedStandardCompare(setTitle($1)) == .orderedAscending } }
    /// The game has files of the person's own, or choices about single files.
    var customized: Bool { !original && !plain(activeSet) }
    func setTitle(_ name: String) -> String { fileSet?.sets?[name]?.label ?? name }

    func chooseSteam(_ mode: String) async {
        guard mode != steamMode, !Demo.on || scan.bits == 32 else { return }
        if original && (scan.bits == 32 || mode == "none" || mode == "account") {
            settings.steam = mode
        } else if plain(activeSet) && (mode == "none" || mode == "account") {
            if await changeSet("use") { settings.steam = mode }
        } else {
            await changeSet("steam", mode)
        }
    }

    @discardableResult func changeSet(_ op: String, _ value: String = "", path: String = "") async -> Bool {
        guard !configurationLocked, !editingSet, !building, !moving, !looking, !Demo.on else { return false }
        editingSet = true
        setError = ""
        defer { editingSet = false }
        do {
            if !(await flushSettings()) { setError = problem; return false }
            var edit = ["op": op, "value": value, "path": path]
            if op != "show" { edit["expected"] = activeSet }
            let data = try await Tool.run(["variant", place.path], input: JSONEncoder().encode(edit))
            let result = try JSONDecoder().decode(FileSet.self, from: data)
            if result.active != activeSet { phase = .idle }
            fileSet = result
            readHistory()
            return true
        } catch { setError = error.localizedDescription; return false }
    }
}

/// The same three choices for every game.
struct SteamSection: View {
    @Bindable var port: Port
    @State private var appID = ""
    private var wide: Bool { port.scan.bits == 64 }
    private var requiresAccount: Bool {
        wide && port.selectedProgram.lowercased() == port.settings.exe.lowercased() && port.scan.steam.choices["none"]?.isEmpty == false
    }
    /// Why the game's own files cannot be used, or nothing.
    private var without: String {
        if requiresAccount || port.steamMode == "game" || port.fileSet?.files?.keys.contains(where: { ($0 as NSString).lastPathComponent.lowercased() == "steam_api.dll" }) == true { return "" }
        return port.scan.steam.choices["game"] ?? "This game folder has no steam_api.dll"
    }

    var body: some View {
        Section {
            choice("account", "Transplant’s Steam", "Steam on this Mac confirms that you own the game when you build. The game then plays offline."
                   + (port.launcher.isEmpty ? "" : " The launcher runs without Steam."))
            if port.steamMode == "account" { account }
            choice("none", "No Steam", "The game runs without an account. Some games do not start this way.").disabled(requiresAccount)
            choice("game", "The game’s own files", without.isEmpty ? "The game uses the Steam files that came with it, unchanged. If they look for the Windows Steam app, the game may not start."
                   : without + ".").disabled(requiresAccount || !without.isEmpty)
            if let other { choice(port.steamMode, other.0, other.1) }
            if requiresAccount {
                Label("This game is protected by Steam, so it needs Transplant’s Steam.", systemImage: "lock").font(.callout).foregroundStyle(.secondary)
            }
            if !port.setError.isEmpty { Label(port.setError, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
        } header: {
            HStack {
                Text("Steam")
                if port.customized { Text("for “\(port.setTitle(port.activeSet))”").foregroundStyle(.secondary) }
                if port.editingSet { ProgressView().controlSize(.small) }
            }
        }
        .disabled(port.editingSet)
    }

    private func choice(_ id: String, _ title: String, _ detail: String) -> Choice {
        Choice(picked: Binding { port.steamMode } set: { mode in Task { await port.chooseSteam(mode) } }, id: id, title: title, detail: detail)
    }

    /// Set under Advanced, or by choices about single Steam files.
    private var other: (String, String)? {
        switch port.steamMode {
        case "off": ("Steam files left out", "Chosen under Advanced. The game finds no Steam files at all.")
        case "bridge": ("Mac client bridge", "Chosen under Advanced. Only the command line can build this.")
        case "custom": ("Chosen file by file", "You decided about single Steam files. Pick one of the choices above to undo that.")
        default: nil
        }
    }

    @ViewBuilder private var account: some View {
        if port.original {
            TextField("Steam App ID", value: $port.settings.steamAppID, format: .number.grouping(.never)).padding(.leading, 24)
        } else {
            let saved = port.fileSet?.appID ?? 0
            HStack {
                TextField("Steam App ID", text: $appID, prompt: Text("Required"))
                    .onSubmit { if Int(appID) != saved { Task { await port.changeSet("appid", appID) } } }
                Button("Apply") { Task { await port.changeSet("appid", appID) } }
                    .disabled(Int(appID) == saved || appID.isEmpty)
            }
            .padding(.leading, 24)
            .onChange(of: saved, initial: true) { appID = saved > 0 ? String(saved) : "" }
            .id(port.activeSet)
        }
    }
}

/// Mods, fixed libraries and other files on top of the game. Without any, this is one line.
struct AddedFilesSection: View {
    @Bindable var port: Port
    enum Naming: Identifiable { case new, rename, duplicate; var id: Self { self } }
    @State private var opened = false
    @State private var naming: Naming?
    @State private var deleting = false
    @State private var name = ""

    var body: some View {
        Section {
            if !port.customSets.isEmpty {
                Picker("Build with", selection: Binding { port.customized ? port.activeSet : "" } set: { value in
                    if value != (port.customized ? port.activeSet : "") { Task { await port.changeSet("use", value) } }
                }) {
                    Text("Only the game’s files").tag("")
                    Divider()
                    ForEach(port.customSets, id: \.self) { Text(port.setTitle($0)).tag($0) }
                }
            }
            LabeledContent {
                HStack {
                    Button(port.customized ? "Edit Files…" : "Add Files…") { opened = true }
                    if !port.customSets.isEmpty {
                        Menu {
                            Button("New Set…") { ask(.new, "") }
                            if port.customized {
                                Button("Rename…") { ask(.rename, port.setTitle(port.activeSet)) }
                                Button("Duplicate…") { ask(.duplicate, port.setTitle(port.activeSet) + " copy") }
                                Divider()
                                Button("Delete…", role: .destructive) { deleting = true }
                            }
                        } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.borderless).fixedSize()
                        .help("New, rename, duplicate or delete").accessibilityLabel("Manage Sets")
                    }
                }
            } label: {
                Text(summary)
                Text(port.customized ? "Your game folder stays as it is" : "Add mods or replace a file. Your game folder stays as it is")
            }
        } header: { Text("Added Files") }
        .disabled(port.editingSet || Demo.on)
        .sheet(isPresented: $opened) { FileSetEditor(port: port) }
        .alert(title, isPresented: Binding { naming != nil } set: { if !$0 { naming = nil } }, presenting: naming) { what in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button(what == .rename ? "Rename" : "Create") {
                let text = name
                Task { await port.changeSet(what == .new ? "new" : what == .rename ? "rename" : "duplicate", text) }
            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { what in
            Text(what == .new ? "It starts with only the game’s files." : what == .rename ? "Finished builds stay with it." : "It starts with the same files and choices.")
        }
        .alert("Delete “\(port.setTitle(port.activeSet))”?", isPresented: $deleting) {
            Button("Delete", role: .destructive) { Task { await port.changeSet("delete") } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The game goes back to only its own files. Builds and zips made from this set stay on the disk. You can bring the set back under Advanced, Configuration, Restore.")
        }
    }

    private var title: String { naming == .rename ? "Rename Set" : naming == .duplicate ? "Duplicate Set" : "New Set" }
    private func ask(_ what: Naming, _ first: String) { name = first; naming = what }
    private var summary: String {
        guard port.customized else { return "None" }
        let files = port.fileSet?.files?.count ?? 0, choices = port.fileSet?.choices?.count ?? 0
        var parts = [String]()
        if files > 0 { parts.append("\(files) \(files == 1 ? "file" : "files") added or replaced") }
        if choices > 0 { parts.append("\(choices) \(choices == 1 ? "library" : "libraries") set by you") }
        return parts.isEmpty ? "No files yet" : parts.joined(separator: ", ")
    }
}

/// The program of a 64-bit game, and the Steam choices that hardly any game needs. Under Advanced.
struct ProgramPicker: View {
    @Bindable var port: Port
    private var programs: [String] {
        let paths = port.original || port.fileSet?.programs.isEmpty != false ? port.scan.programs.map(\.exe) : port.fileSet?.programs ?? []
        return paths.contains(port.selectedProgram) ? paths : [port.selectedProgram] + paths
    }
    var body: some View {
        Picker("Program", selection: Binding { port.selectedProgram } set: { value in
            Task {
                if !port.customized {
                    if !port.original { guard await port.changeSet("use") else { return } }
                    await port.look(program: value)
                } else { await port.changeSet("exe", value) }
            }
        }) {
            ForEach(programs, id: \.self) { Text($0).tag($0) }
        }.disabled(port.editingSet || !port.customized && (port.away != nil || port.zipOnly))
        Picker(selection: Binding { ["off", "bridge"].contains(port.steamMode) ? port.steamMode : "" } set: { mode in
            Task { await port.chooseSteam(mode.isEmpty ? "none" : mode) }
        }) {
            Text("As chosen under Steam").tag("")
            Text("Leave out completely").tag("off")
            Text("Mac client bridge (command line only)").tag("bridge")
        } label: {
            Text("Steam files")
        }.disabled(port.editingSet || port.scan.steam.choices["none"]?.isEmpty == false)
    }
}

/// A file or folder that was picked or dropped, and where in the game it can go.
struct Incoming: Identifiable {
    struct Spot: Hashable { var title: String, path: String }
    let id = UUID()
    var url: URL, folder: Bool, spots: [Spot]

    @MainActor static func look(_ url: URL, for port: Port) async -> Incoming {
        let folder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true, name = url.lastPathComponent
        let beside = (port.selectedProgram as NSString).deletingLastPathComponent
        var spots = [Spot]()
        if folder {
            spots.append(.init(title: "Top of the game folder", path: ""))
            if !beside.isEmpty { spots.append(.init(title: "Next to the program, in \(beside)", path: beside)) }
        } else {
            let known = port.fileSet?.candidates.filter { ($0 as NSString).lastPathComponent.lowercased() == name.lowercased() } ?? []
            let there = port.zipOnly || port.away != nil ? [] : await found(name, in: port.settings.folder)
            var seen = Set<String>()
            for path in (known + there).sorted(by: { ($0.count, $0) < ($1.count, $1) }) where seen.insert(path.lowercased()).inserted { spots.append(.init(title: "Replace \(path)", path: path)) }
            for (title, path) in [("Next to the program" + (beside.isEmpty ? "" : ", in \(beside)"), beside.isEmpty ? name : beside + "/" + name), ("Top of the game folder", name)]
                where seen.insert(path.lowercased()).inserted { spots.append(.init(title: title, path: path)) }
        }
        return Incoming(url: url, folder: folder, spots: spots)
    }
    /// Files of the game with this name. Read away from the window, because a game can have tens of thousands.
    private nonisolated static func found(_ name: String, in folder: String) async -> [String] {
        await Task.detached {
            var out = [String]()
            guard let all = FileManager.default.enumerator(atPath: folder) else { return out }
            while let path = all.nextObject() as? String, out.count < 8 { if (path as NSString).lastPathComponent.lowercased() == name.lowercased() { out.append(path) } }
            return out
        }.value
    }
}

struct FileSetEditor: View {
    @Bindable var port: Port
    @Environment(\.dismiss) private var dismiss
    @State private var waiting = [URL]()
    @State private var incoming: Incoming?
    @State private var over = false
    @State private var filter = ""
    @State private var preview = false
    @State private var runtime = [String]()
    @State private var loaded = false
    private var wide: Bool { port.scan.bits == 64 }

    private func readRun() async {
        do {
            let data = try await Tool.run(["variant", port.place.path], input: JSONEncoder().encode(["op": "report"]))
            runtime = try JSONDecoder().decode([String].self, from: data)
        } catch { runtime = [error.localizedDescription] }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Choose files, or a folder whose contents go into the game"
        panel.prompt = "Choose"
        if panel.runModal() == .OK { take(panel.urls) }
    }
    private func take(_ urls: [URL]) {
        waiting += urls.filter(\.isFileURL)
        next()
    }
    /// One after the other, because each can go to another place.
    private func next() {
        guard incoming == nil, !waiting.isEmpty else { return }
        let url = waiting.removeFirst()
        Task { incoming = await Incoming.look(url, for: port) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Added Files").font(.title2.bold())
                    Text(port.customized ? "\(port.title) · \(port.setTitle(port.activeSet))" : port.title)
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if port.editingSet { ProgressView().controlSize(.small) }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if port.customized {
                Picker("View", selection: $preview) {
                    Text("Files").tag(false)
                    Text("What Gets Built").tag(true)
                }.labelsHidden().pickerStyle(.segmented)
            }
            if !port.setError.isEmpty { warning(port.setError) }
            if let set = port.fileSet, !set.problem.isEmpty {
                HStack {
                    warning(set.problem)
                    Spacer()
                    Button("Check Again") { Task { loaded = await port.changeSet("check") } }.disabled(port.away != nil)
                }
            }
            if !loaded && port.editingSet {
                ProgressView("Reading files…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if preview, port.customized, let set = port.fileSet {
                report(set)
            } else {
                drop
                browser
            }
        }
        .padding(20).frame(width: 640, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .disabled(port.editingSet || port.building || port.moving)
        .interactiveDismissDisabled(port.editingSet)
        .task { loaded = await port.changeSet("show") }
        .sheet(item: $incoming, onDismiss: next) { what in
            PlaceSheet(what: what) { path in
                incoming = nil
                Task { await port.changeSet("import", what.url.path, path: path); filter = "" }
            } cancel: { waiting = []; incoming = nil }
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange).font(.callout).lineLimit(4).help(text).textSelection(.enabled)
    }

    private var drop: some View {
        HStack(spacing: 12) {
            Image(systemName: "plus.rectangle.on.folder").font(.title2).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Drop files or a folder here")
                Text("They are copied. Your game folder stays as it is. Only add files you trust.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Choose…", action: pick)
        }
        .padding(12)
        .background(over ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.quaternary.opacity(0.5)), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(over ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), style: StrokeStyle(lineWidth: 1, dash: [5, 4])) }
        .dropDestination(for: URL.self) { urls, _ in take(urls); return !urls.isEmpty } isTargeted: { over = $0 }
        .disabled(!loaded)
    }

    private var browser: some View {
        let set = port.fileSet, added = (set?.files ?? [:]).keys.sorted()
        // The libraries of a 32-bit game are switched on and off under Advanced
        let own = wide ? (set?.candidates ?? []).filter { set?.files?[$0] == nil && (filter.isEmpty || $0.localizedCaseInsensitiveContains(filter)) } : []
        return List {
            Section(added.isEmpty ? "Nothing added yet" : "Added or replaced") {
                if let set { ForEach(added, id: \.self) { row($0, set) } }
            }
            if wide, let set {
                Section {
                    ForEach(own, id: \.self) { row($0, set) }
                } header: {
                    HStack {
                        Text("From the game")
                        Spacer()
                        TextField("Filter", text: $filter, prompt: Text("Filter")).textFieldStyle(.roundedBorder).frame(width: 160)
                    }
                }
            } else {
                Section { Text("The game’s own libraries are switched on and off under Advanced, Files to Translate.").foregroundStyle(.secondary) }
            }
        }
        .listStyle(.inset).clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func row(_ path: String, _ set: FileSet) -> some View {
        let own = set.files?[path] != nil, library = FileSet.library(path), choice = set.choices?[path.lowercased()] ?? "auto"
        let steam = ["steam_api64.dll", "steamclient64.dll", "steamclient.dll", "steam_api.dll"].contains((path as NSString).lastPathComponent.lowercased())
        let idle = own && library && choice == "auto" && !steam && set.plan.map { p in !p.modules.contains { $0.path.lowercased() == path.lowercased() } } == true
        return HStack(spacing: 10) {
            Image(systemName: library ? "puzzlepiece.extension" : path.lowercased().hasSuffix(".exe") ? "app" : "doc")
                .foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(path).lineLimit(1).truncationMode(.middle).help(path)
                if idle { Text("The game does not load this by itself").font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if idle { Button("Use It") { Task { await port.changeSet("provider", "guest", path: path) } }.controlSize(.small) }
            if library && !(steam && !wide) {
                Picker("Use \(path)", selection: Binding { choice } set: { value in
                    Task { await port.changeSet("provider", value, path: path) }
                }) {
                    Text(steam && port.steamMode != "custom" ? "Steam choice" : "Automatic").tag("auto")
                    Text("Use this file").tag("guest")
                    if !steam && set.builtin?.contains(path) == true || choice == "host" { Text("Use Transplant’s").tag("host") }
                    Text("Keep as data").tag("data")
                    if wide { Text("Leave out").tag("absent") }
                }.labelsHidden().frame(width: 140)
            } else if path.lowercased() == port.selectedProgram.lowercased() {
                Text("The program").font(.callout).foregroundStyle(.secondary)
            }
            if own {
                Button { Task { await port.changeSet("remove", path) } } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).help("Take this file out. The game’s own file at this place, if it has one, is used again")
                    .accessibilityLabel("Remove \(path)")
            }
        }.padding(.vertical, 3)
    }

    private func report(_ set: FileSet) -> some View {
        Form {
            if let messages = set.preparation, !messages.isEmpty {
                Section("Unpacked working copies") {
                    ForEach(messages, id: \.self) { Text($0) }
                }
            }
            if let plan = set.plan {
                ForEach(["program", "library", "import", "delay", "forward", "plug-in"], id: \.self) { reason in
                    let modules = plan.modules.filter { $0.reason == reason }
                    if !modules.isEmpty {
                        Section(["program": "Program", "library": "Libraries", "import": "Required imports", "delay": "Delay imports",
                                 "forward": "Forward destinations", "plug-in": "Used because you chose it"][reason] ?? reason) {
                            ForEach(modules, id: \.path) { m in
                                LabeledContent(m.path, value: m.supplied ? "Added" : "The game’s")
                                if !m.forwards.isEmpty {
                                    DisclosureGroup("Forwarded exports (\(m.forwards.count))") {
                                        ForEach(m.forwards.keys.sorted(), id: \.self) { key in
                                            Text("\(key) → \(m.forwards[key] ?? "")").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                if !(plan.host + plan.absent + plan.suggestions + plan.limits).isEmpty { Section("Other libraries") {
                    if !plan.host.isEmpty { LabeledContent("Transplant", value: plan.host.formatted()) }
                    if !plan.absent.isEmpty { LabeledContent("Left out", value: plan.absent.formatted()) }
                    if !plan.suggestions.isEmpty { LabeledContent("Mentioned by name, not used", value: plan.suggestions.formatted()) }
                    ForEach(plan.limits, id: \.self) { Text($0).foregroundStyle(.secondary) }
                } }
            }
            if wide {
                Section("Last run on this Mac") {
                    Button("Show Which Files It Loaded") { Task { await readRun() } }
                    ForEach(runtime, id: \.self) { Text($0).font(.caption.monospaced()) }
                }
            }
        }.formStyle(.grouped)
    }
}

/// Asks where one added file or folder goes. The likely place is picked already.
struct PlaceSheet: View {
    var what: Incoming, add: (String) -> Void, cancel: () -> Void
    @State private var spot = 0
    @State private var other = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add “\(what.url.lastPathComponent)”").font(.headline).lineLimit(2)
            if what.folder { Text("What is in this folder goes there. Files with the same name replace the game’s.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Picker("Where", selection: $spot) {
                ForEach(what.spots.indices, id: \.self) { Text(what.spots[$0].title).tag($0) }
                Text("Another place").tag(-1)
            }.labelsHidden().pickerStyle(.radioGroup)
            if spot == -1 { TextField("Place", text: $other, prompt: Text(what.folder ? "Folder in the game, such as mods" : "Such as mods/" + what.url.lastPathComponent)) }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Add") { add(spot == -1 ? other.trimmingCharacters(in: .whitespaces) : what.spots[spot].path) }
                    .keyboardShortcut(.defaultAction).disabled(spot == -1 && other.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 420)
    }
}
