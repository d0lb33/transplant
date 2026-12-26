// A game's settings: the everyday ones, and the program, launcher and libraries under Advanced.
import SwiftUI

/// Takes a name when Return is pressed or the field is left, so that half of one is never on a device. Emptied, it goes back to the first.
struct NameField: View {
    var port: Port
    @State private var text = ""
    @FocusState private var typing: Bool
    var body: some View {
        TextField("Name", text: $text, prompt: Text(port.settings.title)).focused($typing).onSubmit(keep)
            .onChange(of: typing) { if !typing { keep() } }
            .onChange(of: port.title, initial: true) { if !typing { text = port.title } }
            .onDisappear(perform: keep)
    }
    private func keep() { if text != port.title { Delegate.library.rename(port, text) }; text = port.title }
}

struct RenameSheet: View {
    var library: Library, port: Port
    @State private var text = ""
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename Game").font(.headline)
            TextField("Name", text: $text, prompt: Text(port.settings.title)).focused($typing).onSubmit(keep).frame(width: 320)
            Text("Paired devices show this name too. Builds, files and saves stay as they are.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if port.renamed { Button("Use Original Name") { library.rename(port, ""); dismiss() } }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename", action: keep).keyboardShortcut(.defaultAction).disabled(GameName.clean(text).isEmpty)
            }
        }
        .padding(20).frame(width: 360)
        .onAppear { text = port.title; typing = true }
    }
    private func keep() { guard !GameName.clean(text).isEmpty else { return }; library.rename(port, text); dismiss() }
}

struct EverydaySettings: View {
    @Bindable var port: Port
    var body: some View {
        Form {
            Section {
                NameField(port: port)
                if let offer = port.offer {
                    HStack {
                        Label("\(offer.launcher) looks like a launcher for \(offer.game)", systemImage: "arrow.turn.down.right").foregroundStyle(.secondary)
                        Spacer()
                        Button("Start with It") { Task { await port.start(with: offer.launcher) } }
                    }
                }
            }
            SavesSection(port: port)
            SteamSection(port: port)
            if port.scan.bits == 32 {
                Section("Controls") {
                    Picker("Touch controls act as", selection: $port.settings.touch) {
                        Text("Xbox controller").tag("xinput")
                        Text("DirectInput gamepad").tag("dinput")
                        Text("Keyboard and mouse").tag("keyboard")
                    }
                    Toggle("Menu button sends Escape", isOn: $port.settings.menuEscape)
                }
            }
            Section("Graphics") {
                Toggle(isOn: Binding { port.settings.preparedShaders != false } set: { port.settings.preparedShaders = $0 ? nil : false }) {
                    Text("Precompiled shaders")
                    Text("The build includes the shaders found in the game's files, so the game does not make them while you play. Turn this off to test without them. The next build then leaves them out, and Transplant keeps them for when you turn it on again.")
                }
            }
            Section("Game Files") {
                let size = port.scan.bytes.formatted(.byteCount(style: .file))
                Choice(picked: $port.settings.gameFiles, id: "blocks", title: "Compressed zip (DAISYZ)", detail: "The smallest. The app can play from it without unpacking the large files. Takes the longest to make.")
                Choice(picked: $port.settings.gameFiles, id: "plain", title: "Plain zip", detail: "Up to \(size). Quicker to make, and any zip program can open it. The app can play from it too.")
                Choice(picked: $port.settings.gameFiles, id: "none", title: "No zip", detail: "For when you have one already. The app also takes the game's folder.")
                Choice(picked: $port.settings.gameFiles, id: "inside", title: "Inside the app", detail: "Nothing to add later, but the app holds all \(size), and so does every new build.")
            }
        }
    }
}

struct AdvancedSettings: View {
    @Bindable var port: Port
    var body: some View {
        Form {
            Section("Program") {
                if !port.starters.isEmpty || port.settings.launcher != nil {
                    Picker("Starts with", selection: Binding { port.settings.launcher ?? "" } set: { exe in Task { await port.start(with: exe) } }) {
                        Text("The game's own program").tag("")
                        Divider()
                        ForEach(port.starters, id: \.exe) { Text($0.exe).tag($0.exe) }
                    }
                }
                Picker(port.settings.launcher == nil ? "Program" : "Then runs",
                       selection: Binding { port.settings.exe } set: { exe in Task { await port.look(program: exe) } }) {
                    ForEach(port.scan.programs.filter { $0.exe != port.settings.launcher }, id: \.exe) { Text($0.exe).tag($0.exe) }
                }
                if port.settings.launcher != nil {
                    Toggle(isOn: Binding { port.settings.skipLauncher == true } set: { skip in Task { await port.look(skip: skip) } }) {
                        Text("Skip the launcher")
                        Text(port.launcher.isEmpty ? "The game starts directly, with the launch options below."
                             : "The launcher runs first, and the game starts when it closes. Turn this on if the launcher does not draw its window or does not start the game.")
                    }
                }
                TextField(text: $port.settings.launch, prompt: Text("None")) {
                    Text("Launch options")
                    if !port.launcher.isEmpty { Text("The game gets these after the ones its launcher gives it") }
                }
                LabeledContent("Folder") {
                    HStack {
                        Text((port.settings.folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Button("Show") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: port.settings.folder) }
                    }
                }
                if !port.scan.preset.isEmpty {
                    Label("Started from the settings tested in games/\(port.scan.preset).args", systemImage: "checkmark.seal").foregroundStyle(.secondary)
                }
                ForEach(port.scan.notes, id: \.self) { Label($0, systemImage: "info.circle").foregroundStyle(.secondary) }
            }
            if let runtime = port.scan.runtime, !port.missing.isEmpty || !port.unsure.isEmpty || !port.added.isEmpty || !runtime.absent.isEmpty { LackingSection(port: port, absent: runtime.absent) }
            if port.scan.bits == 32 {
                Section {
                    if let files = port.launcherGroup { GroupRow(port: port, group: files, launcher: true) }
                    ForEach(port.scan.groups) { GroupRow(port: port, group: $0) }
                    if port.settings.steam == "game" { SteamFiles(port: port) }
                } header: {
                    Text("Files to Translate")
                } footer: {
                    HStack {
                        Text("\(port.total) \(port.total == 1 ? "file" : "files"), with the program\(port.launcher.isEmpty ? "" : "s")").foregroundStyle(.secondary)
                        Spacer()
                        if port.looking { ProgressView().controlSize(.small) }
                        Button("Look Again") { Task { await port.look() } }.help("Read the game's folder again")
                    }
                }
            }
            Section("Help") {
                if port.macApp != nil {
                    LabeledContent {
                        Button("Find Out Why") { Task { await port.findOut() } }.disabled(port.asking || port.playing)
                            .help("Reads the log of the last time the game ran here. macOS may ask whether Transplant can read it")
                    } label: {
                        Text("Last run on this Mac")
                        Text("If the game closed by itself or did not start")
                    }
                }
                LabeledContent("Settings files") {
                    Button("Show") { NSWorkspace.shared.selectFile(port.place.path + "/modules.args", inFileViewerRootedAtPath: port.place.path) }
                }
                LabeledContent {
                    Button("Export…") { Task { await port.export() } }.disabled(port.exporting)
                } label: {
                    Text("Settings and logs")
                    Text("One zip to send to someone who can help, without game files")
                }
            }
        }
    }
}

/// Parts of the Steam program that are in the game's folder.
struct SteamFiles: View {
    var port: Port
    @State private var open = false
    var extra: [GameFile] { port.scan.steam.files.filter { $0.id != "steam_api.dll" } }
    var on: Int { extra.filter(port.isOn).count }
    var body: some View {
        if !extra.isEmpty {
                DisclosureGroup(isExpanded: $open) {
                    ForEach(extra) { f in
                        Toggle(f.path, isOn: Binding { port.isOn(f) } set: { port.set(f, $0) }).toggleStyle(.checkbox)
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Text("Steam program files, \(on == 0 ? "none" : "\(on)") of \(extra.count) on")
                        Text("Parts of the Steam program that are also in this folder. The Steam choice works the same with these off.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
    }
}

struct GroupRow: View {
    var port: Port, group: FileGroup, launcher = false
    @State private var open = false
    func isOn(_ f: GameFile) -> Bool { launcher ? port.isOnForLauncher(f) : port.isOn(f) }
    func askers(_ f: GameFile) -> [String] { launcher ? port.launcherAskers(f) : port.askers(f) }

    var body: some View {
        let on = group.files.filter(isOn).count
        DisclosureGroup(isExpanded: $open) {
            ForEach(group.files) { FileRow(port: port, file: $0, launcher: launcher) }
        } label: {
            Toggle(isOn: Binding { on > 0 } set: { launcher ? port.setForLauncher(group.files, $0) : port.set(group, $0) }) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading) {
                        Text(group.title)
                        Text(group.detail).font(.callout).foregroundStyle(.secondary)
                        ForEach(group.files.filter { !isOn($0) && !askers($0).isEmpty }) { f in
                            Label("\(f.name) is off, but \(askers(f).prefix(3).formatted()) needs it to start", systemImage: "exclamationmark.triangle")
                                .font(.callout).foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    Text(on == group.files.count ? "\(on)" : "\(on) of \(group.files.count)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct FileRow: View {
    var port: Port, file: GameFile, launcher = false
    var on: Bool { launcher ? port.isOnForLauncher(file) : port.isOn(file) }
    var body: some View {
        Toggle(isOn: Binding { on } set: { launcher ? port.setForLauncher([file], $0) : port.set(file, $0) }) {
            Text(file.name).help(file.path)
            if !note.isEmpty { Text(note) }
        }
        .toggleStyle(.checkbox)
    }
    var note: String {
        if file.own { return "Transplant's own version is used first" }
        if on { return "" }
        let askers = launcher ? port.launcherAskers(file) : port.askers(file)
        return askers.isEmpty ? "" : "\(askers.prefix(3).formatted()) asks for this when it starts"
    }
}

/// What the game counts on Windows to have.
struct LackingSection: View {
    var port: Port, absent: [String]
    var body: some View {
        Section {
            ForEach(port.missing) { f in
                HStack(alignment: .firstTextBaseline) {
                    Label {
                        Text("\(f.name) is missing")
                        Text("\(f.askedBy.prefix(3).formatted()) \(f.product.hasPrefix("DirectX") ? "asks for it, and may crash without it" : "needs it to start"). "
                             + (f.product.isEmpty ? "It is not in this folder, so the game may not be complete." : "It is part of \(f.product), a free download from Microsoft."))
                            .font(.callout).foregroundStyle(.secondary)
                    } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
                    Spacer()
                    if !f.product.isEmpty { Button("Add File…") { Task { await port.addMissing() } } }
                }
            }
            ForEach(port.added) { f in
                Label {
                    Text(f.name)
                    Text("\(f.product). " + (f.source == "DAISY" ? "Comes with DAISY." : "Taken from \(f.source).")).font(.callout).foregroundStyle(.secondary)
                } icon: { Image(systemName: "checkmark.circle").foregroundStyle(.green) }
            }
            ForEach(port.unsure) { f in
                Label("\(f.askedBy.prefix(3).formatted()) asks for \(f.name), which is not in this folder. The game may not need it.", systemImage: "info.circle").foregroundStyle(.secondary)
            }
            if !absent.isEmpty {
                Label("Transplant does not have these parts of Windows yet: \(absent.formatted()). Many games run without them.", systemImage: "info.circle").foregroundStyle(.secondary)
            }
        } header: {
            Text("Files the Game Lacks")
        } footer: {
            if !port.added.isEmpty { Text("Transplant puts the checked files in the app for you. Your game folder stays as it is.").foregroundStyle(.secondary) }
        }
    }
}

struct SteamSection: View {
    @Bindable var port: Port
    var body: some View {
        Section("Steam") {
            choice("none", "No Steam", "Transplant answers for Steam, without an account. Some games stop at their menu this way.")
            choice("account", "My Steam account", "Steam on this Mac confirms that you own the game while it builds. The app then plays offline.")
            if port.settings.steam == "account" {
                TextField("Steam App ID", value: $port.settings.steamAppID, format: .number.grouping(.never)).padding(.leading, 26)
            }
            choice("game", "The game's own Steam files", "Uses the steam_api.dll in the game folder as it is. Valve's original expects the Steam program, which an iPhone does not have.")
            Label { Text(used) } icon: { Image(systemName: "arrow.turn.down.right") }.foregroundStyle(.secondary)
        }
    }

    /// Whose Steam code goes into the app, in one line.
    var used: String {
        let own = port.scan.steam.files.first { $0.id == "steam_api.dll" }?.path
        if port.settings.steam == "game", let own { return "This build uses the game's \(own). None of Transplant's Steam code goes in." }
        return (port.settings.steam == "account" ? "This build uses Transplant's Steam code." : "This build uses Transplant's stand-in for Steam.")
            + (own.map { " The game's \($0) is not used." } ?? "")
            + (port.settings.steam == "account" && !port.launcher.isEmpty ? " The launcher runs without Steam." : "")
    }

    func choice(_ id: String, _ title: String, _ detail: String) -> some View {
        Choice(picked: $port.settings.steam, id: id, title: title, detail: detail, why: port.scan.steam.choices[id] ?? "")
    }
}

/// One of a few options with an explanation. why: the reason it cannot be picked here.
struct Choice: View {
    @Binding var picked: String
    var id: String, title: String, detail: String, why = ""
    var body: some View {
        Button { picked = id } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: picked == id ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(picked == id ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(why.isEmpty ? detail : why).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!why.isEmpty)
        .accessibilityAddTraits(picked == id ? .isSelected : [])
    }
}

