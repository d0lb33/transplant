// The window: a sidebar of shelves and games, and the library as a grid of covers.
import SwiftUI

struct Main: View {
    @Bindable var library: Library
    @State private var over = false

    enum Place: Hashable { case shelf(Library.Shelf), page(Library.Page), game(Port) }        // the devices are a list of their own, under this one
    private var place: Binding<Place?> {
        Binding { library.device != nil ? nil : library.page.map(Place.page) ?? library.selected.map(Place.game) ?? .shelf(library.shelf) } set: { new in
            switch new {
            case .shelf(let s): library.selected = nil; library.shelf = s
            case .page(.builds): library.showBuilds()
            case .page(.storage): library.showStorage()
            case .game(let p): library.selected = p
            case nil: break
            }
        }
    }

    @AppStorage("welcomed") private var welcomed = false
    private var welcome: Bool { library.welcoming || (!welcomed && library.ports.isEmpty && !Demo.on) }
    private func endWelcome() { withAnimation { welcomed = true; library.welcoming = false } }

    var body: some View {
        Group {
            if Places.notInstalled {
                BlockedPage(symbol: "arrow.down.app", title: "Move Transplant to Applications", text: "Drag Transplant to the Applications folder and open it from there. From here it cannot keep its place between visits.")
            } else if !SharedFolder.shared.place.problem.isEmpty {
                BlockedPage(symbol: "externaldrive.badge.questionmark", title: "Transplant Cannot Open Your Library", text: SharedFolder.shared.place.problem) { SharedFolder.shared.look() }
            } else if welcome { Welcome(library: library, over: over, done: endWelcome).transition(.opacity) }
            else { games }
        }
        .onChange(of: library.selected) { if library.selected != nil, welcome { endWelcome() } }
        .dropDestination(for: URL.self) { urls, _ in
            guard !Places.notInstalled, SharedFolder.shared.place.problem.isEmpty, let url = urls.first(where: \.isFileURL) else { return false }
            Task { await library.add(url) }
            return true
        } isTargeted: { over = $0 }
        .overlay {
            if over {
                RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.tint, lineWidth: 3).padding(6).allowsHitTesting(false)
            }
        }
        .sheet(item: $library.sheet) { sheet in
            switch sheet.kind {
            case .log: LogSheet(port: sheet.port)
            case .send: SendSheet(port: sheet.port)
            case .mods: ModsSheet(port: sheet.port)
            }
        }
        .modifier(RenameAlert(library: library))
        .sheet(item: $library.choosing) { SavesSheet(choice: $0) }
        .sheet(isPresented: $library.addingBuilds) { AddBuildsSheet(library: library) }
        .sheet(isPresented: $library.gettingApp) { PhoneAppSheet() }
        .sheet(isPresented: Binding { ThisMac.shared.asking } set: { ThisMac.shared.asking = $0 }) { SetupSheet() }
        .sheet(isPresented: Binding { Updates.shared.asking } set: { Updates.shared.asking = $0 }) { UpdateSheet() }
        .modifier(Questions(library: library))
    }

    private var games: some View {
        NavigationSplitView {
            List(selection: place) {
                Section("Library") {
                    ForEach(Library.Shelf.allCases) { shelf in
                        Label(shelf.rawValue, systemImage: shelf.symbol)
                            .badge(shelf == .all ? 0 : library.ports.filter(shelf.holds).count)
                            .tag(Place.shelf(shelf))
                    }
                    Label("Builds", systemImage: "hammer.fill").badge(BuildQueue.shared.count).tag(Place.page(.builds))
                    Label("Storage", systemImage: "internaldrive").tag(Place.page(.storage))
                }
                if !library.found.isEmpty {
                    Section("Games") {
                        ForEach(library.found) { port in
                            SidebarRow(port: port).tag(Place.game(port)).contextMenu { GameMenu(library: library, port: port) }
                        }
                    }
                }
            }
            .modifier(BottomBar { VStack(spacing: 0) { UpdateLine(); DevicesPanel(library: library) } })
            .onDeleteCommand { if let port = library.selected, !port.building { library.removing = port } }
            .navigationSplitViewColumnWidth(min: 190, ideal: 232, max: 320)
        } detail: {
            Group {
                if case .new? = library.device { NewDevicePage(library: library) }
                else if case .one(let id)? = library.device, let d = Nearby.shared.devices.first(where: { $0.id == id }) { DevicePage(library: library, device: d).id(id) }
                else if library.page == .builds { BuildsPage(library: library) }
                else if library.page == .storage { StoragePage(library: library) }
                else if let port = library.selected { GamePage(library: library, port: port).id(ObjectIdentifier(port)) }
                else { Shelf(library: library) }
            }
        }
        .searchable(text: $library.search, prompt: "Search Games")
        .onChange(of: library.search) { if !library.search.isEmpty { library.selected = nil; library.shelf = .all } }
    }
}

/// What the person is asked, and what went wrong.
struct Questions: ViewModifier {
    @Bindable var library: Library
    func body(content: Content) -> some View {
        content
        .confirmationDialog("Remove \(library.removing?.title ?? "")?", isPresented: Binding { library.removing != nil } set: { if !$0 { library.removing = nil } }, presenting: library.removing) { port in
            Button("Remove from Library") { Task { await library.remove(port, trash: false) } }
            if port.hasBuild {
                Button("Remove and Move Files to Trash", role: .destructive) { Task { await library.remove(port, trash: true) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { port in
            Text("You can take it off the list and keep everything, or also move Transplant's copy of the game, its settings and its builds to the Trash. The folder you added it from is not touched, and saves stay.\(port.zipOnly ? " Only the zip of this game is kept, and it goes to the Trash too." : "")")
        }
        .confirmationDialog("Forget \(library.forgetting?.name ?? "")?", isPresented: Binding { library.forgetting != nil } set: { if !$0 { library.forgetting = nil } }, presenting: library.forgetting) { d in
            Button("Forget Device", role: .destructive) { if library.device == .one(d.id) { library.selected = nil }; Nearby.shared.forget(d) }
        } message: { _ in Text("This Mac can no longer send to it or read its log until you pair them again. The games on it stay.") }
        .alert("Add the Newer Version?", isPresented: Binding { library.newer != nil } set: { if !$0 { library.newer = nil } }, presenting: library.newer) { new in
            Button("Replace") { Task { await library.add(new.url, update: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { new in Text("\(new.title) is already in your library, and the folder you dropped has different files. Transplant can take them in place of its copy. Your settings and saves stay, and the old files go to the Trash. Then build the game again.") }
        .alert(library.problemTitle, isPresented: Binding { library.problem != nil } set: { if !$0 { library.problem = nil } }) {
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
            CoverView(port: port, radius: 4).frame(width: 22, height: 33).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(port.title).lineLimit(1)
                if port.building { ProgressView(value: port.fraction).controlSize(.mini) }
            }
            Spacer(minLength: 0)
            if BuildQueue.shared.waiting.contains(where: { $0.port === port }) { Image(systemName: "clock").foregroundStyle(.secondary).accessibilityLabel("In the build queue") }
            if port.status == .attention || port.status == .away { Image(systemName: port.status.symbol).foregroundStyle(.orange).accessibilityLabel(port.status.rawValue) }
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
        Menu(BuildQueue.shared.waits ? "Add to Build Queue" : "Build") {
            ForEach(port.targets, id: \.self) { t in Button("For \(t == "iphone" ? "a Separate App" : Port.name(t))") { port.queue(t) }.disabled(!BuildQueue.shared.takes(port, t)) }
        }
        if BuildQueue.shared.waiting.contains(where: { $0.port === port }) { Button("Remove from Build Queue") { BuildQueue.shared.remove(port) } }
        Button("Send to iPhone or iPad…") { library.sheet = .init(kind: .send, port: port) }
        Divider()
        Button("Rename…") { library.renaming = port }
        CoverCommands(port: port)
        Divider()
        Button(port.zipOnly ? "Show Game Zip" : "Show Game Folder") { port.showFiles() }.disabled(port.away != nil)
        Button("Move Game Files…") { port.chooseMove() }.disabled(!port.canMove)
        if port.zipOnly { Button("Restore Game Folder") { port.restoreFolder() }.disabled(!port.canMove) }
        else { Button("Keep Only the Zip…") { port.chooseKeepZip() }.disabled(!port.canKeepZip) }
        Button("Export Settings and Logs…") { Task { await port.export() } }.disabled(port.exporting)
        Divider()
        Button("Remove…", role: .destructive) { library.removing = port }.disabled(port.building || port.moving)
    }
}

struct Shelf: View {
    @Bindable var library: Library
    @FocusState private var focus: Port?
    private let gap: CGFloat = 26, small: CGFloat = 164

    var body: some View {
        let ports = library.found.filter(library.shelf.holds)
        Group {
            if library.ports.isEmpty {
                EmptyLibrary(library: library).modifier(ClearToolbar())
            } else if ports.isEmpty && library.adding == nil {
                if library.search.isEmpty {
                    ContentUnavailableView("No Games Here", systemImage: library.shelf.symbol, description: Text(["Ready": "A game moves here when its build is finished.", "Not Built": "Every game in the library has been built."][library.shelf.rawValue] ?? "Nothing needs your attention."))
                } else { ContentUnavailableView.search(text: library.search) }
            } else {
                GeometryReader { g in
                    let columns = max(2, Int((g.size.width - 2 * 28 + gap) / (small + gap)))
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(maximum: 240), spacing: gap, alignment: .top), count: columns), alignment: .leading, spacing: 30) {
                            ForEach(ports) { port in
                                Tile(port: port, focused: focus == port)
                                    .onTapGesture { library.selected = port }
                                    .accessibilityAddTraits(.isButton).accessibilityAction { library.selected = port }
                                    .modifier(CoverDrop(port: port, radius: Tile.radius))
                                    .contextMenu { GameMenu(library: library, port: port) }
                                    .focusable().focusEffectDisabled().focused($focus, equals: port)
                                    .onKeyPress(.return) { library.selected = port; return .handled }
                                    .onKeyPress(.space) { library.selected = port; return .handled }
                            }
                            if let name = library.adding, library.search.isEmpty { AddingTile(name: name) }
                        }
                        .padding(.horizontal, 28).padding(.top, 14).padding(.bottom, 32)
                    }
                    .modifier(SoftEdge())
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
                    .disabled(library.adding != nil).help("Add a Windows game folder or a Mac game")
            }
        }
        .navigationTitle(library.shelf.rawValue)
        .navigationSubtitle(library.ports.isEmpty ? "" : "\(ports.count) \(ports.count == 1 ? "game" : "games")")
    }
}

struct Tile: View {
    static let radius: CGFloat = 16
    var port: Port, focused = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CoverView(port: port, radius: Tile.radius).modifier(Lift())
                .overlay { if focused { RoundedRectangle(cornerRadius: Tile.radius + 5, style: .continuous).inset(by: -5).stroke(Color.accentColor, lineWidth: 3) } }
                .padding(.bottom, 8)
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
            .shadow(color: .black.opacity(over ? 0.30 : 0.20), radius: over ? 16 : 7, y: over ? 9 : 3)
            .scaleEffect(over && !still ? 1.02 : 1)
            .animation(still ? nil : .smooth(duration: 0.22), value: over)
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
        } else if Mover.shared.now?.port === port {
            HStack(spacing: 6) {
                ProgressView(value: Mover.shared.fraction).controlSize(.small)
                Text("\(Int(Mover.shared.fraction * 100))%").monospacedDigit()
            }
            .font(.subheadline).foregroundStyle(.secondary).frame(height: 16).help("Moving the game's files")
        } else if BuildQueue.shared.waiting.contains(where: { $0.port === port }) {
            Label("In the build queue", systemImage: "clock").labelStyle(Tight(color: .secondary)).font(.subheadline).foregroundStyle(.secondary).frame(height: 16)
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
        case .away: "externaldrive.badge.questionmark"
        case .moving: "externaldrive"
        }
    }
    var color: Color {
        switch self {
        case .ready: .green
        case .attention, .away: .orange
        default: .secondary
        }
    }
}

struct AddingTile: View {
    var name: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            RoundedRectangle(cornerRadius: Tile.radius, style: .continuous).fill(.quaternary).aspectRatio(2 / 3, contentMode: .fit).overlay { ProgressView() }.padding(.bottom, 6)
            Text(name).font(.headline).lineLimit(1)
            Text("Looking through it").font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: what macOS 26 has, and what stands in for it before that

/// Under a list, over what scrolls there.
struct BottomBar<Bar: View>: ViewModifier {
    @ViewBuilder var bar: Bar
    func body(content: Content) -> some View {
        if #available(macOS 26, *) { content.safeAreaBar(edge: .bottom, spacing: 0) { bar } }
        else { content.safeAreaInset(edge: .bottom, spacing: 0) { bar.background(.bar) } }
    }
}
/// What scrolls fades under the toolbar.
struct SoftEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) { content.scrollEdgeEffectStyle(.soft, for: .top) } else { content }
    }
}
/// For a page where nothing scrolls under the toolbar.
struct ClearToolbar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) { content.toolbarBackgroundVisibility(.hidden, for: .windowToolbar) } else { content }
    }
}
/// The one thing to do on a page.
struct MainButton: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) { content.buttonStyle(.glassProminent).controlSize(.extraLarge) }
        else { content.buttonStyle(.borderedProminent).controlSize(.large) }
    }
}
/// The ground of a note, the same as a section of a grouped form has.
extension View {
    func card() -> some View { padding(14).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous)) }
}
