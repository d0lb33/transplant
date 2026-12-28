// The mods of the game on this Mac. They lie in the game's own data, as on a device, and the code that keeps them is the device's (ios/Mods.m).
// macOS asks before Transplant may read another app's data, so nothing is read until the person opens the list.
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable final class ModList {
    struct Mod: Identifiable, Equatable, Sendable { var id: String, name: String, version: String, about: String, blocked: String, files: Int, on: Bool, clashes: Int, clash: String }
    struct Shown: Equatable, Sendable { var mods = [Mod](), profile = "Default", profiles = ["Default"] }
    enum State: Equatable { case reading, notOpened, refused, ready(Shown) }
    private(set) var state = State.reading
    private(set) var busy = false
    var problem = ""
    private let app: URL?
    init(_ app: URL?) { self.app = app }
    init(shown: Shown) { app = nil; state = .ready(shown) }      // made up, for pictures

    var shown: Shown { if case .ready(let s) = state { s } else { Shown() } }
    var order: [String] { shown.mods.filter(\.on).map(\.id) }

    /// Changes the list, or only reads it.
    func change(_ what: (@Sendable (DaisyMods) throws -> Void)? = nil) async {
        guard let app, !busy else { return }
        busy = true
        defer { busy = false }
        let (now, wrong) = await Task.detached(priority: .userInitiated) { () -> (State, String) in
            guard let at = SaveSync.place(app) else { return (.notOpened, "") }
            switch SaveSync.look(at.root, apart: at.manifest != nil) {
            case .ready: break
            case .refused: return (.refused, "")
            default: return (.notOpened, "")
            }
            daisy_mods_of(at.bundle)
            var wrong = ""
            do { if let what, let mods = DaisyMods(root: at.root) { try what(mods) } } catch { wrong = error.localizedDescription }
            guard let mods = DaisyMods(root: at.root) else { return (.notOpened, wrong) }
            let on = mods.order ?? [], clashes = mods.conflicts ?? [:]
            let rest = mods.installed.keys.filter { !on.contains($0) }.sorted { Self.text(mods, $0, "name").localizedStandardCompare(Self.text(mods, $1, "name")) == .orderedAscending }
            let list = (on + rest).map { id in
                Mod(id: id, name: Self.text(mods, id, "name"), version: Self.text(mods, id, "version"), about: Self.text(mods, id, "description"), blocked: Self.text(mods, id, "blocked"),
                    files: (mods.installed[id]?["files"] as? [AnyHashable: Any])?.count ?? 0, on: on.contains(id), clashes: clashes[id]?.count ?? 0, clash: clashes[id]?.first as? String ?? "")
            }
            return (.ready(Shown(mods: list, profile: mods.profile, profiles: mods.profiles.keys.sorted())), wrong)
        }.value
        state = now
        problem = wrong
    }
    private nonisolated static func text(_ mods: DaisyMods, _ id: String, _ key: String) -> String { mods.installed[id]?[key] as? String ?? "" }

    func add(_ files: [URL]) async { await change { mods in for f in files { _ = try mods.install(f) } } }
    func set(_ mod: Mod, _ on: Bool) async { let ids = on ? order + [mod.id] : order.filter { $0 != mod.id }; await change { try $0.setOrder(ids) } }
    func move(_ mod: Mod, by n: Int) async {
        var ids = order
        guard let i = ids.firstIndex(of: mod.id), ids.indices.contains(i + n) else { return }
        ids.swapAt(i, i + n)
        let new = ids
        await change { try $0.setOrder(new) }
    }
    func remove(_ mod: Mod) async { await change { try $0.remove(mod.id) } }
    func use(_ profile: String) async { await change { try $0.selectProfile(profile, create: false) } }
    func make(_ profile: String) async { await change { try $0.selectProfile(profile, create: true) } }
    func deleteProfile() async { let name = shown.profile; await change { try $0.deleteProfile(name) } }
}

/// How the game starts on this Mac: its launch options, and its mods.
struct PlaySection: View {
    @Bindable var port: Port
    var body: some View {
        Section("Play") {
            TextField(text: $port.settings.launch, prompt: Text("None")) {
                Text("Launch options")
                Text(port.launcher.isEmpty ? "Used the next time the game starts" : "The game gets these after the ones its launcher gives it")
                if let first = port.scan.starterOptions, !first.isEmpty { Text("The game’s starter always adds \(first.joined(separator: " ")) in front") }
            }
            if port.macApp != nil {
                LabeledContent {
                    Button("Mods…") { Delegate.library.sheet = .init(kind: .mods, port: port) }.disabled(port.playing)
                } label: {
                    Text("Mods on this Mac")
                    Text(port.playing ? "Close the game to change them." : "Replace textures and other files of the game. macOS may ask whether Transplant can read the game’s files.")
                }
            }
        }
    }
}

struct ModsSheet: View {
    var port: Port
    @State var list: ModList
    @State private var naming = false
    @State private var name = ""
    @State private var removing: ModList.Mod?
    @Environment(\.dismiss) private var dismiss
    init(port: Port, list: ModList? = nil) { self.port = port; _list = State(initialValue: list ?? ModList(port.macApp)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Mods").font(.title2.bold())
                Text(port.title).foregroundStyle(.secondary).lineLimit(1)
                if list.busy { ProgressView().controlSize(.small) }
                Spacer()
                if case .ready(let s) = list.state { profiles(s) }
            }
            if !list.problem.isEmpty { Notice(symbol: "exclamationmark.triangle.fill", color: .orange, title: "That did not work", text: list.problem) { Button("OK") { list.problem = "" } } }
            Group {
                switch list.state {
                case .reading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .notOpened: ContentUnavailableView("Open the Game Once First", systemImage: "play.circle", description: Text("Mods are kept with the game’s files on this Mac, which are made the first time it opens."))
                case .refused: ContentUnavailableView("Transplant Can’t Read This Game’s Files", systemImage: "lock", description: Text("You can change that in System Settings > Privacy & Security."))
                case .ready(let s): if s.mods.isEmpty { ContentUnavailableView("No Mods Yet", systemImage: "shippingbox", description: Text("Add a ZIP or .daisymod file. The game’s own files stay as they are.")) } else { rows(s) }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(20).frame(minWidth: 520, idealWidth: 600, minHeight: 360, idealHeight: 440)
        .disabled(list.busy || port.playing)
        .dropDestination(for: URL.self) { urls, _ in
            guard case .ready = list.state, !port.playing, !urls.isEmpty else { return false }
            Task { await list.add(urls) }
            return true
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button("Add Mod…", action: choose).disabled(!there)
                Button("Play Once Without Mods") { dismiss(); Task { await port.open(mods: false) } }.disabled(list.order.isEmpty || port.playing)
                    .help("For when a mod keeps the game from starting")
            }
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .alert("New Profile", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Create") { Task { await list.make(name) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("It starts with the mods that are on now.") }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, presenting: removing) { mod in
            Button("Remove", role: .destructive) { Task { await list.remove(mod) } }
        } message: { _ in Text("It goes from every profile. The file you added it from stays.") }
        .task { await list.change() }
    }
    private var there: Bool { if case .ready = list.state { !list.busy && !port.playing } else { false } }

    private func profiles(_ s: ModList.Shown) -> some View {
        Menu("Profile: \(s.profile)") {
            ForEach(s.profiles, id: \.self) { p in Toggle(p, isOn: Binding { p == s.profile } set: { _ in if p != s.profile { Task { await list.use(p) } } }) }
            Divider()
            Button("New Profile…") { name = ""; naming = true }
            Button("Delete “\(s.profile)”") { Task { await list.deleteProfile() } }.disabled(s.profiles.count < 2)
        }.fixedSize()
    }
    private func rows(_ s: ModList.Shown) -> some View {
        Form {
            Section {
                ForEach(s.mods) { mod in
                    HStack(alignment: .firstTextBaseline) {
                        Toggle(isOn: Binding { mod.on } set: { on in Task { await list.set(mod, on) } }) {
                            Text(mod.version.isEmpty ? mod.name : "\(mod.name)  \(mod.version)")
                            if !mod.blocked.isEmpty { Text("Cannot be used here: \(mod.blocked)").foregroundStyle(.orange) }
                            else if !mod.about.isEmpty { Text(mod.about) }
                            if mod.clashes > 0 { Text("\(mod.clashes) \(mod.clashes == 1 ? "file is" : "files are") also in another mod that is on, such as \(mod.clash)").foregroundStyle(.orange) }
                        }
                        .disabled(!mod.blocked.isEmpty)
                        Menu {
                            Button("Move Up") { Task { await list.move(mod, by: -1) } }.disabled(!mod.on || list.order.first == mod.id)
                            Button("Move Down") { Task { await list.move(mod, by: 1) } }.disabled(!mod.on || list.order.last == mod.id)
                            Divider()
                            Button("Remove…", role: .destructive) { removing = mod }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for \(mod.name)")
                    }
                }
            } footer: { Text("If two mods have the same file, the one higher up is used.").foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
    }
    private func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.zip] + [UTType(filenameExtension: "daisymod")].compactMap { $0 }
        p.allowsMultipleSelection = true
        p.message = "Choose a mod for \(port.title)"; p.prompt = "Add"
        guard p.runModal() == .OK else { return }
        let files = p.urls
        Task { await list.add(files) }
    }
}
