// The build queue: games are built one after another, because each build uses the whole Mac. All that has to be asked is asked when
// a game is added, so that a night's worth of builds needs nobody. A build that fails does not hold up the next one.
import AppKit
import SwiftUI

@MainActor @Observable final class BuildQueue {
    static let shared = BuildQueue()
    struct Job: Identifiable { let id = UUID(); var port: Port, target: String }
    struct Ended: Identifiable {
        enum How { case finished, failed, stopped }
        let id = UUID(), at = Date.now
        var port: Port, target: String, how: How, words: String, seconds: Int
    }
    private(set) var waiting = [Job]()
    private(set) var now: Job?
    private(set) var ended = [Ended]()          // newest first, until the app closes
    private(set) var adding = false             // looks what the new ones need
    private(set) var held = false               // this Mac lacks something, so nothing starts
    @ObservationIgnored private var running = false
    @ObservationIgnored private var awake: NSObjectProtocol?

    private var ports: [Port] { Delegate.library.ports }
    var busy: Bool { now != nil || !waiting.isEmpty }
    /// Whether a new build has to wait. A build that a terminal or an agent started counts too.
    var waits: Bool { busy || ports.contains(where: \.building) }
    var count: Int { waiting.count + ports.filter(\.building).count }
    func holds(_ port: Port, _ target: String) -> Bool { waiting.contains { $0.port === port && $0.target == target } || now.map { $0.port === port && $0.target == target } == true }
    func place(_ port: Port, _ target: String) -> Int? { waiting.firstIndex { $0.port === port && $0.target == target } }
    func takes(_ port: Port, _ target: String) -> Bool {
        port.cannotBuild == nil && !port.configuring && !port.editingSet && !port.looking && !port.moving && !holds(port, target) && !(port.building && port.target == target)
    }

    /// Takes these builds, and starts the first if nothing else is built.
    func add(_ wanted: [(port: Port, target: String)]) async {
        guard !adding else { return }
        adding = true; defer { adding = false }
        guard await ThisMac.shared.ready() else { return }
        if !Demo.on {
            var asked = [Port]()
            for w in wanted where !w.port.isMacGame && !asked.contains(w.port) { asked.append(w.port); await w.port.foresee() }
            guard await BuildCache.shared.roomFor(adds: room(for: wanted + waiting.map { ($0.port, $0.target) })) else { return }
        }
        for w in wanted where takes(w.port, w.target) { waiting.append(Job(port: w.port, target: w.target)) }
        go()
    }
    /// What the cache gains. A game's builds share their pieces, so the largest counts, and of the one that is being built what is left.
    private func room(for wanted: [(port: Port, target: String)]) -> Int64 {
        var most = [ObjectIdentifier: Int64]()
        for w in wanted { most[ObjectIdentifier(w.port), default: 0] = max(most[ObjectIdentifier(w.port)] ?? 0, w.port.forecasts[w.target]?.adds ?? 0) }
        for p in ports where p.building { most[ObjectIdentifier(p), default: 0] = Int64(Double(p.forecast?.adds ?? 0) * (1 - p.fraction)) }
        return most.values.reduce(0, +)
    }
    func remove(_ job: Job) { waiting.removeAll { $0.id == job.id } }
    func remove(_ port: Port, _ target: String? = nil) { waiting.removeAll { $0.port === port && (target == nil || $0.target == target) } }
    func clear() { waiting = [] }
    func forgetEnded() { ended = [] }
    /// by: -1 one earlier, 1 one later, nil to the front
    func move(_ job: Job, by: Int?) {
        guard let i = waiting.firstIndex(where: { $0.id == job.id }) else { return }
        let to = by.map { min(max(0, i + $0), waiting.count - 1) } ?? 0
        waiting.insert(waiting.remove(at: i), at: to)
    }
    func go() {
        held = false
        guard !running, !waiting.isEmpty else { return }
        running = true
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Building games")
        Task {
            await run()
            if let awake { ProcessInfo.processInfo.endActivity(awake) }
            awake = nil; running = false
        }
    }

    private func run() async {
        while let next = waiting.first {
            let p = next.port
            if ports.contains(where: \.building) || p.moving || p.looking || p.editingSet || p.configuring || SharedFolder.shared.moving {
                try? await Task.sleep(for: .milliseconds(Demo.on ? 20 : 500)); continue
            }
            waiting.removeFirst(); now = next
            let began = Date.now
            func end(_ how: Ended.How, _ words: String) {
                ended.insert(Ended(port: p, target: next.target, how: how, words: words, seconds: Int(Date.now.timeIntervalSince(began))), at: 0)
                if ended.count > 50 { ended.removeLast() }
            }
            if let why = p.cannotBuild { end(.failed, why) }
            else {
                p.target = next.target
                if await p.build(asked: true) {
                    switch p.phase {
                    case .done: end(.finished, "")
                    case .failed(let why): end(.failed, why)
                    default: end(.stopped, "")
                    }
                } else if !ThisMac.shared.missing.isEmpty { waiting.insert(next, at: 0); now = nil; held = true; return }
                else { end(.failed, "The build could not start.") }
            }
            now = nil
        }
    }

    /// For pictures (Demo.swift).
    func show(waiting: [Job], ended: [Ended]) { self.waiting = waiting; self.ended = ended }
}

extension Port {
    /// Why no build can start, now or when its turn comes.
    var cannotBuild: String? {
        if !readOnly.isEmpty { return readOnly }
        if let away { return "The game's files are on \(away), which is not connected." }
        return buildProblem.isEmpty ? nil : buildProblem
    }
    /// What the Build buttons do: at once, or after the builds that are there already.
    func queue(_ target: String? = nil) { let t = target ?? self.target; Task { await BuildQueue.shared.add([(self, t)]) } }
    static func symbol(_ target: String) -> String { ["mac": "desktopcomputer", "library": "ipad.and.iphone"][target] ?? "app.badge" }
}

// MARK: the page

struct BuildsPage: View {
    var library: Library
    var queue = BuildQueue.shared
    var body: some View {
        let building = library.ports.filter(\.building)
        Group {
            if building.isEmpty, queue.waiting.isEmpty, queue.ended.isEmpty {
                ContentUnavailableView {
                    Label("Nothing to Build", systemImage: "hammer")
                } description: { Text("Add as many games as you like. They are built one after another, also overnight.") } actions: {
                    Button("Add Builds…") { library.addingBuilds = true }.modifier(MainButton()).disabled(library.ports.isEmpty)
                }
            } else {
                Form {
                    if queue.held {
                        Section {
                            LabeledContent { Button("Continue") { queue.go() } } label: {
                                Label("The queue is waiting", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                Text("This Mac needs something before the next game can be built.")
                            }
                        }
                    }
                    if !building.isEmpty { Section("Building") { ForEach(building) { BuildingRow(library: library, port: $0) } } }
                    if !queue.waiting.isEmpty {
                        Section {
                            ForEach(Array(queue.waiting.enumerated()), id: \.element.id) { i, job in WaitingRow(library: library, job: job, number: i + 1, last: i == queue.waiting.count - 1) }
                        } header: { HStack { Text("Up next"); Spacer(); Button("Remove All") { queue.clear() }.buttonStyle(.link).font(.callout) } } footer: {
                            Text("A game is built with the settings it has when its turn comes. Your Mac stays awake until the queue is done. Keep Transplant open, and a MacBook open and on its charger.")
                                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if !queue.ended.isEmpty {
                        Section { ForEach(queue.ended) { EndedRow(library: library, ended: $0) } } header: {
                            HStack { Text("Done"); Spacer(); Button("Clear List") { queue.forgetEnded() }.buttonStyle(.link).font(.callout) }
                        }
                    }
                }
                .formStyle(.grouped)
            }
        }
        .navigationTitle("Builds")
        .navigationSubtitle(queue.waiting.isEmpty ? "" : "\(queue.waiting.count) waiting")
        .toolbar { ToolbarItem(placement: .primaryAction) { Button { library.addingBuilds = true } label: { Label("Add Builds", systemImage: "plus") }.help("Choose games to build").disabled(library.ports.isEmpty) } }
    }
}

private struct BuildName: View {
    var library: Library, port: Port, target: String, more = ""
    var body: some View {
        HStack(spacing: 12) {
            Button { library.selected = port } label: { CoverView(port: port, radius: 4).frame(width: 28, height: 42) }.buttonStyle(.plain).help("Show \(port.title)").accessibilityLabel("Show \(port.title)")
            VStack(alignment: .leading, spacing: 2) {
                Text(port.title).fontWeight(.medium).lineLimit(1)
                Label([Port.name(target), more].filter { !$0.isEmpty }.joined(separator: "  ·  "), systemImage: Port.symbol(target)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

private struct BuildingRow: View {
    var library: Library, port: Port
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                BuildName(library: library, port: port, target: port.target, more: port.outside == nil ? "" : "Started outside this app")
                Spacer(minLength: 8)
                Text("\(Int(port.fraction * 100))%").monospacedDigit().foregroundStyle(.secondary)
                Button("Stop") { port.stop() }.help("Finished parts are kept. The next build in the queue starts")
            }
            ProgressView(value: port.fraction).accessibilityLabel("Build progress")
            Text([port.words, port.step?.words ?? ""].filter { !$0.isEmpty }.joined(separator: "  ·  ")).font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

private struct WaitingRow: View {
    var library: Library, job: BuildQueue.Job, number: Int, last: Bool
    var queue = BuildQueue.shared
    var body: some View {
        HStack(spacing: 10) {
            Text("\(number)").monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 16)
            BuildName(library: library, port: job.port, target: job.target, more: job.port.forecasts[job.target]?.time ?? "")
            Spacer(minLength: 8)
            Button { queue.move(job, by: -1) } label: { Image(systemName: "chevron.up") }.disabled(number == 1).help("Build it earlier").accessibilityLabel("Earlier")
            Button { queue.move(job, by: 1) } label: { Image(systemName: "chevron.down") }.disabled(last).help("Build it later").accessibilityLabel("Later")
            Button("Remove") { queue.remove(job) }
        }
        .contextMenu {
            Button("Build Next") { queue.move(job, by: nil) }.disabled(number == 1)
            Button("Remove from Queue") { queue.remove(job) }
        }
    }
}

private struct EndedRow: View {
    var library: Library, ended: BuildQueue.Ended
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: ended.how == .finished ? "checkmark.circle.fill" : ended.how == .failed ? "exclamationmark.triangle.fill" : "stop.circle")
                .foregroundStyle(ended.how == .finished ? .green : ended.how == .failed ? .orange : .secondary).frame(width: 18)
                .accessibilityLabel(ended.how == .finished ? "Finished" : ended.how == .failed ? "Not finished" : "Stopped")
            VStack(alignment: .leading, spacing: 4) {
                BuildName(library: library, port: ended.port, target: ended.target, more: (ended.how == .stopped ? "Stopped " : "") + ended.at.formatted(date: .omitted, time: .shortened) + (ended.how == .finished ? ", took " + Forecast.words(ended.seconds) : ""))
                if !ended.words.isEmpty { Text(ended.words).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            }
            Spacer(minLength: 8)
            if ended.how == .failed { Button("Show Log") { library.sheet = .init(kind: .log, port: ended.port) } }
            Button("Show Game") { library.selected = ended.port }
        }
    }
}

// MARK: many at once

struct AddBuildsSheet: View {
    var library: Library
    var queue = BuildQueue.shared
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<Pick> = []
    private struct Pick: Hashable { var port: Port, target: String }
    private static let targets = ["mac", "library"]

    /// In the order of the list, and a game's Mac build first.
    private var chosen: [Pick] { library.ports.flatMap { p in Self.targets.map { Pick(port: p, target: $0) } }.filter { picked.contains($0) && queue.takes($0.port, $0.target) } }
    private var total: String {
        let times = chosen.map { $0.port.forecasts[$0.target]?.seconds }, known = times.compactMap { $0 }, open = times.count - known.count
        let sum = known.isEmpty ? "" : "Up to about \(Forecast.words(known.reduce(0, +)))"
        return chosen.isEmpty ? "" : open == 0 ? sum : (sum.isEmpty ? "" : sum + ", and ") + (open == 1 ? "one build" : "\(open) builds") + " that can take hours: nothing on this Mac says how long yet"
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ForEach(library.ports) { port in
                        HStack(spacing: 12) {
                            CoverView(port: port, radius: 4).frame(width: 28, height: 42).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(port.title).fontWeight(.medium).lineLimit(1)
                                Text(note(port)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 8)
                            ForEach(Self.targets, id: \.self) { t in
                                Toggle(isOn: Binding { picked.contains(.init(port: port, target: t)) && queue.takes(port, t) } set: { if $0 { picked.insert(.init(port: port, target: t)) } else { picked.remove(.init(port: port, target: t)) } }) { EmptyView() }
                                    .toggleStyle(.checkbox).labelsHidden().accessibilityLabel("\(port.title) for \(Port.name(t))").frame(width: 104)
                                    .disabled(!queue.takes(port, t)).opacity(port.targets.contains(t) ? 1 : 0)
                            }
                        }
                    }
                } header: {
                    HStack(spacing: 12) { Text("Games"); Spacer(minLength: 8); ForEach(Self.targets, id: \.self) { Text(Port.name($0)).font(.callout).foregroundStyle(.secondary).frame(width: 104) } }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack(spacing: 12) {
                Text(total).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(chosen.count > 1 ? "Add \(chosen.count) Builds" : "Add Build") {
                    let all = chosen.map { ($0.port, $0.target) }
                    dismiss(); library.showBuilds()
                    Task { await queue.add(all) }
                }
                .keyboardShortcut(.defaultAction).disabled(chosen.isEmpty || queue.adding)
            }
            .padding(16)
        }
        .frame(width: 620, height: 520)
        .task { for p in library.ports { await p.foresee() } }
#if SNAPSHOT
        .onAppear { if Snapshot.unfolded { picked = Set(library.ports.filter { $0.cannotBuild == nil }.prefix(4).map { Pick(port: $0, target: $0.isMacGame ? "library" : "mac") }) } }
#endif
    }

    private func note(_ p: Port) -> String {
        if let why = p.cannotBuild { return why }
        if p.building { return "Being built for \(Port.name(p.target))" }
        if queue.waiting.contains(where: { $0.port === p }) { return "In the queue" }
        let f = p.forecasts["mac"] ?? p.forecasts["library"]
        return [p.status.rawValue, f?.time ?? ""].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }
}
