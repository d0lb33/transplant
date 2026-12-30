// The build cache in the app: how full it is, what the next build of a game finds in it, and the question before it goes over its
// limit. tools/pieces.py works all of it out. Nothing in the cache is deleted unless the person says so.
import AppKit
import SwiftUI

/// What the next build of a game finds (tools/pieces.py, forecast).
struct Forecast: Decodable, Equatable {
    var state: String, kept: Int, parts: Int, why: String, changed: Bool, seconds: Int?, adds: Int64

    var title: String {
        switch state {
        case "ready": "Everything is kept from the last build"
        case "some" where why == "stopped": "Goes on where the last build stopped"
        case "some": "\(kept.formatted()) of \(parts.formatted()) pieces are kept"
        case "functions": "Mostly kept, only changed code is compiled"
        case "all": "Everything is compiled again"
        default: ""
        }
    }
    var reason: String {
        switch (state, why) {
        case ("ready", _): changed ? "You changed the game or its settings since, so there may be a little more to do." : ""
        case ("functions", _): "This version of Transplant translates games a little differently."
        case ("all", "translator"): "This version of Transplant translates games differently. The build after this one is quick again."
        case ("all", "compiler"): "Xcode or the part of Transplant that all games are compiled with changed. The build after this one is quick again."
        case ("all", _): "The build cache has no pieces of this game."
        case ("some", "stopped"): "\(kept.formatted()) of \(parts.formatted()) pieces are kept."
        case ("some", _): "The rest is compiled again."
        default: ""
        }
    }
    var time: String { seconds.map { "About " + Self.words($0) } ?? "" }
    static func words(_ seconds: Int) -> String {
        let minutes = max(1, Int((Double(seconds) / 60).rounded()))
        // no build is known to the minute
        let near = minutes < 10 ? minutes : minutes < 60 ? (minutes + 2) / 5 * 5 : (minutes + 7) / 15 * 15
        return Duration.seconds(near * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide, maximumUnitCount: 2))
    }
    var symbol: String { state == "all" ? "hourglass" : state == "ready" ? "bolt.fill" : "bolt.badge.clock.fill" }
}

/// Says, by the Build button, how much of the build is there already.
struct ForecastLine: View {
    var port: Port, field: Field
    var body: some View {
        if let f = port.forecast, !f.title.isEmpty, port.canBuild {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text((port.hasResult ? "If you build again: " : "") + [f.title, f.time].filter { !$0.isEmpty }.joined(separator: "  ·  ")).fontWeight(.medium).monospacedDigit()
                    if !f.reason.isEmpty { Text(f.reason).foregroundStyle(field.ink.opacity(0.75)).fixedSize(horizontal: false, vertical: true) }
                }
            } icon: { Image(systemName: f.symbol) }
            .font(.callout).foregroundStyle(field.ink)
            .help("An estimate from the build cache and earlier builds on this Mac")
            .accessibilityElement(children: .combine)
        }
    }
}

@MainActor @Observable final class BuildCache {
    static let shared = BuildCache()
    struct Usage: Decodable, Equatable {
        struct Game: Decodable, Equatable, Identifiable { var title: String, folder: String, bytes: Int64; var id: String { folder } }
        var bytes: Int64, limit: Int64, chosen: Bool, free: Int64, games: [Game], other: Int64, unlisted: [String]
        var left: Int64 { max(0, limit - bytes) }
        var over: Bool { bytes > limit }
    }
    static let sizes = [10, 20, 40, 60, 100, 200]
    static let GB: Int64 = 1_000_000_000
    static let spare = 5 * GB         // buildcache.SPARE
    private(set) var usage: Usage?
    private(set) var deleting = false
    var problem = ""

    static func text(_ n: Int64) -> String { n.formatted(.byteCount(style: .file)) }

    func look() async {
        if Demo.on { usage = Demo.cache; return }
        if let d = try? await Tool.run(["cache"]), let u = try? JSONDecoder().decode(Usage.self, from: d) { usage = u }
    }
    /// what: "old", or the settings folder of a game.
    func delete(_ what: String) async {
        guard !deleting, !Demo.on else { return }
        guard !SharedFolder.shared.busy() else { problem = "Wait for the build that is running, then try again."; return }
        deleting = true; defer { deleting = false }
        do {
            let d = try await Tool.run(["cache", "--delete", what])
            usage = try JSONDecoder().decode(Usage.self, from: d); problem = ""
        } catch { problem = error.localizedDescription }
        await SpaceUse.shared.look(after: true)
    }

    /// What "old" is, in words. Games that an earlier version built have no list, so their pieces count as old.
    static func old(_ u: Usage) -> String {
        "\(text(u.other)) are old pieces, which no game's last build used"
            + (u.unlisted.isEmpty ? "." : ". That includes what \(u.unlisted.formatted()) left: it was last built before Transplant kept track, so everything of it would be compiled again.")
    }
    /// The smallest limit in the list that has room for this much.
    static func fitting(_ bytes: Int64) -> Int { sizes.first { Int64($0) * GB >= bytes } ?? Int((bytes + 50 * GB - 1) / GB) / 50 * 50 }

    enum Answer { case build, raise(Int), delete, cancel }
    /// Before a build that needs more room than the limit or the disk has. Nil if it fits.
    static func question(_ u: Usage, adds: Int64) -> (title: String, text: String, raise: Int?)? {
        let needs = u.bytes + adds, full = u.free < adds + spare
        guard needs > u.limit || full else { return nil }
        let holds = "The build cache holds \(text(u.bytes)) of \(text(u.limit)), and this build adds about \(text(adds)). "
        if full {
            return ("The disk is almost full", holds + "This disk has \(text(u.free)) free. Without room, finished pieces are not kept and the next build takes as long as this one. " + old(u), nil)
        }
        return ("The build cache is almost full", holds + "Nothing is deleted unless you choose it. " + old(u), fitting(needs))
    }
    /// Whether the build should go on.
    func roomFor(adds: Int64) async -> Bool {
        await look()
        guard let u = usage, let q = Self.question(u, adds: adds) else { return true }
        let ask = NSAlert()
        ask.messageText = q.title; ask.informativeText = q.text
        var answers: [Answer] = []
        if let gb = q.raise { ask.addButton(withTitle: "Raise Limit to \(gb) GB"); answers.append(.raise(gb)) }
        if u.other > 0, !SharedFolder.shared.busy() { ask.addButton(withTitle: "Delete Old Pieces"); answers.append(.delete) }
        if q.raise == nil { ask.addButton(withTitle: "Build Anyway"); answers.append(.build) }
        ask.addButton(withTitle: "Cancel"); answers.append(.cancel)
        let n = ask.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        switch answers.indices.contains(n) ? answers[n] : .cancel {
        case .build: return true
        case .raise(let gb): SharedFolder.shared.cacheGB = gb; await look(); return true
        case .delete:
            await delete("old")
            return problem.isEmpty ? await roomFor(adds: adds) : false         // it may not have been enough
        case .cancel: return false
        }
    }
}

/// After a build that needed more than was thought, or one from a terminal.
struct CacheNotice: View {
    var port: Port
    var cache = BuildCache.shared
    var body: some View {
        if !cache.problem.isEmpty { Notice(symbol: "exclamationmark.triangle.fill", color: .orange, title: "The build cache was not changed", text: cache.problem) { Button("OK") { cache.problem = "" } } }
        if let u = cache.usage, u.over, !port.building {
            let gb = BuildCache.fitting(u.bytes + 5 * BuildCache.GB)
            Notice(symbol: "archivebox.fill", color: .orange, title: "The build cache is over its limit",
                   text: "It holds \(BuildCache.text(u.bytes)) of \(BuildCache.text(u.limit)). Nothing was deleted. \(BuildCache.old(u))") {
                Button("Raise to \(gb) GB") { SharedFolder.shared.cacheGB = gb; Task { await cache.look() } }
                if u.other > 0 { DeleteOld() }
                Button("Storage") { Delegate.library.showStorage() }
            }
        }
    }
}

struct DeleteOld: View {
    var cache = BuildCache.shared
    @State private var asking = false
    var body: some View {
        Button("Delete Old…") { asking = true }.disabled(cache.deleting)
            .confirmationDialog("Delete old pieces?", isPresented: $asking) {
                Button("Delete \(BuildCache.text(cache.usage?.other ?? 0))", role: .destructive) { Task { await cache.delete("old") } }
            } message: { Text((cache.usage.map(BuildCache.old) ?? "") + " Games, builds, settings and saves stay.") }
    }
}

/// The cache on the Storage page. What each game has in it is with the game.
struct CacheSection: View {
    var folder = SharedFolder.shared, cache = BuildCache.shared
    @State private var clearing = false
    var body: some View {
        Section {
            if let u = cache.usage {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(BuildCache.text(u.bytes)) of \(BuildCache.text(u.limit))").fontWeight(.medium)
                        Spacer()
                        Text(u.over ? "Over the limit" : "\(BuildCache.text(u.left)) left").foregroundStyle(u.over ? .orange : .secondary)
                    }
                    ProgressView(value: min(1, Double(u.bytes) / Double(max(1, u.limit)))).tint(u.over ? .orange : .accentColor).accessibilityLabel("Build cache")
                }
                .monospacedDigit().padding(.vertical, 2)
                if u.other > 0 {
                    LabeledContent { HStack { if cache.deleting { ProgressView().controlSize(.small) }; Text(BuildCache.text(u.other)).monospacedDigit(); DeleteOld() } } label: {
                        Text("Old pieces")
                        Text(u.unlisted.isEmpty ? "No game's last build used them" : "Also what \(u.unlisted.formatted()) left, last built before Transplant kept track")
                    }
                }
            } else { ProgressView().controlSize(.small) }
            Picker(selection: Binding { folder.cacheGB ?? 0 } set: { folder.cacheGB = $0 == 0 ? nil : $0; Task { await cache.look() } }) {
                Text("Automatic").tag(0)
                Divider()
                ForEach(Set(BuildCache.sizes + [folder.cacheGB].compactMap { $0 }).sorted(), id: \.self) { Text("\($0) GB").tag($0) }
            } label: { Text("Limit"); Text("Transplant asks before a build would go over it") }
            LabeledContent {
                HStack { if folder.clearing { ProgressView().controlSize(.small) }; Button("Clear All…") { clearing = true }.disabled(folder.clearing || cache.deleting || cache.usage?.bytes == 0) }
            } label: { Text("Everything in the cache") }
            if !cache.problem.isEmpty { Text(cache.problem).foregroundStyle(.orange) }
        } header: { Text("Build cache") } footer: {
            Text("Finished pieces of builds, so that the next one is quick. Nothing in it is deleted unless you choose it.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await cache.look() }
        .confirmationDialog("Clear the build cache?", isPresented: $clearing) {
            Button("Clear Cache", role: .destructive) { Task { await folder.clearCache() } }
        } message: { Text("Your games, builds, settings and saves stay, and so do the tools Transplant downloaded. The next build of each game takes as long as the first one did.") }
    }
}
