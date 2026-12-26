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
    var data: [String] { candidates.filter { !["exe", "dll", "asi"].contains(($0 as NSString).pathExtension.lowercased()) } }
}

extension Port {
    func changeSet(_ op: String, _ value: String = "", path: String = "") async {
        guard !editingSet, !Demo.on else { return }
        editingSet = true
        defer { editingSet = false }
        do {
            let input = try JSONEncoder().encode(["op": op, "value": value, "path": path])
            let data = try await Tool.run(["variant", place.path], input: input)
            let result = try JSONDecoder().decode(FileSet.self, from: data)
            if result.active != activeSet { phase = .idle }
            fileSet = result
            activeSet = result.active
            setError = ""
        } catch { setError = error.localizedDescription }
    }
}

struct FileSetSection: View {
    @Bindable var port: Port
    @State private var opened = false
    var body: some View {
        Section("64-bit files") {
            LabeledContent("File set", value: port.activeSet.isEmpty ? "Original" : port.activeSet)
            if port.activeSet.isEmpty {
                Text("Transplant finds the libraries automatically. Create a file set to choose a different program or supply files.").foregroundStyle(.secondary)
            } else {
                Text("This file set chooses the program, libraries and Steam support for all three builds.").foregroundStyle(.secondary)
            }
            Button("Manage File Sets…") { opened = true }
                .disabled(port.building || port.moving || Demo.on)
                .sheet(isPresented: $opened) { FileSetEditor(port: port) }
        }
    }
}

private struct FileSetEditor: View {
    @Bindable var port: Port
    @State private var appID = ""
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var destination = ""
    @State private var filter = ""
    @State private var runtime = [String]()

    func readRun() async {
        do {
            let data = try await Tool.run(["variant", port.place.path], input: JSONEncoder().encode(["op": "report"]))
            runtime = try JSONDecoder().decode([String].self, from: data)
        } catch { runtime = [error.localizedDescription] }
    }

    func choice(_ op: String, _ current: String, _ path: String = "") -> Binding<String> {
        Binding { current } set: { value in Task { await port.changeSet(op, value, path: path) } }
    }

    func add(_ folder: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await port.changeSet("import", url.path, path: destination)
            destination = ""
        }
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("File Sets").font(.title2.bold())
                Spacer()
                if port.editingSet { ProgressView().controlSize(.small) }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding([.horizontal, .top])
            if !port.setError.isEmpty { Text(port.setError).foregroundStyle(.red).padding(.horizontal) }
            Form {
                Section {
                    Picker("Build with", selection: choice("use", port.activeSet)) {
                        Text("Original").tag("")
                        ForEach(port.fileSet?.names ?? [], id: \.self) { Text($0).tag($0) }
                    }
                    HStack {
                        TextField("New file set", text: $name)
                        Button("Create") { Task { await port.changeSet("new", name); name = "" } }
                            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } footer: {
                    Text("Changes are saved here. Choose Original to build with the original settings again.")
                }
                if let set = port.fileSet, !set.active.isEmpty {
                    settings(set)
                    report(set)
                    Section("Last run on this Mac") {
                        Button("Read Loader Log") { Task { await readRun() } }
                        ForEach(runtime, id: \.self) { Text($0).font(.caption.monospaced()) }
                    }
                    Section("Files") {
                        TextField("Filter by path", text: $filter)
                        ForEach((set.modules + set.programs + set.data).filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }, id: \.self) { path in
                            row(path, set)
                        }
                    }
                }
            }.formStyle(.grouped).disabled(port.editingSet)
        }.frame(width: 630, height: 620)
            .onChange(of: port.activeSet) { runtime = [] }
            .onChange(of: port.fileSet?.appID, initial: true) {
                appID = (port.fileSet?.appID ?? 0) > 0 ? String(port.fileSet?.appID ?? 0) : ""
            }
            .task { await port.changeSet("show") }
    }

    @ViewBuilder func settings(_ set: FileSet) -> some View {
        Section("Import copies") {
            TextField("Game-relative destination", text: $destination, prompt: Text("Keep the file name or folder contents at the root"))
            HStack {
                Button("Add File…") { add(false) }
                Button("Import Folder…") { add(true) }
                Spacer()
                Button("Check Files") { Task { await port.changeSet("check") } }.disabled(port.away != nil)
            }
            Text("Use a full path for a single file or a destination folder for a folder’s contents. Only import code you trust.").foregroundStyle(.secondary)
        }
        Section {
            Picker("Program", selection: choice("exe", set.exe ?? "")) {
                ForEach(set.programs, id: \.self) { Text($0).tag($0) }
                if let exe = set.exe, !set.programs.contains(exe) { Text(exe).tag(exe) }
            }
            Picker("Steam", selection: choice("steam", set.steam ?? "off")) {
                Text("No provider").tag("off")
                Text("Transplant stand-in").tag("none")
                Text("My Steam account").tag("account")
                Text("Game’s own files").tag("game")
                Text("Game’s API and Mac client bridge (desktop only)").tag("bridge")
                if set.steam == "custom" { Text("Custom").tag("custom") }
            }
            if set.steam == "account" {
                HStack {
                    TextField("Steam App ID", text: $appID)
                    Button("Apply") { Task { await port.changeSet("appid", appID) } }
                        .disabled(Int(appID) == set.appID)
                }
                if (set.appID ?? 0) <= 0 || Int(appID) != set.appID {
                    Text("Apply the App ID to save it for this file set.").foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder func report(_ set: FileSet) -> some View {
        if !set.problem.isEmpty {
            Section { Label(set.problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        }
        if let plan = set.plan {
            Section("Build preview") {
                ForEach(["program", "import", "delay", "forward", "plug-in"], id: \.self) { reason in
                    let modules = plan.modules.filter { $0.reason == reason }
                    if !modules.isEmpty {
                        Text(["program": "Program", "import": "Required imports", "delay": "Delay imports",
                              "forward": "Forward destinations", "plug-in": "Selected plug-ins"][reason] ?? reason).bold()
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
                if !plan.host.isEmpty { LabeledContent("Transplant", value: plan.host.formatted()) }
                if !plan.absent.isEmpty { LabeledContent("Absent", value: plan.absent.formatted()) }
                if !plan.suggestions.isEmpty {
                    LabeledContent("Mentioned by name, unselected", value: plan.suggestions.formatted())
                }
                Text(plan.limits.formatted()).foregroundStyle(.secondary)
            }
        }
    }

    func row(_ path: String, _ set: FileSet) -> some View {
        let own = set.files?[path] != nil
        return HStack {
            VStack(alignment: .leading) {
                Text(path).lineLimit(2).truncationMode(.middle).help(path)
                Text(own ? "Imported" : "Original").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if ["dll", "asi"].contains((path as NSString).pathExtension.lowercased()) {
                Picker("Provider", selection: choice("provider", set.choices?[path.lowercased()] ?? "auto", path)) {
                    Text("Automatic").tag("auto")
                    Text("Translate").tag("guest")
                    Text("Transplant").tag("host")
                    Text("Data only").tag("data")
                    Text("Absent").tag("absent")
                }.labelsHidden().frame(width: 136)
            }
            if own {
                Button("Remove") { Task { await port.changeSet("remove", path) } }
                    .help("Remove this copy from the file set. An original file here becomes visible again.")
            }
        }
    }
}
