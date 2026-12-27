// The libraries of a 64-bit game (tools/libraries64.py): the games of a collection to include, a notice when something that is
// needed stays out, and the whole list under Advanced. A game with nothing beyond its program's own libraries shows none of this.
import SwiftUI

struct Libraries: Codable {
    struct File: Codable, Hashable, Identifiable {
        var path: String, name: String, bytes: Int64    // bytes: about what it adds to an app
        var on: Bool, fixed: Bool, auto: Bool           // suggested, not for the person to choose, and in every build anyway
        var reason: String, why: String, askedBy: [String]
        var parts: [String]                             // the only games of a collection that need it. Empty: all do
        var product: String, source: String             // for one of Microsoft's that the game lacks
        var id: String { path.lowercased() }
        enum CodingKeys: String, CodingKey { case path, name, bytes, on, fixed, auto, reason, why, askedBy = "asked_by", parts, product, source }
    }
    struct Part: Codable, Hashable, Identifiable {
        var path: String, title: String, bytes: Int64
        var id: String { path.lowercased() }
    }
    var programBytes: Int64, files: [File], parts: [Part], absentParts: [String]
    enum CodingKeys: String, CodingKey { case programBytes = "program_bytes", files, parts, absentParts = "absent_parts" }
}

extension Port {
    /// The person's own choice about a library, by its path in the game.
    private func chosen(_ id: String) -> Bool? { settings.libraries?.first { $0.key.lowercased() == id }?.value }
    func isOn(_ p: Libraries.Part) -> Bool { chosen(p.id) ?? true }
    /// As tools/libraries64.py (included) says it.
    func isIncluded(_ f: Libraries.File) -> Bool {
        if settings.libraries == nil { return f.auto }
        return (f.fixed ? f.on : chosen(f.id) ?? f.on) && partsOn(f)
    }
    func partsOn(_ f: Libraries.File) -> Bool { f.parts.isEmpty || (scan.libraries?.parts ?? []).contains { f.parts.contains($0.path) && isOn($0) } }
    var includedLibraries: [Libraries.File] { (scan.libraries?.files ?? []).filter(isIncluded) }
    var otherLibraries: [Libraries.File] { (scan.libraries?.files ?? []).filter { !isIncluded($0) } }

    /// Only what differs from the suggestion is kept.
    func setLibrary(_ id: String, _ path: String, _ on: Bool, suggested: Bool) {
        guard var all = settings.libraries else { return }
        for key in all.keys where key.lowercased() == id { all[key] = nil }
        if on != suggested { all[path] = on }
        settings.libraries = all
    }
    func set(_ f: Libraries.File, _ on: Bool) { setLibrary(f.id, f.path, on, suggested: f.on) }

    /// Needed and found, but this game was set up before Transplant looked for them, so its builds go without.
    var behind: [Libraries.File] { settings.libraries == nil ? (scan.libraries?.files ?? []).filter { $0.on && !$0.auto } : [] }
    /// A game that was built and does not need them to start is left in peace.
    var behindMatters: Bool { behind.contains(where: \.fixed) || !behind.isEmpty && !hasResult }
    func includeBehind() { settings.libraries = [:] }

    /// Switched off by the person, while something that is on asks for it.
    var wantedOff: [Libraries.File] {
        let on = Set(includedLibraries.map(\.name) + [(settings.exe as NSString).lastPathComponent])
        let games = Set((scan.libraries?.parts ?? []).map(\.path))      // a game that is left out is a choice, not a mistake
        return otherLibraries.filter { f in f.on && !f.fixed && chosen(f.id) == false && partsOn(f) && !games.contains(f.path) && !on.isDisjoint(with: f.askedBy) }
    }
    var noPartOn: Bool { let parts = scan.libraries?.parts ?? []; return !parts.isEmpty && !parts.contains(where: isOn) }
    var librariesBytes: Int64 { (scan.libraries?.programBytes ?? 0) + includedLibraries.reduce(0) { $0 + $1.bytes } }
    var hasLibraryChoices: Bool { (scan.libraries?.files ?? []).contains { $0.on ? !$0.auto : $0.reason != "steam" } }
}

struct LibraryNotices: View {
    var port: Port
    var body: some View {
        if port.behindMatters, !port.building {
            let n = port.behind.count
            Notice(symbol: "exclamationmark.triangle.fill", color: .orange, title: "This game needs \(n) more \(n == 1 ? "library" : "libraries")",
                   text: "\(n == 1 ? "It was" : "They were") found since you set it up. Without \(n == 1 ? "it" : "them"), the game may not start or may close later. The next build is larger and takes longer.") {
                Button(n == 1 ? "Include It" : "Include Them") { port.includeBehind() }.disabled(port.configurationLocked)
            }
        }
        if !port.wantedOff.isEmpty, !port.building {
            let off = port.wantedOff, one = off.count == 1
            Notice(symbol: "exclamationmark.triangle.fill", color: .orange,
                   title: "\(off.prefix(2).map(\.name).formatted())\(off.count > 2 ? " and \(off.count - 2) more" : "") \(one ? "is" : "are") switched off",
                   text: one ? "\(off[0].why). Without it, the game may not start or may close later." : "Other files of the game ask for them. Without them, the game may not start or may close later.") {
                Button(one ? "Include It" : "Include Them") { for f in off { port.set(f, true) } }.disabled(port.configurationLocked)
            }
        }
    }
}

/// Which games of a collection go in the app. Not there for any other game.
struct PartsSection: View {
    var port: Port
    var body: some View {
        if let all = port.scan.libraries, !all.parts.isEmpty, port.settings.libraries != nil {
            Section {
                ForEach(all.parts) { p in
                    Toggle(isOn: Binding { port.isOn(p) } set: { port.setLibrary(p.id, p.path, $0, suggested: true) }) {
                        Text(p.title)
                        Text("Adds about \(p.bytes.formatted(.byteCount(style: .file))) to the app, besides the game's files")
                    }
                }
                if port.noPartOn { Label("The menu may open, but there is no game to play.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            } header: { Text("Games to Include") } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("A game that is off cannot be opened in the app. Its files stay in your folder.")
                    if !all.absentParts.isEmpty { Text("Not in this folder: \(all.absentParts.formatted()). After you install more, choose Look Again under Advanced.") }
                }
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Every library that was found, under Advanced.
struct LibrariesSection: View {
    var port: Port
    var body: some View {
        if port.hasLibraryChoices {
            Section {
                if !port.behind.isEmpty {
                    LabeledContent { Button("Include Them") { port.includeBehind() } } label: {
                        Text("\(port.behind.count) needed libraries are left out")
                        Text("This game was set up before Transplant looked for them")
                    }
                }
                LibraryList(port: port, title: "Included", detail: "Translated or added when you build", files: port.includedLibraries)
                LibraryList(port: port, title: "Left out", detail: "Not in the app, with the reason for each", files: port.otherLibraries)
            } header: {
                Text("Libraries")
                if port.customized { Text("“\(port.setTitle(port.activeSet))” can add to these or leave some out").font(.callout).foregroundStyle(.secondary) }
            } footer: {
                HStack(alignment: .firstTextBaseline) {
                    Text("The program and these libraries take about \(port.librariesBytes.formatted(.byteCount(style: .file))) in the app. This is an estimate, without the game's other files.").foregroundStyle(.secondary)
                    Spacer()
                    if port.looking { ProgressView().controlSize(.small) }
                    Button("Look Again") { Task { await port.look() } }.help("Read the game's folder again")
                }
            }
        }
    }
}

private struct LibraryList: View {
    var port: Port, title: String, detail: String, files: [Libraries.File]
#if SNAPSHOT
    @State private var open = Snapshot.unfolded
#else
    @State private var open = false
#endif
    var body: some View {
        if !files.isEmpty {
            DisclosureGroup(isExpanded: $open) {
                ForEach(files) { f in
                    let on = port.isIncluded(f)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Group {
                            if f.fixed || port.settings.libraries == nil {
                                Image(systemName: on ? "checkmark" : "minus").foregroundStyle(.secondary).accessibilityLabel(on ? "Always included" : "Always left out")
                            } else {
                                Toggle(f.name, isOn: Binding { port.isIncluded(f) } set: { port.set(f, $0) }).labelsHidden().toggleStyle(.checkbox).disabled(!port.partsOn(f))
                            }
                        }
                        .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.name).help(f.path)
                            Text(note(f)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2)
                }
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading) {
                        Text(title)
                        Text(detail).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(files.count)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
    }
    private func note(_ f: Libraries.File) -> String {
        if !port.partsOn(f) {
            let games = (port.scan.libraries?.parts ?? []).filter { f.parts.contains($0.path) }.map(\.title)
            return "Only for \(games.formatted()), which \(games.count == 1 ? "is" : "are") off"
        }
        if !f.product.isEmpty { return "\(f.product), " + (f.source == "DAISY" ? "comes with DAISY" : "taken from \(f.source)") + ". \(f.why)" }
        return !port.isIncluded(f) && f.on ? "Switched off. \(f.why)" : f.why
    }
}
