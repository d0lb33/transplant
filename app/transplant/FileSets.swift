// A port keeps its own imported copies. The editor never writes into the game's folder.
import SwiftUI

struct FileSet: Decodable {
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
    var programs: [String] { candidates.filter { $0.lowercased().hasSuffix(".exe") } }
    var modules: [String] { candidates.filter { ["dll", "asi"].contains(($0 as NSString).pathExtension.lowercased()) } }
}

extension FileSet {
    // Read only the small saved settings on launch. Scanning a game waits until the
    // user opens Edit Files, especially when the game is on a removable drive.
    @MainActor static func kept(at place: URL, scan: Scan, settings: Settings) -> FileSet? {
        struct Saved: Decodable {
            struct Selection: Decodable {
                let exe, steam: String
                let appID: Int?
                let files, choices: [String: String]
            }
            let active: String?
            let variants: [String: Selection]
        }
        guard let data = try? Data(contentsOf: place.appending(path: "variants64.json")),
              let state = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
        let selected = Port.savedJSON(place, "port.json")?["activeFileSet"] as? String ?? state.active ?? ""
        let active = selected == "Original" ? "" : selected
        let v = state.variants[active]
        let cached = (try? Data(contentsOf: place.appending(path: "candidates64.json")))
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) }
        var paths = Set(cached ?? scan.programs.map(\.exe))
        if let v { paths.formUnion(v.files.keys); paths.insert(v.exe) }
        return FileSet(active: active, names: state.variants.keys.sorted(), candidates: paths.sorted(),
                       problem: "", deferred: nil, appID: v?.appID ?? settings.steamAppID, exe: v?.exe,
                       steam: v?.steam, files: v?.files, choices: v?.choices, plan: nil)
    }
}

extension Port {
    var original: Bool { activeSet.isEmpty }
    var steamMode: String { fileSet?.steam ?? settings.steam }
    var selectedProgram: String { fileSet?.exe ?? settings.exe }

    func chooseSteam(_ mode: String) async {
        guard mode != steamMode else { return }
        if scan.bits == 32 || (original && (mode == "none" || mode == "account")) {
            settings.steam = mode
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

/// One control for each setting, whether this game is using automatic discovery or a named set.
struct LaunchSettings: View {
    @Bindable var port: Port
    @State private var opened = false
    @State private var creating = false
    @State private var name = ""
    @State private var appID = ""
    private var wide: Bool { port.scan.bits == 64 }
    private var requiresAccount: Bool {
        wide && port.selectedProgram == port.settings.exe && port.scan.steam.choices["none"]?.isEmpty == false
    }
    private var programs: [String] {
        let paths = port.original ? port.scan.programs.map(\.exe) : port.fileSet?.programs ?? []
        return paths.contains(port.selectedProgram) ? paths : [port.selectedProgram] + paths
    }

    var body: some View {
        Section {
            if wide { files }
            steam
            if !port.setError.isEmpty { Label(port.setError, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
        } header: {
            HStack {
                Text(wide ? "Program and Steam" : "Steam")
                if port.editingSet { ProgressView().controlSize(.small) }
            }
        }
        .disabled(port.editingSet)
        .sheet(isPresented: $opened) { FileSetEditor(port: port) }
        .alert("New File Set", isPresented: $creating) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Create") { let title = name; Task { await port.changeSet("new", title) } }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Start with the original program and Steam settings. You can switch back to Original at any time.")
        }
    }

    @ViewBuilder private var files: some View {
        HStack {
            Picker("File set", selection: Binding { port.activeSet } set: { value in
                Task { await port.changeSet("use", value) }
            }) {
                Text("Original").tag("")
                ForEach(port.fileSet?.names.sorted() ?? [], id: \.self) { Text($0).tag($0) }
            }
            Button("New…") { name = ""; creating = true }
            Button("Edit Files…") { opened = true }
        }.disabled(Demo.on)
        Picker("Program", selection: Binding { port.selectedProgram } set: { value in
            Task {
                if port.original { await port.look(program: value) }
                else { await port.changeSet("exe", value) }
            }
        }) {
            ForEach(programs, id: \.self) { Text($0).tag($0) }
        }.disabled(port.original && (port.away != nil || port.zipOnly))
    }

    @ViewBuilder private var steam: some View {
        Picker(wide ? "Steam" : "Steam support", selection: Binding { port.steamMode } set: { value in
            Task { await port.chooseSteam(value) }
        }) {
            Text("Transplant stand-in").tag("none").disabled(requiresAccount)
            Text("My Steam account").tag("account")
            if wide || port.scan.steam.choices["game"] == "" || port.steamMode == "game" {
                Text("Game’s own files").tag("game").disabled(requiresAccount)
            }
            if wide {
                Divider()
                Text("No Steam support").tag("off").disabled(requiresAccount)
                Text("Mac client bridge (command line only)").tag("bridge").disabled(requiresAccount)
                if port.steamMode == "custom" { Text("Custom file choices").tag("custom") }
            }
        }
        if port.steamMode == "account" {
            if port.original {
                TextField("Steam App ID", value: $port.settings.steamAppID, format: .number.grouping(.never))
            } else {
                let saved = port.fileSet?.appID ?? 0
                HStack {
                    TextField("Steam App ID", text: $appID, prompt: Text("Required"))
                        .onSubmit { if Int(appID) != saved { Task { await port.changeSet("appid", appID) } } }
                    Button("Apply") { Task { await port.changeSet("appid", appID) } }
                        .disabled(Int(appID) == saved || appID.isEmpty)
                }
                .onChange(of: saved, initial: true) { appID = saved > 0 ? String(saved) : "" }
                .id(port.activeSet)
            }
        }
        Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var detail: String {
        if requiresAccount { return "This program requires Steam on this Mac to verify ownership during the build." }
        switch port.steamMode {
        case "account":
            return "Steam on this Mac verifies ownership during the build. The game then plays offline." +
                (port.launcher.isEmpty ? "" : " The launcher runs without Steam.")
        case "game":
            let dll = wide ? "steam_api64.dll" : "steam_api.dll"
            return "Uses the game’s \(dll). Games that need the Windows Steam client may fail to start."
        case "off": return "Steam libraries are excluded. Use this only if the game runs without them."
        case "custom": return "Individual file choices control Steam. Choosing another option resets those choices."
        case "bridge": return "The Mac client bridge requires the desktop command-line builder."
        default: return "Transplant answers Steam calls without signing in. Some games require an account."
        }
    }
}

struct FileSetEditor: View {
    @Bindable var port: Port
    @Environment(\.dismiss) private var dismiss
    @State private var destination = ""
    @State private var importing = false
    @State private var filter = ""
    @State private var preview = false
    @State private var runtime = [String]()
    @State private var loaded = false

    private func readRun() async {
        do {
            let data = try await Tool.run(["variant", port.place.path], input: JSONEncoder().encode(["op": "report"]))
            runtime = try JSONDecoder().decode([String].self, from: data)
        } catch { runtime = [error.localizedDescription] }
    }

    private func add(_ folder: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importing = false
        Task {
            if await port.changeSet("import", url.path, path: destination) {
                destination = ""
                filter = ""
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Edit Files").font(.title2.bold())
                    Text("\(port.title) · \(port.original ? "Original" : port.activeSet)")
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if port.editingSet { ProgressView().controlSize(.small) }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if port.original {
                Label("Your first edit creates a separate file set. The original game folder stays unchanged.",
                      systemImage: "doc.on.doc").font(.callout).foregroundStyle(.secondary)
            } else {
                Picker("View", selection: $preview) {
                    Text("Files").tag(false)
                    Text("Build Preview").tag(true)
                }.labelsHidden().pickerStyle(.segmented)
            }
            if !port.setError.isEmpty { warning(port.setError) }
            if let set = port.fileSet, !set.problem.isEmpty { warning(set.problem) }
            if !loaded && port.editingSet {
                ProgressView("Reading files…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if preview, let set = port.fileSet {
                report(set)
            } else {
                browser
            }
            HStack {
                Button { importing.toggle() } label: { Label("Import…", systemImage: "plus") }
                    .popover(isPresented: $importing) { importForm }
                    .disabled(preview || !loaded)
                Spacer()
                Button("Check Files") { Task { loaded = await port.changeSet("check") } }
                    .disabled(port.away != nil)
            }
        }
        .padding(20).frame(width: 620, height: 500)
        .background(Color(nsColor: .windowBackgroundColor))
        .disabled(port.editingSet || port.building || port.moving)
        .interactiveDismissDisabled(port.editingSet)
        .task { loaded = await port.changeSet("show") }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange).font(.callout).lineLimit(4).help(text).textSelection(.enabled)
    }

    private var importForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import Copies").font(.headline)
            Text("Only import files you trust. Leave the destination blank to put a file or a folder’s contents at the top of the game folder.")
            TextField("Destination", text: $destination, prompt: Text("Optional, e.g. Bin/plug.dll or Bin"))
            HStack {
                Button("Add File…") { add(false) }
                Button("Import Folder…") { add(true) }
            }
        }.padding().frame(width: 340)
    }

    private var browser: some View {
        let paths = port.fileSet?.candidates.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) } ?? []
        return VStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter files", text: $filter).textFieldStyle(.plain)
                if !filter.isEmpty {
                    Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear filter")
                }
                Text(paths.count.formatted()).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            List(paths, id: \.self) { path in
                if let set = port.fileSet { row(path, set) }
            }
            .listStyle(.inset).clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                if paths.isEmpty {
                    Text(filter.isEmpty ? "No program or library files to show" : "No matching files").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func row(_ path: String, _ set: FileSet) -> some View {
        let own = set.files?[path] != nil
        let ext = (path as NSString).pathExtension.lowercased()
        let library = ["dll", "asi"].contains(ext)
        let steam = ["steam_api64.dll", "steamclient64.dll", "steamclient.dll"].contains((path as NSString).lastPathComponent.lowercased())
        return HStack(spacing: 10) {
            Image(systemName: library ? "puzzlepiece.extension" : ext == "exe" ? "app" : "doc")
                .foregroundStyle(.secondary).frame(width: 18)
            Text(path).lineLimit(1).truncationMode(.middle).help(path)
            if own { Text("Imported").font(.caption).foregroundStyle(.tint) }
            Spacer()
            if library {
                Picker("Use \(path)", selection: Binding { set.choices?[path.lowercased()] ?? "auto" } set: { value in
                    Task { await port.changeSet("provider", value, path: path) }
                }) {
                    Text(steam && port.steamMode != "custom" ? "Steam setting" : "Automatic").tag("auto")
                    Text("Translate").tag("guest")
                    if !steam { Text("Transplant").tag("host") }
                    Text("Data only").tag("data")
                    Text("Absent").tag("absent")
                }.labelsHidden().frame(width: 132)
            } else if path == port.selectedProgram {
                Text("Selected program").font(.callout).foregroundStyle(.secondary)
            }
            if own {
                Button { Task { await port.changeSet("remove", path) } } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).help("Remove this copy and reveal any original at this path")
                    .accessibilityLabel("Remove imported copy of \(path)")
            }
        }.padding(.vertical, 4)
    }

    private func report(_ set: FileSet) -> some View {
        Form {
            if let plan = set.plan {
                ForEach(["program", "import", "delay", "forward", "plug-in"], id: \.self) { reason in
                    let modules = plan.modules.filter { $0.reason == reason }
                    if !modules.isEmpty {
                        Section(["program": "Program", "import": "Required imports", "delay": "Delay imports",
                                 "forward": "Forward destinations", "plug-in": "Selected plug-ins"][reason] ?? reason) {
                            ForEach(modules, id: \.path) { m in
                                LabeledContent(m.path, value: m.supplied ? "Imported" : "Original")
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
                Section("Other libraries") {
                    if !plan.host.isEmpty { LabeledContent("Transplant", value: plan.host.formatted()) }
                    if !plan.absent.isEmpty { LabeledContent("Absent", value: plan.absent.formatted()) }
                    if !plan.suggestions.isEmpty { LabeledContent("Mentioned by name, unselected", value: plan.suggestions.formatted()) }
                    Text(plan.limits.formatted()).foregroundStyle(.secondary)
                }
            }
            Section("Last run on this Mac") {
                Button("Read Loader Log") { Task { await readRun() } }
                ForEach(runtime, id: \.self) { Text($0).font(.caption.monospaced()) }
            }
        }.formStyle(.grouped)
    }
}
