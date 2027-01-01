// When this app looks for a newer version, and how it offers it: a line in the sidebar, and a sheet with what changed. Update.swift does the work.
// Only a release does this (build.sh, TRANSPLANT_BUILD). A copy that someone built stays as they built it.
import SwiftUI

@MainActor @Observable final class Updates {
    static let shared = Updates()
    enum State: Equatable {
        case quiet, looking, newest, found
        case getting(Double), waiting       // it is here and checked, and comes when nothing is running
        case failed(String)
    }
    private(set) var state = State.quiet
    private(set) var update: Update?
    private(set) var later = false           // not now: the line comes back with the next look
    var asking = false                       // the sheet

    private let info = Bundle.main.infoDictionary ?? [:]
    private var feed: URL? { (info["TransplantUpdates"] as? String).flatMap(URL.init(string:)) }
    private var key: String { info["TransplantUpdateKey"] as? String ?? "" }
    var build: Int { Demo.on ? 690 : Int(info["CFBundleVersion"] as? String ?? "") ?? 0 }
    var released: Bool { Demo.on || feed != nil && !key.isEmpty }
    static let page = URL(string: "https://github.com/d0lb33/transplant/releases/latest")!

    private(set) var automatic = UserDefaults.standard.object(forKey: "updatesAutomatic") as? Bool ?? true
    func setAutomatic(_ on: Bool) { automatic = on; UserDefaults.standard.set(on, forKey: "updatesAutomatic"); if on { Task { await lookIfDue() } } }
    private var skipped = UserDefaults.standard.integer(forKey: "updateSkipped")

    /// The line in the sidebar.
    var offered: Update? {
        switch state {
        case .getting, .waiting, .failed: update
        case .found: later || update.map { $0.build <= skipped } ?? true ? nil : update
        default: nil
        }
    }
    private var working: Bool { switch state { case .getting, .waiting, .looking: true; default: false } }

    /// Once a day, also when the app stays open.
    func start() {
        guard released, !Demo.on, !Places.notInstalled else { return }
        Task { while true { await lookIfDue(); try? await Task.sleep(for: .seconds(1800)) } }
    }
    private func lookIfDue() async {
        let last = UserDefaults.standard.double(forKey: "updatesLooked"), now = Date.now.timeIntervalSince1970
        guard automatic, released, !Demo.on, !asking, now - last > 20 * 3600 || last > now else { return }
        await look(asked: false)
    }
    /// asked: the person wants an answer. Else a look that fails says nothing, and the next one is in half an hour.
    func look(asked: Bool) async {
        guard !working, released, !Demo.on, let feed else { return }
        let before = state
        if asked { state = .looking }
        do {
            let new = try await Update.newest(feed, key: key)
            UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: "updatesLooked")
            guard !working || asked else { return }         // the person began something meanwhile
            if new.build > build, new.runs() { update = new; later = false; state = .found }
            else { update = nil; state = asked ? .newest : .quiet }
        } catch { state = asked ? .failed(error.localizedDescription) : before }
    }
    func check() {
        asking = true
        guard !Demo.on else { return }
        if case .failed = state { update = nil; state = .quiet }
        Task { await look(asked: true) }
    }

    // MARK: installing

    @ObservationIgnored private var task: Task<Void, Never>?
    func install() {
        guard let update, !working, !Demo.on else { return }
        state = .getting(0)
        task = Task {
            var folder: URL?
            do {
                let app = Bundle.main.bundleURL
                if Places.notInstalled { throw Update.Problem.place(app.deletingLastPathComponent().path) }
                let at = try Update.folder(for: app)
                folder = at
                let size = Double(max(update.size, 1))
                let new = try await update.get(into: at, mine: app) { n in Task { @MainActor in if case .getting = self.state { self.state = .getting(min(Double(n) / size, 1)) } } }
                try Task.checkCancellation()
                state = .waiting
                while true {
                    if inTheWay == nil {
                        if !asking, !sheets { break }
                        asking = false              // macOS quits no app that shows a sheet
                    }
                    try await Task.sleep(for: .milliseconds(500))
                }
                // No await from here to the end of the app, so nothing can begin in between
                try Update.swap(new, app)
                do { try Update.reopen(app, old: new, folder: at) } catch { try? Update.swap(new, app); throw Update.Problem.broken(error.localizedDescription) }
                NSApp.terminate(nil)
            } catch {
                if let folder { try? FileManager.default.removeItem(at: folder) }
                state = error is CancellationError ? .found : .failed(error.localizedDescription)
            }
        }
    }
    func cancel() { task?.cancel() }
    func putOff() { later = true; asking = false }
    func skip() { if let update { skipped = update.build; UserDefaults.standard.set(skipped, forKey: "updateSkipped") }; asking = false }
    func again() { if update == nil { check() } else { state = .found; install() } }

    private var sheets: Bool { NSApp.windows.contains { $0.attachedSheet != nil } }

    /// What an update waits for, or nil. Everything that quitting would stop, and whatever the person is being asked.
    var inTheWay: String? {
        if Demo.on { return "the build" }
        let library = Delegate.library
        if let p = library.ports.first(where: \.building) { return "the build of \(p.title)" }
        if PhoneApp.shared.making { return "the build of Transplant for iPhone and iPad" }
        if BuildQueue.shared.busy || !BuildQueue.shared.waiting.isEmpty { return "the build queue" }
        if SharedFolder.shared.moving || Mover.shared.busy { return "the files that are being moved" }
        if let j = Nearby.shared.job, !j.over, j.phase != .paused { return "sending \(j.title)" }
        if SharedFolder.shared.busy() || SharedFolder.shared.clearing || library.ports.contains(where: { $0.exporting || $0.asking }) { return "what Transplant is doing" }
        if NSApp.modalWindow != nil || !asking && sheets || library.sheet != nil || library.choosing != nil || library.addingBuilds || library.gettingApp || library.renaming != nil || library.removing != nil { return "the open window" }
        return nil
    }

    func show(_ u: Update?, _ s: State) { update = u; state = s; later = false }        // for pictures
}

/// Above the devices in the sidebar, while there is something to say.
struct UpdateLine: View {
    var updates = Updates.shared
    var body: some View {
        if let u = updates.offered {
            Button { updates.asking = true } label: {
                HStack(spacing: 9) {
                    Image(systemName: failed ? "exclamationmark.triangle.fill" : "arrow.down.circle.fill").font(.title3).foregroundStyle(failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).fontWeight(.medium).lineLimit(1)
                        Text(detail(u)).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).padding(.vertical, 8).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, 10).padding(.top, 8).help("Show what is new")
        }
    }
    private var failed: Bool { if case .failed = updates.state { true } else { false } }
    private var title: String { switch updates.state { case .getting: "Getting the Update"; case .waiting: "Update Ready"; case .failed: "Update Did Not Work"; default: "Update Available" } }
    private func detail(_ u: Update) -> String {
        switch updates.state {
        case .getting(let part): "\(Int(part * 100))%"
        case .waiting: "Waits until nothing is running"
        case .failed: "Transplant is as it was"
        default: "Transplant \(u.version)"
        }
    }
}

struct UpdateSheet: View {
    var updates = Updates.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.title2.bold())
                    Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let u = updates.update, !u.changes(since: updates.build).isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(u.changes(since: updates.build).enumerated()), id: \.offset) { _, text in
                            HStack(alignment: .firstTextBaseline, spacing: 8) { Text("•").foregroundStyle(.secondary).accessibilityHidden(true); Text(text).fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12).textSelection(.enabled)
                }
                .frame(height: 190).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            if case .getting(let part) = updates.state { ProgressView(value: part).accessibilityLabel("Download") }
            if case .looking = updates.state { ProgressView().progressViewStyle(.linear) }
            HStack { buttons }
        }
        .padding(20).frame(width: 480)
    }
    private var title: String {
        if !updates.released { return "This Copy Does Not Update Itself" }
        switch updates.state {
        case .quiet, .looking: return "Looking for a New Version"
        case .newest: return "Transplant Is Up to Date"
        case .found: return "Transplant \(updates.update?.version ?? "") Is Available"
        case .getting: return "Getting Transplant \(updates.update?.version ?? "")"
        case .waiting: return "Ready to Install"
        case .failed: return updates.update == nil ? "Could Not Look for Updates" : "The Update Did Not Work"
        }
    }
    private var detail: String {
        if !updates.released { return "It was built from the source code. You can get the newest version from the project's page." }
        switch updates.state {
        case .quiet, .looking: return "Asking GitHub."
        case .newest: return "You have version \(Places.version)."
        case .found: return "You have \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "an older one"). Transplant closes for a moment and opens again. Your games, builds and settings stay."
        case .getting: return "You can go on. Nothing is replaced until the new version has been checked."
        case .waiting: return updates.inTheWay.map { "Transplant waits for \($0) to finish. Then it installs the new version and opens again." } ?? "Transplant opens again in a moment."
        case .failed(let why): return why + (updates.update == nil ? "" : " You still have the version you had.")
        }
    }
    @ViewBuilder private var buttons: some View {
        if !updates.released {
            Spacer()
            Button("Close") { updates.asking = false }.keyboardShortcut(.cancelAction)
            Link("Open Downloads", destination: Updates.page).buttonStyle(.borderedProminent)
        } else {
            switch updates.state {
            case .found:
                Button("Skip This Version") { updates.skip() }
                Spacer()
                Button("Later") { updates.putOff() }.keyboardShortcut(.cancelAction)
                Button("Install") { updates.install() }.keyboardShortcut(.defaultAction)
            case .getting, .waiting:
                Button("Stop") { updates.cancel() }
                Spacer()
                Button("Hide") { updates.asking = false }.keyboardShortcut(.defaultAction)
            case .failed:
                if updates.update != nil { Link("Open Downloads", destination: Updates.page) }
                Spacer()
                Button("Close") { updates.asking = false }.keyboardShortcut(.cancelAction)
                Button("Try Again") { updates.again() }.keyboardShortcut(.defaultAction)
            default:
                Spacer()
                Button("Close") { updates.asking = false }.keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// In the About tab of the settings.
struct UpdateSettings: View {
    var updates = Updates.shared
    var body: some View {
        if updates.released {
            VStack(spacing: 6) {
                Toggle("Look for updates once a day", isOn: Binding { updates.automatic } set: { updates.setAutomatic($0) })
                Text("Transplant asks GitHub for the newest version. It sends nothing about you or your games.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
