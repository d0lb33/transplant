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

struct RenameAlert: ViewModifier {
    @Bindable var library: Library
    @State private var text = ""
    func body(content: Content) -> some View {
        content
            .onChange(of: library.renaming) { if let port = library.renaming { text = port.title } }
            .alert("Rename Game", isPresented: Binding { library.renaming != nil } set: { if !$0 { library.renaming = nil } }, presenting: library.renaming) { port in
                TextField("Name", text: $text, prompt: Text(port.settings.title))
                Button("Rename") { if !GameName.clean(text).isEmpty { library.rename(port, text) } }
                    .keyboardShortcut(.defaultAction).disabled(GameName.clean(text).isEmpty)
                if port.renamed { Button("Use Original Name") { library.rename(port, "") } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Paired devices show this name too. Builds, files and saves stay as they are.") }
    }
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
            PlaySection(port: port)
            if port.macApp != nil { PictureSection(port: port) }
            PartsSection(port: port)
            SteamSection(port: port)
            AddedFilesSection(port: port)
            SavesSection(port: port)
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
                    Text("Prepare graphics ahead of time")
                    Text("Recommended. Makes the game's shaders, the small programs that draw it, while building. The game then stutters less. Turn this off only to find out whether they cause a problem.")
                }
                if port.settings.bits == 64 {
                    Toggle(isOn: Binding { port.settings.deviceShaders == true } set: { port.settings.deviceShaders = $0 ? true : nil }) {
                        Text("Make missing DirectX 12 graphics while playing (experimental)")
                        Text("For DirectX 12 games on iPhone and iPad. Try it if parts of the picture are missing. The device then makes what the build lacks the first time, and keeps it. The first build with this gets the shader translator from the internet. In Transplant on your iPhone or iPad it comes with the next update of the app. It has no effect on other games.")
                    }
                }
            }
            Section("Game Files") {
                let size = port.scan.bytes.formatted(.byteCount(style: .file))
                Choice(picked: $port.settings.gameFiles, id: "blocks", title: "Compressed (recommended)", detail: "Takes the least space, and the game plays straight from it. Building takes a little longer.")
                Choice(picked: $port.settings.gameFiles, id: "plain", title: "Not compressed", detail: "Up to \(size), and quicker to make. Any zip program can open it.")
                Choice(picked: $port.settings.gameFiles, id: "none", title: "Leave them out", detail: "For when an earlier build made them already. The app also takes the game's folder.")
                Choice(picked: $port.settings.gameFiles, id: "inside", title: "Inside the app", detail: "Nothing to add later, but the app holds all \(size), and so does every new build.")
            }
            LocationSection(port: port)
        }
    }
}

/// The settings of a running game that can be chosen before it starts. The names are those the game saves them by (ios/TouchController.m, ios/PerfMonitor.m).
struct Picture {
    var key: String, name: String, choices: [(name: String, value: Int)]
    static let uncapped = 1000                      // DAISY_UNCAPPED in ios/PerfMonitor.h
    static let native = 100_000                     // more than any screen has is its own (daisy_line_names). macOS takes an argument of -1 for a name
    static let onOff = [(name: "On", value: 1), (name: "Off", value: 0)]
    static let rate = Picture(key: "DaisyFrameRate", name: "Frame rate", choices: [("Auto", 0), ("30 fps", 30), ("40 fps", 40), ("60 fps", 60), ("120 fps", 120), ("Uncapped", uncapped)])
    static let lines = Picture(key: "DaisyResolution", name: "Highest resolution", choices: [("Auto", 0)] + [540, 720, 900, 1080, 1440, 2160].map { ("\($0)p", $0) } + [("Native", native)])
    static let counter = Picture(key: "DaisyPadFPS", name: "FPS counter", choices: onOff)
    static let details = Picture(key: "DaisyPerfDetails", name: "Performance details", choices: onOff)
    static let hud = Picture(key: "DaisyMetalHUD", name: "Metal HUD", choices: onOff)
    static let all = [rate, lines, counter, details, hud]
}

struct PictureSection: View {
    var port: Port
    var body: some View {
        Section {
            ForEach(Picture.all, id: \.key) { one in
                Picker(one.name, selection: Binding { port.picture[one.key] } set: { port.picture[one.key] = $0 }) {
                    Text("As in the game").tag(Int?.none)
                    Divider()
                    ForEach(one.choices, id: \.value) { Text($0.name).tag(Int?.some($0.value)) }
                }
            }
        } header: {
            Text("Picture on This Mac")
        } footer: {
            Text("Used each time the game starts from here. “As in the game” keeps what you last chose in the game’s own settings. Many games have a resolution of their own: if one draws less than the highest you allow here, raise it in the game’s settings. One above the screen’s own counts as Native.")
                .foregroundStyle(.secondary)
        }
        .onAppear { port.readPicture() }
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
                if port.scan.bits == 32 {
                    Picker(port.settings.launcher == nil ? "Program" : "Then runs",
                           selection: Binding { port.settings.exe } set: { exe in Task { await port.look(program: exe) } }) {
                        ForEach(port.scan.programs.filter { $0.exe != port.settings.launcher }, id: \.exe) { Text($0.exe).tag($0.exe) }
                    }
                }
                if port.scan.bits == 64 { ProgramPicker(port: port) }
                if port.settings.launcher != nil {
                    Toggle(isOn: Binding { port.settings.skipLauncher == true } set: { skip in Task { await port.look(skip: skip) } }) {
                        Text("Skip the launcher")
                        Text(port.launcher.isEmpty ? "The game starts directly, with the launch options under Settings."
                             : "The launcher runs first, and the game starts when it closes. Turn this on if the launcher does not draw its window or does not start the game.")
                    }
                }
                LabeledContent(port.zipOnly ? "Folder, only in the zip" : "Folder") {
                    HStack {
                        Text((port.settings.folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Button("Show") { port.showFiles() }.disabled(port.away != nil)
                    }
                }
                if !port.scan.preset.isEmpty {
                    Label("Uses settings that were tested with this game", systemImage: "checkmark.seal").foregroundStyle(.secondary)
                }
                ForEach(port.scan.notes.filter { !$0.hasPrefix("Transplant picks the files of a 64-bit game by itself.") }, id: \.self) { Label($0, systemImage: "info.circle").foregroundStyle(.secondary) }
            }
            if let runtime = port.scan.runtime, !port.missing.isEmpty || !port.unsure.isEmpty || !port.added.isEmpty || !port.coming.isEmpty || !runtime.absent.isEmpty { LackingSection(port: port, absent: runtime.absent) }
            LibrariesSection(port: port)
            if port.scan.bits == 32 {
                Section {
                    if let files = port.launcherGroup { GroupRow(port: port, group: files, launcher: true) }
                    ForEach(port.scan.groups) { GroupRow(port: port, group: $0) }
                    if port.steamMode == "game" { SteamFiles(port: port) }
                } header: {
                    Text("Files to Translate")
                    if port.customized { Text("“\(port.setTitle(port.activeSet))” can add to these or leave some out").font(.callout).foregroundStyle(.secondary) }
                } footer: {
                    HStack {
                        Text("\(port.total) \(port.total == 1 ? "file" : "files"), with the program\(port.launcher.isEmpty ? "" : "s")").foregroundStyle(.secondary)
                        Spacer()
                        if port.looking { ProgressView().controlSize(.small) }
                        Button("Look Again") { Task { await port.look() } }.help("Read the game's folder again")
                    }
                }
            }
            ConfigurationSection(port: port)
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
            ForEach(port.coming) { f in
                HStack(alignment: .firstTextBaseline) {
                    Label {
                        Text(f.name)
                        Text("\(f.product). Transplant downloads it from Microsoft when you build.").font(.callout).foregroundStyle(.secondary)
                    } icon: { Image(systemName: "arrow.down.circle").foregroundStyle(.tint) }
                    Spacer()
                    Button("Add File…") { Task { await port.addMissing() } }.help("For a Mac without internet: choose Microsoft’s installer, or the file itself")
                }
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
            if !port.added.isEmpty || !port.coming.isEmpty { Text("Transplant puts these files in the app for you. Your game folder stays as it is.").foregroundStyle(.secondary) }
        }
    }
}

/// One of a few options with an explanation.
struct Choice: View {
    @Binding var picked: String
    var id: String, title: String, detail: String
    var body: some View {
        Button { picked = id } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: picked == id ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(picked == id ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked == id ? .isSelected : [])
    }
}

private struct ConfigurationSection: View {
    var port: Port
    @State private var snapshot: String?
    private func date(_ name: String) -> String {
        Date(timeIntervalSince1970: (Double(name) ?? 0) / 1e9).formatted(date: .abbreviated, time: .standard)
    }
    var body: some View {
        Section("Saved Settings") {
            LabeledContent("Settings file") {
                Button("Show in Finder") {
                    NSWorkspace.shared.selectFile(port.place.appending(path: "port.json").path, inFileViewerRootedAtPath: port.place.path)
                }
            }
            LabeledContent("Previous settings") {
                if port.history.isEmpty { Text("No previous versions").foregroundStyle(.secondary) }
                else {
                    Menu("Restore…") {
                        ForEach(port.history, id: \.self) { name in
                            Button(date(name)) { snapshot = name }
                        }
                    }.fixedSize()
                }
            }
        }
        .disabled(Demo.on || port.playing || port.sending)
        .alert("Restore previous configuration?", isPresented: Binding { snapshot != nil } set: { if !$0 { snapshot = nil } }, presenting: snapshot) { name in
            Button("Cancel", role: .cancel) {}
            Button("Restore") { Task { if await port.flushSettings() { await port.configure(restore: name) } } }
        } message: { name in
            Text("Use the settings saved on \(date(name)). The current settings will stay in history. This keeps your game files, builds and saves in place.")
        }
    }
}
