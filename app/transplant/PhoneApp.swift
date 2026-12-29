// The Transplant app for iPhone and iPad: made on this Mac as an unsigned IPA (tools/port_setup.py phone-app), so that it
// always takes the games that are built here.
import AppKit
import Observation
import SwiftUI

@MainActor @Observable final class PhoneApp {
    static let shared = PhoneApp()
    /// The last IPA, and its engine alone, which updates a device that has the app. current: they are as new as this app.
    struct Made: Decodable {
        var ipa: String, bytes: Int64, number: Int, current: Bool
        var engine = "", engineBytes: Int64 = 0, made: Int64 = 0, starter = 0, shell = "", fits = [String]()
    }

    private(set) var made: Made?
    private(set) var making = false
    private(set) var fraction = 0.0
    private(set) var words = ""
    private(set) var problem = ""
    private var running: Process?
    private var stopped = false

    var ipa: URL? { made.flatMap { $0.ipa.isEmpty ? nil : URL(fileURLWithPath: $0.ipa) } }

    var engine: Engine? {
        made.flatMap { $0.engine.isEmpty ? nil : Engine(file: URL(fileURLWithPath: $0.engine), number: $0.number, made: $0.made, starter: $0.starter, shell: $0.shell, fits: $0.fits) }
    }

    /// For Nearby: the engine as new as this app. It is made first if the last one is older, which takes a minute or two.
    /// Without an app that was ever made here the device has its own from elsewhere, and keeps it.
    func fresh(_ news: @escaping @MainActor (String) -> Void) async -> (Engine?, String) {
        await check()
        if !making, made?.current == true { return (engine, "") }
        guard making || made?.number ?? 0 > 0 else { return (nil, "") }
        let telling = Task { while !Task.isCancelled { news("Making the update for Transplant first, \(Int(fraction * 100))%"); try? await Task.sleep(for: .milliseconds(300)) } }
        if making { while making { try? await Task.sleep(for: .milliseconds(200)) } } else { await make() }
        telling.cancel()
        return made?.current == true ? (engine, "") : (nil, "Transplant on the device was not updated. " + (problem.isEmpty ? "Making the update was stopped" : problem))
    }

    enum Need: Equatable { case unknown, nothing, engine, app(String) }
    /// What a device needs of Transplant itself.
    func need(_ d: Device) -> Need {
        guard let made, made.number > 0 else { return .unknown }
        guard let has = Nearby.shared.runs[d.id] else { return Nearby.shared.builds[d.id] == nil ? .unknown : .app("Install the new app once. After that, updates come with your games") }
        guard made.current else { return .engine }
        if has.starter < made.starter { return .app("The part that starts Transplant changed, and only a new app can bring that") }
        return has.made < made.made ? .engine : .nothing
    }
    /// The icon, or what iOS knows of the app, is another one by now. Nothing depends on it.
    func looksNew(_ d: Device) -> Bool { need(d) != .unknown && made?.current == true && Nearby.shared.runs[d.id].map { $0.shell != made?.shell && $0.starter >= made?.starter ?? 0 } == true }

    func check() async {
        guard !making else { return }
        if Demo.on { made = made ?? Made(ipa: "/Transplant/Transplant-3.ipa", bytes: 9_400_000, number: 3, current: false, engine: "/Transplant/Transplant-3.transplantengine", made: 3, starter: 1); return }
        if let data = try? await Tool.run(["phone-app", "--check"]), !making { made = try? JSONDecoder().decode(Made.self, from: data) }
    }

    func make() async {
        guard !making, await ThisMac.shared.ready(), !making else { return }
        making = true; stopped = false; fraction = 0; words = "Starting"; problem = ""
        defer { making = false; running = nil }
        if Demo.on {
            words = "Building the app"
            for i in 0...30 where !stopped { fraction = Double(i) / 30; try? await Task.sleep(for: .milliseconds(100)) }
            if !stopped { made = Made(ipa: "/Transplant/Transplant-4.ipa", bytes: 9_400_000, number: 4, current: true, engine: "/Transplant/Transplant-4.transplantengine", made: 4, starter: 1) }
            return
        }
        do {
            let p = try Tool.process(["phone-app"]), pipe = Pipe()
            p.standardOutput = pipe; p.standardError = pipe; p.standardInput = FileHandle.nullDevice
            let ended = try Tool.start(p)
            running = p
            var last = "", new: Made?
            for try await line in pipe.fileHandleForReading.bytes.lines {
                if line.hasPrefix("@P ") {
                    let part = line.split(separator: " ", maxSplits: 3).map(String.init)
                    if part.count == 4 { fraction = max(fraction, Double(part[2]) ?? 0); words = part[3] }
                } else if line.hasPrefix("@DONE ") { new = try? JSONDecoder().decode(Made.self, from: Data(line.dropFirst(6).utf8)) }
                else { last = line }
            }
            await withCheckedContinuation { c in DispatchQueue.global().async { ended.wait(); c.resume() } }
            if stopped { return }
            if p.terminationStatus == 0, let new { made = new } else { problem = last.isEmpty ? "The tools stopped without saying why" : last }
        } catch { problem = error.localizedDescription }
    }

    func stop() { stopped = true; running?.terminate() }
}

/// The IPA in a form: make it, follow that, and then share or show it.
struct PhoneAppRow: View {
    var to: Device?                 // the page of one; else a menu of all
    var app = PhoneApp.shared, nearby = Nearby.shared
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "square.stack.3d.up.fill").font(.title3).foregroundStyle(.secondary).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.making ? "Making the app" : app.ipa?.lastPathComponent ?? "Transplant for iPhone and iPad").lineLimit(1).truncationMode(.middle)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if app.making { ProgressView(value: app.fraction).accessibilityLabel("Making the app") }
            }
            Spacer(minLength: 8)
            if app.making { Button("Stop") { app.stop() } }
            else {
                if let ipa = app.ipa {
                    if let to { Button("Send") { send(to) }.disabled(!can(to)).help("Send it to \(to.name) over Wi-Fi") }
                    else if !nearby.devices.isEmpty {
                        Menu("Send") { ForEach(nearby.devices) { d in Button(nearby.here[d.id] == nil ? "\(d.name), not nearby" : d.name) { send(d) }.disabled(!can(d)) } }.fixedSize().help("Send it to a paired device over Wi-Fi")
                    }
                    ShareLink(item: ipa) { Image(systemName: "square.and.arrow.up") }.help("Send with AirDrop or another app").accessibilityLabel("Share")
                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([ipa]) }.help("Show in Finder")
                }
                if app.made?.current != true { Button(app.ipa == nil ? "Make App" : "Update") { Task { await app.make() } }.disabled(app.made == nil) }
            }
        }
        .task { await app.check() }
        if !app.problem.isEmpty { Label(app.problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary).symbolRenderingMode(.multicolor).textSelection(.enabled) }
    }
    private func can(_ d: Device) -> Bool { nearby.here[d.id] != nil && !nearby.sending }
    private func send(_ d: Device) {
        guard let made = app.made, let ipa = app.ipa else { return }
        if Demo.on { Demo.nearby(sending: true); return }
        Task { await nearby.send([Parcel(kind: .app, file: ipa, game: "io.github.d0lb33.transplant", version: "")], title: "Transplant \(made.number)", to: d) }
    }
    private var detail: String {
        if app.making { return app.words }
        guard let made = app.made else { return "Looking for the last one" }
        if app.ipa == nil { return "The app that holds your games. Your Mac makes it once" }
        let size = made.bytes.formatted(.byteCount(style: .file))
        return made.current ? "The latest version, \(size)" : "\(size). A newer version can be made"
    }
}

/// On a device's page: whether anything on it is out of date, and one button that brings all of it up to date.
struct UpdateRow: View {
    var device: Device, ports: [Port]
    var app = PhoneApp.shared, nearby = Nearby.shared
    @State private var read = 0             // games that were built since are read once before the row knows
    var body: some View {
        let need = app.need(device), games = read >= 0 ? outdated : []
        let fine = need == .nothing && games.isEmpty
        HStack(spacing: 12) {
            Image(systemName: fine ? "checkmark.circle.fill" : "arrow.down.circle.fill").font(.title3).foregroundStyle(fine ? AnyShapeStyle(.green) : AnyShapeStyle(.tint)).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(fine ? "Up to date" : "Update available").lineLimit(1)
                Text(words(need, games)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !fine { Button("Update") { if Demo.on { Demo.nearby(sending: true) } else { Task { await nearby.update(device) } } }.disabled(nearby.here[device.id] == nil || nearby.sending).help("Send only what changed, over Wi-Fi") }
        }
        .task { await app.check() }
        .task(id: nearby.stocks[device.id]?.games.count) {
            guard !Demo.on, let stock = nearby.stocks[device.id] else { return }
            await Nearby.learn(ports.flatMap(\.parcels), on: stock)
            read += 1
        }
    }
    private var outdated: [String] {
        guard let stock = nearby.stocks[device.id] else { return [] }
        return ports.filter { port in
            guard let p = port.parcels.first, let has = stock.games[p.game] else { return false }
            return Nearby.newer(p, than: has, on: app.engine)
        }.map(\.title).sorted()
    }
    private func words(_ need: PhoneApp.Need, _ games: [String]) -> String {
        let list = games.formatted(.list(type: .and))
        return switch need {
        case .engine: games.isEmpty ? "Transplant itself. It also goes along with the next game you send" : "Transplant itself, and \(list)"
        case .nothing where games.isEmpty: "Transplant and the games on it are the latest from this Mac"
        default: games.isEmpty ? "Nothing newer is known yet" : list
        }
    }
}

struct PhoneAppSheet: View {
    var nearby = Nearby.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var open
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Transplant for iPhone and iPad").font(.title2.bold()).padding([.horizontal, .top], 20)
            Form {
                Section {
                    PhoneAppRow()
                    if let job = nearby.job, job.app { SendingBar(job: job) }
                }
                Section("Install it") {
                    Text("1. Install it with a tool such as SideStore, which signs it with your Apple Account. Share or show the file above to get it there.")
                    Text("2. Open Transplant on the device. Its first pages help you add your certificate, so that it can sign games.")
                    Text("3. Build a game here for iPhone and iPad, then press Send on its page.")
                    Button("Show Every Step") { open(id: "guide") }.buttonStyle(.link)
                }
            }
            .formStyle(.grouped).scrollBounceBehavior(.basedOnSize)
            if PhoneApp.shared.making || nearby.sending { Text("This goes on when you close the window").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.vertical, 8) }
        }
        .frame(width: 560, height: 430)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .onAppear { if !Demo.on { nearby.look(true) } }
        .onDisappear { if !Demo.on { nearby.look(false); if nearby.job?.app == true { nearby.clear() } } }
    }
}
