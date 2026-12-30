// What Transplant keeps on this Mac: a ring of all of it, every game's own share, and where each part is (tools/storage.py).
import AppKit
import Charts
import SwiftUI

/// What takes room, in the order that every ring, bar and list has it. A colour stays with its kind.
enum SpaceKind: String, Decodable, CaseIterable, Identifiable {
    case files, zips, mac, device, cache, other
    var id: String { rawValue }
    var name: String { ["files": "Game files", "zips": "Zips", "mac": "Mac builds", "device": "iPhone and iPad builds", "cache": "Build cache"][rawValue] ?? "Everything else" }
    var about: String {
        switch self {
        case .files: "Transplant's copies of your games"
        case .zips: "The game files compressed, for devices"
        case .mac: "Apps that play on this Mac"
        case .device: "Packages and apps to send"
        case .cache: "Finished pieces that make the next build quick"
        case .other: "Prepared graphics, settings, logs and tools"
        }
    }
    /// Told apart also with a color vision deficiency, next to each other, on both grounds.
    var color: Color {
        func both(_ light: Int, _ dark: Int) -> Color {
            Color(nsColor: NSColor(name: nil) { a in
                let c = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(srgbRed: CGFloat(c >> 16) / 255, green: CGFloat(c >> 8 & 255) / 255, blue: CGFloat(c & 255) / 255, alpha: 1)
            })
        }
        switch self {
        case .files: return both(0x257de0, 0x338ced)
        case .zips: return both(0xf47230, 0xe76624)
        case .mac: return both(0x00b894, 0x00a888)
        case .device: return both(0xf2a600, 0xd28e05)
        case .cache: return both(0xee7fac, 0xe24d8b)
        case .other: return both(0x8e8e93, 0x8e8e93)
        }
    }
}

/// One thing on the disk.
struct SpacePart: Decodable, Equatable, Identifiable {
    var kind: String, path: String, bytes: Int64, count: Int
    var id: String { kind }
    var group: SpaceKind { kind == "old" ? .cache : SpaceKind(rawValue: kind) ?? .other }
    var name: String {
        switch kind {
        case "files": "Game files"
        case "zips": count == 1 ? "Zip" : "\(count) zips"
        case "mac": "Mac build"
        case "device": "iPhone and iPad build"
        case "shaders": "Prepared graphics"
        case "settings": "Settings and logs"
        case "cache": "Build cache"
        case "old": "Old pieces in the build cache"
        case "tools": "Tools Transplant downloaded"
        case "phone": "Transplant for iPhone and iPad"
        case "logs": "Logs"
        default: kind
        }
    }
    var about: String {
        switch kind {
        case "zips": count == 1 ? "The game files compressed, for devices" : "The game files compressed, one for each set of files"
        case "mac": "The app and what it was made from"
        case "device": "What you send to a device, and what it was made from"
        case "shaders": "Made once for the Mac, iPhone and iPad"
        case "cache": "Finished pieces that make the next build quick"
        default: ""
        }
    }
}

struct Space: Decodable, Equatable {
    struct Game: Decodable, Equatable { var folder: String, parts: [SpacePart]; var bytes: Int64 { parts.reduce(0) { $0 + $1.bytes } } }
    var games: [Game], shared: [SpacePart], cache: BuildCache.Usage, free: Int64, size: Int64
    var all: [SpacePart] { games.flatMap(\.parts) + shared }
    var bytes: Int64 { all.reduce(0) { $0 + $1.bytes } }
    /// As macOS counts it: with what it would make room for.
    @MainActor var room: Int64 { Demo.on ? free : Disk.free(URL(fileURLWithPath: Places.now.home)) ?? free }
    static func sums(_ parts: [SpacePart]) -> [(kind: SpaceKind, bytes: Int64)] {
        SpaceKind.allCases.map { k in (k, parts.filter { $0.group == k }.reduce(0) { $0 + $1.bytes }) }.filter { $0.bytes > 0 }
    }
    static func text(_ n: Int64) -> String { n.formatted(.byteCount(style: .file)) }
}

@MainActor @Observable final class SpaceUse {
    static let shared = SpaceUse()
    private(set) var now: Space?
    private(set) var looking = false
    private(set) var problem = ""
    @ObservationIgnored private var at = Date.distantPast
    /// Takes seconds, so it is kept for a while. after: something changed, so look again.
    func look(after changed: Bool = false) async {
        if Demo.on { now = Demo.space; return }
        guard !looking, changed || now == nil || Date.now.timeIntervalSince(at) > 60 else { return }
        looking = true; defer { looking = false }
        do { now = try JSONDecoder().decode(Space.self, from: await Tool.run(["storage"])); at = .now; problem = "" } catch { problem = error.localizedDescription }
    }
    func game(_ port: Port) -> Space.Game? { now?.games.first { $0.folder == port.place.path } }
}

// MARK: ring and bar

struct SpaceRing: View {
    var parts: [SpacePart]
    @Binding var picked: SpaceKind?
    @State private var angle: Double?
    var body: some View {
        let sums = Space.sums(parts), all = sums.reduce(0) { $0 + $1.bytes }
        Chart(sums, id: \.kind) { s in
            // a sliver would not be seen
            SectorMark(angle: .value("Size", max(Double(s.bytes), Double(all) * 0.006)), innerRadius: .ratio(0.72), outerRadius: .ratio(picked == s.kind ? 1 : 0.95), angularInset: 1)
                .cornerRadius(4).foregroundStyle(s.kind.color).opacity(picked == nil || picked == s.kind ? 1 : 0.35)
                .accessibilityLabel(s.kind.name).accessibilityValue(Space.text(s.bytes))
        }
        .chartLegend(.hidden)
        .chartOverlay { _ in
            GeometryReader { g in
                Color.clear.contentShape(Circle()).onContinuousHover { phase in
                    guard case .active(let p) = phase else { picked = nil; return }
                    let x = p.x - g.size.width / 2, y = p.y - g.size.height / 2, far = hypot(x, y) / (min(g.size.width, g.size.height) / 2)
                    guard far > 0.6, far < 1.05 else { picked = nil; return }
                    var turn = atan2(x, -y) / (2 * .pi); if turn < 0 { turn += 1 }
                    let drawn = sums.map { max(Double($0.bytes), Double(all) * 0.006) }
                    var left = turn * drawn.reduce(0, +)
                    picked = zip(sums, drawn).first { left -= $0.1; return left <= 0 }?.0.kind
                }
            }
        }
        .overlay {
            let one = sums.first { $0.kind == picked }
            VStack(spacing: 2) {
                Text(Space.text(one?.bytes ?? all)).font(.system(size: 26, weight: .bold).width(.expanded)).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
                Text(one?.kind.name ?? "in all").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(width: 136).allowsHitTesting(false).accessibilityElement(children: .combine)
        }
        .animation(.smooth(duration: 0.2), value: picked)
    }
}

/// The same parts in one line. whole: what the full width stands for, so that games can be compared.
struct SpaceBar: View {
    var parts: [SpacePart], whole: Int64, height: CGFloat = 8
    var body: some View {
        let sums = Space.sums(parts)
        GeometryReader { g in
            HStack(spacing: 2) {
                ForEach(sums, id: \.kind) { s in
                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(s.kind.color)
                        .frame(width: max(2, (g.size.width - CGFloat(sums.count) * 2) * CGFloat(s.bytes) / CGFloat(max(1, whole)))).help("\(s.kind.name): \(Space.text(s.bytes))")
                }
            }
        }
        .frame(height: height).accessibilityHidden(true)
    }
}

struct Swatch: View {
    var kind: SpaceKind
    var body: some View { RoundedRectangle(cornerRadius: 3, style: .continuous).fill(kind.color).frame(width: 11, height: 11).accessibilityHidden(true) }
}

/// One part with its size and a way to it.
struct SpaceRow: View {
    var part: SpacePart
    var game: Space.Game? = nil
    @State private var asking = false
    var body: some View {
        HStack(spacing: 10) {
            Swatch(kind: part.group)
            VStack(alignment: .leading, spacing: 1) {
                Text(part.name)
                if !part.about.isEmpty { Text(part.about).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            Text(Space.text(part.bytes)).monospacedDigit().foregroundStyle(.secondary)
            if part.kind == "old" { DeleteOld() }
            else if part.kind == "cache", game != nil { Button("Delete…") { asking = true }.disabled(BuildCache.shared.deleting) }
            else {
                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: part.path)]) }
                    .help((part.path as NSString).abbreviatingWithTildeInPath).accessibilityLabel("Show \(part.name) in Finder")
            }
        }
        .confirmationDialog("Delete this game's pieces?", isPresented: $asking) {
            Button("Delete Pieces", role: .destructive) { if let game { Task { await BuildCache.shared.delete(game.folder) } } }
        } message: { Text("The game, its builds and its saves stay. Its next build takes as long as the first one did. Pieces that another game uses stay too.") }
    }
}

// MARK: on a game's page

/// In a game's settings: what it takes, part by part, and where.
struct GameSpaceSection: View {
    var port: Port
    var use = SpaceUse.shared
    var body: some View {
        Section {
            if let g = use.game(port), !g.parts.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent { Text(Space.text(g.bytes)).fontWeight(.semibold).monospacedDigit() } label: { Text("On this Mac").fontWeight(.semibold) }
                    SpaceBar(parts: g.parts, whole: g.bytes, height: 10)
                }
                ForEach(g.parts) { SpaceRow(part: $0, game: g) }
            } else if use.looking { HStack { ProgressView().controlSize(.small); Text("Adding it up").foregroundStyle(.secondary) } }
            else { Text(use.problem.isEmpty ? "Nothing yet" : use.problem).foregroundStyle(.secondary) }
        } header: {
            HStack { Text("Storage"); Spacer(); Button("All Games") { Delegate.library.showStorage() }.buttonStyle(.link).font(.callout) }
        }
        .task { await use.look() }
    }
}

// MARK: the page

struct StoragePage: View {
    var library: Library
    var use = SpaceUse.shared
    @State private var picked: SpaceKind?
    @State private var open: Set<String> = []

    var body: some View {
        Group {
            if let s = use.now { page(s) }
            else if !use.problem.isEmpty { ContentUnavailableView("Storage Could Not Be Read", systemImage: "internaldrive", description: Text(use.problem)) }
            else { VStack(spacing: 12) { ProgressView(); Text("Adding up what your games take").foregroundStyle(.secondary) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .navigationTitle("Storage")
        .navigationSubtitle(use.now.map { "\(Space.text($0.room)) free" } ?? "")
        .toolbar { ToolbarItem(placement: .primaryAction) { Button { Task { await use.look(after: true) } } label: { Label("Look Again", systemImage: "arrow.clockwise") }.disabled(use.looking).help("Add it up again") } }
        .task { await use.look() }
#if SNAPSHOT
        .onAppear { if Snapshot.unfolded, let g = use.now?.games.first { open = [g.folder] } }
#endif
    }

    private func page(_ s: Space) -> some View {
        let games = s.games.compactMap { g in library.ports.first { $0.place.path == g.folder }.map { (port: $0, space: g) } }.sorted { $0.space.bytes > $1.space.bytes }
        let largest = games.first?.space.bytes ?? 1
        return Form {
            Section {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 36) { ring(s); legend(s).frame(minWidth: 300) }
                    VStack(spacing: 20) { ring(s); legend(s) }
                }
                .padding(.vertical, 12)
                DiskLine(space: s)
            }
            if !games.isEmpty {
                Section {
                    ForEach(games, id: \.space.folder) { g in
                        DisclosureGroup(isExpanded: Binding { open.contains(g.space.folder) } set: { if $0 { open.insert(g.space.folder) } else { open.remove(g.space.folder) } }) {
                            ForEach(g.space.parts) { SpaceRow(part: $0, game: g.space) }
                            HStack {
                                Button("Open Game") { library.selected = g.port }
                                Spacer()
                                if !g.port.isMacGame, !g.port.zipOnly { Button("Keep Only the Zip…") { g.port.chooseKeepZip() }.disabled(!g.port.canKeepZip).help("Moves the unzipped game folder to the Trash, after comparing every file with the zip") }
                                Button("Move Game Files…") { g.port.chooseMove() }.disabled(!g.port.canMove).help("To another folder or drive")
                            }
                        } label: {
                            HStack(spacing: 12) {
                                CoverView(port: g.port, radius: 4).frame(width: 28, height: 42).padding(.leading, 6).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack { Text(g.port.title).fontWeight(.medium).lineLimit(1); Spacer(); Text(Space.text(g.space.bytes)).monospacedDigit().foregroundStyle(.secondary) }
                                    SpaceBar(parts: g.space.parts, whole: largest)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { withAnimation { if open.remove(g.space.folder) == nil { open.insert(g.space.folder) } } }
                        }
                    }
                } header: { Text("Games") } footer: { Text("Saves are not counted. macOS keeps them with each game, and nothing here deletes them.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
            }
            CacheSection()
            let rest = s.shared.filter { $0.kind != "old" }
            if !rest.isEmpty { Section("Shared by all games") { ForEach(rest) { SpaceRow(part: $0) } } }
            Section("Transplant folder") { FolderCard(plain: true) }
        }
        .formStyle(.grouped)
    }

    private func ring(_ s: Space) -> some View { SpaceRing(parts: s.all, picked: $picked).frame(width: 210, height: 210) }

    private func legend(_ s: Space) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Space.sums(s.all), id: \.kind) { row in
                HStack(spacing: 10) {
                    Swatch(kind: row.kind)
                    VStack(alignment: .leading, spacing: 0) { Text(row.kind.name).fontWeight(.medium); Text(row.kind.about).font(.callout).foregroundStyle(.secondary) }
                    Spacer(minLength: 12)
                    Text(Space.text(row.bytes)).monospacedDigit()
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(picked == row.kind ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle()).onHover { picked = $0 ? row.kind : nil }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// How much of the whole disk that is.
struct DiskLine: View {
    var space: Space
    var body: some View {
        let room = space.room, used = space.size - room, other = max(0, used - space.bytes)
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    let w = g.size.width - 4, all = CGFloat(max(1, space.size))
                    RoundedRectangle(cornerRadius: 2).fill(.tint).frame(width: max(2, w * CGFloat(space.bytes) / all))
                    RoundedRectangle(cornerRadius: 2).fill(.secondary.opacity(0.45)).frame(width: max(0, w * CGFloat(other) / all))
                    RoundedRectangle(cornerRadius: 2).fill(.quaternary)
                }
            }
            .frame(height: 8).accessibilityHidden(true)
            Text("Transplant \(Space.text(space.bytes))  ·  Everything else on this disk \(Space.text(other))  ·  \(Space.text(room)) free")
                .font(.callout).foregroundStyle(room < 20_000_000_000 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
