// One game: its cover and the one thing to do next on the cover's colour, then what needs attention, then its settings.
import SwiftUI

struct GamePage: View {
    var library: Library
    @Bindable var port: Port
    @State private var advanced = false

    var body: some View {
        GeometryReader { g in
            ScrollView {
                VStack(spacing: 0) {
                    Hero(port: port, library: library, room: g.size, top: g.safeAreaInsets.top)
                    VStack(spacing: 10) {
                        Notices(port: port, library: library)
                        if !port.isMacGame {
                            Picker("Settings", selection: $advanced) {
                                Text("Settings").tag(false)
                                Text("Advanced").tag(true)
                            }
                            .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.top, 8)
                        }
                    }
                    .frame(maxWidth: 706).padding(.horizontal, 20).padding(.top, 4)
                    Group {
                        if port.isMacGame { MacGameSettings(port: port) }
                        else if advanced { AdvancedSettings(port: port) }
                        else { EverydaySettings(port: port) }
                    }
                        .formStyle(.grouped).scrollDisabled(true).fixedSize(horizontal: false, vertical: true)
                        .disabled(port.configurationLocked || port.building || port.looking || port.moving || port.editingSet)
                    if !advanced { Form { GameSpaceSection(port: port) }.formStyle(.grouped).scrollDisabled(true).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(maxWidth: .infinity)
            }
            .modifier(SoftEdge())
            .ignoresSafeArea(.container, edges: .top)
        }
        .navigationTitle(port.title)
        .modifier(PageToolbar())
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { library.selected = nil } label: { Label("Library", systemImage: "chevron.backward") }.help("Back to the library")
            }
            PageSpacer()
            ToolbarItemGroup(placement: .primaryAction) {
                Button { library.sheet = .init(kind: .log, port: port) } label: { Label("Log", systemImage: "text.alignleft") }.help("Show the build's log")
                Button { library.sheet = .init(kind: .send, port: port) } label: { Label("Send", systemImage: "square.and.arrow.up") }.help("Send to an iPhone or iPad")
            }
        }
#if SNAPSHOT
        .onAppear { advanced = Snapshot.advanced }
#endif
    }
}

/// The page shows the title itself, large. The window keeps it for the Window menu. The toolbar is on the cover's colour
/// until the settings are scrolled under it.
struct PageToolbar: ViewModifier {
    @State private var under = false
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 170 } action: { under = $1 }
                .toolbar(removing: .title)
                .toolbarBackgroundVisibility(under ? .visible : .hidden, for: .windowToolbar)
        } else { content }
    }
}
struct PageSpacer: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26, *) { ToolbarSpacer(.flexible, placement: .primaryAction) }
    }
}

struct MacGameSettings: View {
    @Bindable var port: Port
    var body: some View {
        Form {
            Section {
                NameField(port: port)
                TextField(text: $port.settings.launch, prompt: Text("None")) {
                    Text("Launch options")
                    Text("You can also change them on the device")
                }
            }
            Section("Game") {
                if let version = port.scan.programs.first?.why, !version.isEmpty { LabeledContent("Version", value: version) }
                LabeledContent("Program", value: (port.settings.exe as NSString).lastPathComponent)
                LabeledContent("Folder") {
                    HStack {
                        Text((port.settings.folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Button("Show") { port.showFiles() }
                    }
                }
                if !port.scan.preset.isEmpty {
                    Label("Uses settings that were tested with this game", systemImage: "checkmark.seal").foregroundStyle(.secondary)
                }
                ForEach(port.scan.notes, id: \.self) { Label($0, systemImage: "info.circle").foregroundStyle(.secondary) }
            }
            Section("iPhone and iPad") {
                Text("The build is one file with the game and its data. Transplant on your device signs it with your certificate. The game's own files stay as they are.").foregroundStyle(.secondary)
                if let file = port.finished("library") {
                    Button("Show Package in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.file)]) }
                }
            }
        }
    }
}

struct Hero: View {
    @Bindable var port: Port
    var library: Library, room: CGSize, top: CGFloat
    var queue = BuildQueue.shared

    var body: some View {
        let field = port.field, small = room.width < 640 || room.height < 560
        HStack(alignment: .bottom, spacing: small ? 20 : 30) {
            cover.frame(width: small ? 128 : 190)
            VStack(alignment: .leading, spacing: 0) {
                Text(port.title)
                    .font(.system(size: small ? 28 : 42, weight: .black).width(.expanded)).lineLimit(3).minimumScaleFactor(0.6)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Text(kind).foregroundStyle(field.ink.opacity(0.75)).padding(.top, 6)
                if port.building { progress(field).padding(.top, small ? 14 : 24) } else { actions(field).padding(.top, small ? 14 : 24) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(field.ink)
        .padding(.horizontal, small ? 24 : 36).padding(.bottom, HeroArt.melt + (small ? 6 : 12)).padding(.top, top + (small ? 12 : 22))
        .background {
            HeroArt(port: port, field: field)
        }
        .environment(\.colorScheme, field.scheme)
        .task(id: "\(port.place.path) \(port.building) \(port.activeSet)") { await port.foresee(); await BuildCache.shared.look() }
    }

    private var cover: some View {
        CoverView(port: port, radius: 16)
            .shadow(color: .black.opacity(0.35), radius: 18, y: 9)
            .modifier(CoverDrop(port: port, radius: 16))
            .overlay(alignment: .bottomTrailing) {
                Menu { CoverCommands(port: port) } label: { Image(systemName: "photo.badge.plus") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(CoverButton()).fixedSize().padding(8)
                    .help("Change the cover. You can also drop a picture on it").accessibilityLabel("Change Cover")
            }
            .contextMenu { CoverCommands(port: port) }
            .focusable().focusEffectDisabled(false)
            .onPasteCommand(of: [.image, .fileURL]) { _ in port.pasteCover() }
    }

    private var kind: String {
        [port.scan.engine, port.isMacGame ? (port.scan.macArch == "x86_64" ? "Mac, Intel" : "Mac") : "\(port.scan.bits)-bit", port.scan.bytes.formatted(.byteCount(style: .file))].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    private func progress(_ field: Field) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(["mac": "Building for this Mac", "library": "Building for iPhone and iPad"][port.target] ?? "Building a separate app").fontWeight(.semibold)
                Spacer()
                Text("\(Int(port.fraction * 100))%").monospacedDigit()
            }
            Bar(value: port.fraction, ink: field.ink).frame(height: 6)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(port.words).lineLimit(1)
                    if let step = port.step {
                        Bar(value: step.fraction, ink: field.ink).frame(maxWidth: 300).frame(height: 3).padding(.vertical, 2)
                            .accessibilityLabel(port.words)
                        Text(step.words).monospacedDigit().lineLimit(1)
                    }
                    if port.outside != nil { Text("Started outside this app, by a terminal or an agent") }
                }
                .font(.callout).foregroundStyle(field.ink.opacity(0.75))
                Spacer()
                HeroButton(title: "Stop", field: field) { port.stop() }
            }
        }
        .frame(maxWidth: 520)
    }

    private func actions(_ field: Field) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if port.isMacGame {
                Label("iPhone and iPad", systemImage: "ipad.and.iphone")
            } else {
                let targets = Picker("Build for", selection: $port.target) { ForEach(port.targets, id: \.self) { Text(Port.name($0)).tag($0) } }.labelsHidden()
                ViewThatFits(in: .horizontal) { targets.pickerStyle(.segmented).fixedSize(); targets.pickerStyle(.menu).fixedSize() }
                    .help("iPhone and iPad: a game for the library of the Transplant app. Separate App: an app of its own that you sign")
            }
            GlassRow {
                if !port.hasResult {
                    build("Build", main: true, field)
                } else {
                    if port.target == "mac" {
                        HeroButton(title: port.playing ? "Playing" : "Play", symbol: "play.fill", main: true, field: field) { Task { await port.open() } }.disabled(port.playing)
                    } else if port.target == "library" {
                        HeroButton(title: "Send…", symbol: "paperplane.fill", main: true, field: field) { library.sheet = .init(kind: .send, port: port) }
                    } else if let f = port.finished("iphone") {
                        HeroButton(title: "Show in Finder", symbol: "folder.fill", main: true, field: field) { NSWorkspace.shared.selectFile(f.ipa, inFileViewerRootedAtPath: "") }
                    }
                    build("Build Again", main: false, field)
                }
                if port.looking { ProgressView().controlSize(.small).accessibilityLabel("Reading the game") }
            }
            if let n = queue.place(port, port.target) {
                Label(n == 0 ? "Next in the build queue" : "In the build queue, after \(n) other\(n == 1 ? "" : "s")", systemImage: "clock").font(.callout.weight(.medium))
            } else { ForecastLine(port: port, field: field) }
        }
    }
    @ViewBuilder private func build(_ title: String, main: Bool, _ field: Field) -> some View {
        if queue.place(port, port.target) != nil { HeroButton(title: "Remove from Queue", main: main, field: field) { queue.remove(port, port.target) } }
        else { HeroButton(title: queue.waits ? "Add to Queue" : title, symbol: main ? queue.waits ? "text.badge.plus" : "hammer.fill" : nil, main: main, field: field) { port.queue() }.disabled(!port.canBuild || queue.adding) }
    }
}

struct Bar: View {
    var value: Double, ink: Color
    var body: some View {
        GeometryReader { g in
            Capsule().fill(ink.opacity(0.22))
            Capsule().fill(ink).frame(width: max(g.size.height, g.size.width * value)).animation(.easeOut, value: value)
        }
        .accessibilityElement().accessibilityLabel("Build progress").accessibilityValue("\(Int(value * 100)) percent")
    }
}

/// A button on the game's colour: the main one in the ink, the others in a tint of it.
struct Plate: ButtonStyle {
    var field: Field, main: Bool
    @Environment(\.isEnabled) private var on
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold)).frame(minWidth: main ? 90 : 0)
            .padding(.horizontal, 16).frame(height: 34)
            .foregroundStyle(main ? field.shade(field.light ? 1 : 0.8) : field.ink)
            .background(field.ink.opacity(main ? 1 : 0.18), in: Capsule())
            .contentShape(Capsule())
            .opacity(!on ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}

struct CoverButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .medium)).foregroundStyle(.white).frame(width: 30, height: 30)
            .background(.black.opacity(configuration.isPressed ? 0.75 : 0.5), in: Circle()).contentShape(Circle())
    }
}
/// Glass that lies side by side is drawn together.
struct GlassRow<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        if #available(macOS 26, *) { GlassEffectContainer(spacing: 10) { HStack(spacing: 10) { content } } }
        else { HStack(spacing: 10) { content } }
    }
}

/// A button on the game's colours: glass, and the main one in the ink.
struct HeroButton: View {
    var title: String, symbol: String? = nil, main = false, field: Field, action: () -> Void
    @Environment(\.isEnabled) private var on
    @Environment(\.controlActiveState) private var window          // behind other windows the main button loses its colour, so its words take the ink
    var body: some View {
        if #available(macOS 26, *) {
            if main { Button(action: action) { words.foregroundStyle(window == .inactive ? field.ink : field.shade(field.light ? 1 : 0.8)).opacity(on ? 1 : 0.6) }.buttonStyle(.glassProminent).tint(field.ink).controlSize(.extraLarge) }
            else { Button(action: action) { words }.buttonStyle(.glass).controlSize(.extraLarge) }
        } else { Button(title, action: action).buttonStyle(Plate(field: field, main: main)) }
    }
    private var words: some View {
        HStack(spacing: 7) { if let symbol { Image(systemName: symbol).imageScale(.small) }; Text(title) }
            .font(.system(size: 14, weight: .semibold)).padding(.horizontal, main ? 10 : 4)
    }
}

/// The cover, large and out of focus, behind everything at the top of the page. It goes over into the page at its lower end.
/// Its own colour lies over it, more of it where the words are, so that they are as easy to read as on the plain colour.
struct HeroArt: View {
    static let melt: CGFloat = 84           // the part that fades. Nothing in the ink stands on it
    /// A drawn cover as a picture: the parts of a drawing, blurred one by one, show their edges.
    private static var drawn = [String: CGImage]()
    private static func picture(of port: Port) -> CGImage {
        if let cover = port.cover { return cover.image }
        if let made = drawn[port.title] { return made }
        let made = ImageRenderer(content: DrawnCover(title: port.title).frame(width: 120, height: 180)).cgImage
        if let made { drawn[port.title] = made }
        return made ?? CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }
    var port: Port, field: Field
    @Environment(\.accessibilityReduceTransparency) private var plain
    var body: some View {
        field.color
            .overlay {
                if !plain {
                    GeometryReader { g in
                        Image(decorative: Self.picture(of: port), scale: 1).resizable().interpolation(.high).scaledToFill().frame(width: g.size.width).frame(height: g.size.height, alignment: .center)
                            .blur(radius: 46, opaque: true).clipped()
                    }
                    .overlay { LinearGradient(colors: [field.color.opacity(0.86), field.color.opacity(0.74), field.color.opacity(0.34)], startPoint: .leading, endPoint: .trailing) }
                    .overlay { LinearGradient(colors: [field.color.opacity(0), field.color.opacity(0.4)], startPoint: .center, endPoint: .bottom) }
                }
            }
            .modifier(UnderSidebar())
            .mask(alignment: .bottom) {
                VStack(spacing: 0) {
                    Rectangle().padding(.horizontal, -400)
                    LinearGradient(stops: (0...8).map { let t = Double($0) / 8; return .init(color: .black.opacity(1 - t * t * (3 - 2 * t)), location: t) }, startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.melt).padding(.horizontal, -400)
                }
            }
            .background(alignment: .top) { field.color.frame(height: 600).offset(y: -600) }     // pulling the page down shows more of it
            .accessibilityHidden(true)
    }
}
struct UnderSidebar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) { content.backgroundExtensionEffect() } else { content }
    }
}

/// What went wrong, what is missing, and how the last build and the last run ended.
struct Notices: View {
    var port: Port, library: Library
    var body: some View {
        PlaceNotices(port: port)
        FirstBuild(port: port)
        if port.configuring { ProgressView("Updating configuration…").controlSize(.small) }
        if !port.readOnly.isEmpty { Notice(symbol: "lock.fill", color: .orange, title: "Read-only configuration", text: port.readOnly) }
        if !port.buildProblem.isEmpty { Notice(symbol: "xmark.octagon.fill", color: .red, title: "This game cannot be built", text: port.buildProblem) }
        if !port.problem.isEmpty { Notice(symbol: "exclamationmark.triangle.fill", color: .orange, title: "Something needs a change", text: port.problem) { Button("OK") { port.problem = "" } } }
        if case .failed(let why) = port.phase, why != port.problem {
            Notice(symbol: "exclamationmark.triangle.fill", color: .red, title: "The build did not finish", text: why) {
                Button("Show Log") { library.sheet = .init(kind: .log, port: port) }
            }
        }
        if !port.missing.isEmpty, !port.building {
            Notice(symbol: "exclamationmark.triangle.fill", color: .orange,
                   title: "\(port.missing.map(\.name).formatted()) \(port.missing.count == 1 ? "is" : "are") missing", text: "The game may not start without \(port.missing.count == 1 ? "it" : "them"). Advanced shows what asks for \(port.missing.count == 1 ? "it" : "them").") {
                if port.missing.contains(where: { !$0.product.isEmpty }) { Button("Add File…") { Task { await port.addMissing() } } }
            }
        }
        LibraryNotices(port: port)
        CacheNotice(port: port)
        if let e = port.ending { EndingView(port: port, ending: e) }
        if port.closed, !port.building {
            Notice(symbol: "moon.zzz.fill", color: .secondary, title: "The game closed", text: "If that was not you, Transplant can look for the reason.") {
                Button("Find Out Why") { Task { await port.findOut() } }.disabled(port.asking)
                    .help("Reads the log of the last time the game ran here. macOS may ask whether Transplant can read it")
            }
        }
        if case .done(let f) = port.phase { Done(port: port, f: f) }
        SavesNotice(port: port, library: library)
        SendingNotice(port: port, library: library)
    }
}

/// What to do next, on the page of a game that was never built.
struct FirstBuild: View {
    var port: Port
    var body: some View {
        if port.made.isEmpty, port.macApp == nil, !port.building, port.canBuild, !BuildQueue.shared.waiting.contains(where: { $0.port === port }), case .idle = port.phase {
            Notice(symbol: "sparkles", color: .accentColor, title: "Ready to build",
                   text: "Transplant picked these settings for you, so you can press Build now. The first build is the longest: \(port.scan.bytes < 1_000_000_000 ? "for a game of this size, usually minutes" : port.scan.bytes < 15_000_000_000 ? "for a game of this size, expect up to an hour or more" : "a game this large can take several hours"). You can use your Mac meanwhile.")
        }
    }
}

struct Notice<Actions: View>: View {
    var symbol: String, color: Color, title: String, text: String
    @ViewBuilder var actions: Actions
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(color).font(.title3).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                if !title.isEmpty { Text(title).fontWeight(.semibold) }
                Text(text).foregroundStyle(title.isEmpty ? .primary : .secondary).fixedSize(horizontal: false, vertical: true)
            }
            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .card()
        .accessibilityElement(children: .contain)
    }
}
extension Notice where Actions == EmptyView {
    init(symbol: String, color: Color, title: String, text: String) { self.init(symbol: symbol, color: color, title: title, text: text) { EmptyView() } }
}

struct Done: View {
    var port: Port, f: Finished
    var body: some View {
        Notice(symbol: "checkmark.circle.fill", color: .green, title: title,
               text: details.joined(separator: "\n")) {
            if f.target == "library" { Button("Show in Finder") { NSWorkspace.shared.selectFile(f.file, inFileViewerRootedAtPath: "") } }
            else if !f.zip.isEmpty { Button("Show Game Zip") { NSWorkspace.shared.selectFile(f.zip, inFileViewerRootedAtPath: "") } }
        }
    }
    private var title: String {
        let name = (f.file as NSString).lastPathComponent
        return ["mac": "\(port.title) is ready to play on this Mac", "library": "\(name) is ready to send"][f.target] ?? "\(name) is ready to sign and install"
    }
    private var details: [String] {
        var out = [String]()
        if let n = f.packageBytes, f.target == "library" { out.append("\(n.formatted(.byteCount(style: .file))). Transplant on your iPhone or iPad signs it when it arrives") }
        if let variant = f.variant, !port.plain(variant) { out.append("With the added files of “\(port.setTitle(variant))”") }
        if !f.steam.isEmpty, !f.steam.hasPrefix("No Steam") { out.append("Steam: \(f.steam)") }
        if f.zipBytes > 0 { out.append("Game zip: \(f.zipBytes.formatted(.byteCount(style: .file))), from \(port.scan.bytes.formatted(.byteCount(style: .file))) of files") }
        if f.gameFiles == "none" { out.append(f.target == "library" ? "It still needs a zip of the game’s files" : "The first time you open it, it takes the game’s files from an earlier zip or from the folder") }
        if !f.added.isEmpty { out.append("Microsoft files in the app: \(f.added.formatted())") }
        if f.gameFiles == "inside" { out.append(f.target == "library" ? "The game’s files are inside" : "The game’s files are inside the app") }
        return out
    }
}

struct EndingView: View {
    var port: Port, ending: Ending
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: ending.advice.isEmpty ? "checkmark.circle.fill" : "exclamationmark.bubble.fill")
                .foregroundStyle(ending.advice.isEmpty ? .green : .orange).font(.title3).frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(ending.title).fontWeight(.semibold)
                Text(ending.detail)
                if !ending.said.isEmpty { Text("The game said: “\(ending.said)”").lineLimit(4) }
                if !ending.advice.isEmpty { Text(ending.advice + ".") }
            }
            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Button { port.ending = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).help("Close").accessibilityLabel("Close")
        }
        .card()
    }
}

struct LogSheet: View {
    var port: Port
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss
    private var lines: [String] { let all = search.isEmpty ? port.log : port.log.filter { $0.localizedStandardContains(search) }; return all.suffix(400) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Build Log").font(.title2.bold())
                Text(port.title).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                TextField("Filter", text: $search, prompt: Text("Filter")).textFieldStyle(.roundedBorder).frame(width: 180)
            }
            if port.log.isEmpty {
                ContentUnavailableView("No Log Yet", systemImage: "text.alignleft", description: Text("It is written while the game is built.")).frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { view in
                    ScrollView {
                        Text(lines.joined(separator: "\n")).font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator) }
                    .onChange(of: port.log.count) { view.scrollTo("end") }
                    .onAppear { view.scrollTo("end") }
                }
            }
        }
        .padding(20).frame(minWidth: 560, idealWidth: 700, minHeight: 360, idealHeight: 460)
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(port.log.joined(separator: "\n"), forType: .string) }.disabled(port.log.isEmpty)
                Button("Export Settings and Logs…") { Task { await port.export() } }.disabled(port.exporting)
            }
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .onAppear { port.openLog() }
    }
}
