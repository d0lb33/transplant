// The window: a sidebar of shelves and games, and the library as a grid of covers.
import SwiftUI

struct Main: View {
    @Bindable var library: Library
    @State private var over = false

    enum Place: Hashable { case shelf(Library.Shelf), game(Port) }
    private var place: Binding<Place?> {
        Binding { library.device != nil ? nil : library.selected.map(Place.game) ?? .shelf(library.shelf) } set: { new in
            switch new {
            case .shelf(let s): library.selected = nil; library.shelf = s
            case .game(let p): library.selected = p
            case nil: break
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: place) {
                Section("Library") {
                    ForEach(Library.Shelf.allCases) { shelf in
                        Label(shelf.rawValue, systemImage: shelf.symbol)
                            .badge(shelf == .all ? 0 : library.ports.filter(shelf.holds).count)
                            .tag(Place.shelf(shelf))
                    }
                }
                if !library.found.isEmpty {
                    Section("Games") {
                        ForEach(library.found) { port in
                            SidebarRow(port: port).tag(Place.game(port)).contextMenu { GameMenu(library: library, port: port) }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { DevicesPanel(library: library) }
            .onDeleteCommand { if let port = library.selected, !port.building { library.removing = port } }
            .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            Group {
                if case .new? = library.device { NewDevicePage(library: library) }
                else if case .one(let id)? = library.device, let d = Nearby.shared.devices.first(where: { $0.id == id }) { DevicePage(library: library, device: d).id(id) }
                else if let port = library.selected { GamePage(library: library, port: port).id(ObjectIdentifier(port)) }
                else { Shelf(library: library) }
            }
        }
        .searchable(text: $library.search, prompt: "Search Games")
        .onChange(of: library.search) { if !library.search.isEmpty { library.selected = nil; library.shelf = .all } }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { $0.isFileURL && $0.hasDirectoryPath }) else { return false }
            Task { await library.add(url) }
            return true
        } isTargeted: { over = $0 }
        .overlay {
            if over {
                RoundedRectangle(cornerRadius: 12).strokeBorder(.tint, lineWidth: 3).padding(4).allowsHitTesting(false)
            }
        }
        .sheet(item: $library.sheet) { sheet in
            switch sheet.kind {
            case .log: LogSheet(port: sheet.port)
            case .send: SendSheet(port: sheet.port)
            }
        }
        .sheet(item: $library.renaming) { RenameSheet(library: library, port: $0) }
        .sheet(item: $library.choosing) { SavesSheet(choice: $0) }
        .sheet(isPresented: $library.gettingApp) { PhoneAppSheet() }
        .confirmationDialog("Remove \(library.removing?.title ?? "")?", isPresented: Binding { library.removing != nil } set: { if !$0 { library.removing = nil } }, presenting: library.removing) { port in
            Button("Remove from Library") { Task { await library.remove(port, trash: false) } }
            if port.hasBuild {
                Button("Remove and Move Builds to Trash", role: .destructive) { Task { await library.remove(port, trash: true) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { port in
            Text("The game's folder, zips, IPAs and .transplant files stay where they are.\(port.hasBuild ? " Its settings, cover and builds, with any Mac app made here, stay too unless you move them to the Trash." : "")")
        }
        .confirmationDialog("Forget \(library.forgetting?.name ?? "")?", isPresented: Binding { library.forgetting != nil } set: { if !$0 { library.forgetting = nil } }, presenting: library.forgetting) { d in
            Button("Forget Device", role: .destructive) { if library.device == .one(d.id) { library.selected = nil }; Nearby.shared.forget(d) }
        } message: { _ in Text("This Mac can no longer send to it or read its log until you pair them again. The games on it stay.") }
        .alert("Something Went Wrong", isPresented: Binding { library.problem != nil } set: { if !$0 { library.problem = nil } }) {
            Button("OK") {}
        } message: { Text(library.problem ?? "") }
    }
}

extension Library {
    var found: [Port] { search.isEmpty ? ports : ports.filter { $0.title.localizedStandardContains(search) } }
}

struct SidebarRow: View {
    var port: Port
    var body: some View {
        HStack(spacing: 8) {
            CoverView(port: port, radius: 3).frame(width: 22, height: 33).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(port.title).lineLimit(1)
                if port.building { ProgressView(value: port.fraction).controlSize(.mini) }
            }
            Spacer(minLength: 0)
            if port.status == .attention { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Needs attention") }
        }
        .help(port.title)
    }
}

/// What can be done with a game without opening its page.
struct GameMenu: View {
    var library: Library, port: Port
    var body: some View {
        Button("Show Game") { library.selected = port }
        if port.building { Button("Stop Building") { port.stop() } }
        else { Button(["mac": "Build for This Mac", "library": "Build for iPhone and iPad"][port.target] ?? "Build Separate App") { Task { await port.build() } }.disabled(!port.canBuild) }
        Button("Send to iPhone or iPad…") { library.sheet = .init(kind: .send, port: port) }
        Divider()
        Button("Rename…") { library.renaming = port }
        CoverCommands(port: port)
        Divider()
        Button("Show Game Folder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: port.settings.folder) }
        Button("Export Settings and Logs…") { Task { await port.export() } }.disabled(port.exporting)
        Divider()
        Button("Remove…", role: .destructive) { library.removing = port }.disabled(port.building)
    }
}

struct Shelf: View {
    @Bindable var library: Library
    @FocusState private var focus: Port?
    private let gap: CGFloat = 24, small: CGFloat = 148

    var body: some View {
        let ports = library.found.filter(library.shelf.holds)
        Group {
            if library.ports.isEmpty {
                if let name = library.adding { Looking(name: name) } else { Welcome(library: library) }
            } else if ports.isEmpty && library.adding == nil {
                if library.search.isEmpty {
                    ContentUnavailableView("No Games Here", systemImage: library.shelf.symbol, description: Text(["Ready": "A game moves here when its build is finished.", "Not Built": "Every game in the library has been built."][library.shelf.rawValue] ?? "Nothing needs your attention."))
                } else { ContentUnavailableView.search(text: library.search) }
            } else {
                GeometryReader { g in
                    let columns = max(2, Int((g.size.width - 2 * 28 + gap) / (small + gap)))
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(maximum: 220), spacing: gap, alignment: .top), count: columns), alignment: .leading, spacing: 28) {
                            ForEach(ports) { port in
                                Tile(port: port, focused: focus == port).modifier(Lift())
                                    .onTapGesture { library.selected = port }
                                    .accessibilityAddTraits(.isButton).accessibilityAction { library.selected = port }
                                    .modifier(CoverDrop(port: port))
                                    .contextMenu { GameMenu(library: library, port: port) }
                                    .focusable().focusEffectDisabled().focused($focus, equals: port)
                                    .onKeyPress(.return) { library.selected = port; return .handled }
                                    .onKeyPress(.space) { library.selected = port; return .handled }
                            }
                            if let name = library.adding, library.search.isEmpty { AddingTile(name: name) }
                        }
                        .padding(28)
                    }
                    .onMoveCommand { way in
                        let step = [MoveCommandDirection.left: -1, .right: 1, .up: -columns, .down: columns][way] ?? 0
                        let i = focus.flatMap(ports.firstIndex) ?? -step
                        if ports.indices.contains(i + step) { focus = ports[i + step] }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { library.gettingApp = true } label: { Label("Get Transplant for iPhone and iPad", systemImage: "iphone.gen3") }
                    .help("Get the Transplant app for iPhone and iPad")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { library.choose() } label: { Label("Add Game", systemImage: "plus") }
                    .disabled(library.adding != nil).help("Add the folder of an installed Windows game")
            }
        }
        .navigationTitle(library.shelf.rawValue)
        .navigationSubtitle(library.ports.isEmpty ? "" : "\(ports.count) \(ports.count == 1 ? "game" : "games")")
    }
}

struct Tile: View {
    var port: Port, focused = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CoverView(port: port)
                .overlay { if focused { RoundedRectangle(cornerRadius: 14, style: .continuous).inset(by: -5).stroke(Color.accentColor, lineWidth: 4) } }
                .shadow(color: .black.opacity(0.28), radius: 7, y: 4).padding(.bottom, 6)
            Text(port.title).font(.headline).lineLimit(1)
            StatusLine(port: port)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(port.title), \(port.status.rawValue)\(port.building ? ", \(Int(port.fraction * 100)) percent" : "")")
    }
}

struct Lift: ViewModifier {
    @State private var over = false
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View {
        content
            .scaleEffect(over && !still ? 1.025 : 1)
            .animation(.easeOut(duration: 0.15), value: over)
            .onHover { over = $0 }
    }
}

struct StatusLine: View {
    var port: Port
    var body: some View {
        if port.building {
            HStack(spacing: 6) {
                ProgressView(value: port.fraction).controlSize(.small)
                Text("\(Int(port.fraction * 100))%").monospacedDigit()
            }
            .font(.subheadline).foregroundStyle(.secondary).frame(height: 16)
        } else {
            Label(port.status.rawValue, systemImage: port.status.symbol).labelStyle(Tight(color: port.status.color))
                .font(.subheadline).foregroundStyle(.secondary).frame(height: 16)
        }
    }
}
struct Tight: LabelStyle {
    var color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon.foregroundStyle(color); configuration.title }
    }
}
extension Port.Status {
    var symbol: String {
        switch self {
        case .notBuilt: "circle.dashed"
        case .building: "hammer"
        case .ready: "checkmark.circle.fill"
        case .attention: "exclamationmark.triangle.fill"
        }
    }
    var color: Color {
        switch self {
        case .ready: .green
        case .attention: .orange
        default: .secondary
        }
    }
}

struct AddingTile: View {
    var name: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary).aspectRatio(2 / 3, contentMode: .fit).overlay { ProgressView() }.padding(.bottom, 6)
            Text(name).font(.headline).lineLimit(1)
            Text("Looking through it").font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct Looking: View {
    var name: String
    var body: some View {
        VStack(spacing: 12) { ProgressView(); Text("Looking through \(name)").foregroundStyle(.secondary) }
    }
}

struct Welcome: View {
    var library: Library
    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                ForEach([-1, 1, 0], id: \.self) { i in
                    DrawnCover(title: ["Harbor", "Rally", "Moth"][i + 1]).frame(width: 108)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                        .rotationEffect(.degrees(Double(i) * 11), anchor: .bottom).offset(x: CGFloat(i) * 62, y: i == 0 ? 0 : 8)
                }
            }
            .padding(.bottom, 18).accessibilityHidden(true)
            Text("Add Your First Game").font(.system(size: 26, weight: .black).width(.expanded))
            Text("Drop the folder of an installed Windows game here, or choose it. Transplant reads the folder and leaves it as it is.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 400)
            Button("Choose Folder…") { library.choose() }.buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 6)
        }
        .padding(30)
    }
}
