// Getting a game to an iPhone or iPad: over the air to a paired device, or as files.
import SwiftUI
import UniformTypeIdentifiers

struct SendSheet: View {
    var port: Port
    var nearby = Nearby.shared
    @Environment(\.dismiss) private var dismiss
    @State private var forgetting: Device?
    @State private var chosen: URL?          // a zip for a build that made none

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                CoverView(port: port, radius: 7).frame(width: 44, height: 66)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Send to iPhone or iPad").font(.title2.bold())
                    Text(port.title).foregroundStyle(.secondary)
                }
            }
            .padding([.horizontal, .top], 20)
            Form {
                game
                if !port.parcels.isEmpty || port.finished("iphone") == nil { devices }
                Section { PhoneAppRow() } header: { Text("The Transplant app") } footer: {
                    Text("The device needs it once. Sign and install it with the tool you use. After that, updates come along with the games you send.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                if !port.isMacGame { separate }
            }
            .formStyle(.grouped).scrollBounceBehavior(.basedOnSize)
            if nearby.sending { Text("Sending goes on when you close this, and after you quit and open Transplant again").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.vertical, 8) }
        }
        .frame(width: 560, height: 560)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .modifier(PairingAsk())
        .onAppear { if !Demo.on { nearby.look(true) } }
        .task(id: nearby.here.keys.sorted()) { if !Demo.on { for d in nearby.devices where nearby.job?.device != d || nearby.job?.over == true { await nearby.ask(d) } } }
        .onDisappear { if !Demo.on { nearby.cancelPairing(); nearby.look(false); nearby.clear() } }
        .confirmationDialog("Forget \(forgetting?.name ?? "")?", isPresented: Binding { forgetting != nil } set: { if !$0 { forgetting = nil } }, presenting: forgetting) { d in
            Button("Forget Device", role: .destructive) { nearby.forget(d) }
        } message: { _ in Text("This Mac can no longer send games to it until you pair them again. The games on it stay.") }
    }

    private var parcels: [Parcel] {
        let made = port.parcels
        guard let zip = chosen, let first = made.first, made.count == 1 else { return made }
        return made + [Parcel(kind: .files, file: zip, game: first.game, version: first.version)]
    }

    // MARK: the files

    @ViewBuilder private var game: some View {
        Section("Game") {
            if let f = port.finished("library"), !port.parcels.isEmpty {
                row("shippingbox.fill", (f.file as NSString).lastPathComponent, size(f.packageBytes ?? 0) + (f.gameFiles == "inside" ? ", with the game’s files" : ", without the game’s files")) { file(URL(fileURLWithPath: f.file)) }
                if f.zipBytes > 0, port.parcels.count > 1 {
                    row("doc.zipper", (f.zip as NSString).lastPathComponent, "Game files, \(size(f.zipBytes)). Sent once, and again only when they change") { file(URL(fileURLWithPath: f.zip)) }
                } else if f.gameFiles != "inside" {
                    row("doc.zipper", chosen?.lastPathComponent ?? "Game files", chosen != nil ? "Sent with the game" : port.away.map { "They are on \($0), which is not connected" } ?? "This build made no zip. The game needs one to play") { Button("Choose…") { chooseZip() } }
                }
            } else {
                row("shippingbox", "Transplant game", "One .transplant file for the library on your iPhone or iPad") {
                    Button(port.building ? "Building…" : "Build") { port.target = "library"; Task { await port.build() }; dismiss() }.disabled(!port.canBuild)
                }
            }
        }
    }
    private func file(_ url: URL) -> some View {
        HStack(spacing: 6) {
            ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }.help("Send with AirDrop or another app").accessibilityLabel("Share")
            Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.help("Show in Finder")
        }
    }
    private func size(_ n: Int64) -> String { n.formatted(.byteCount(style: .file)) }
    private func chooseZip() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.zip]
        p.message = "Choose a zip of \(port.title)’s files"; p.prompt = "Use"
        if p.runModal() == .OK { chosen = p.url }
    }

    // MARK: devices

    @ViewBuilder private var devices: some View {
        Section {
            ForEach(nearby.devices) { d in
                row(d.symbol, d.name, words(d), about: AnyView(nearby.stocks[d.id].map { AfterText(stock: $0, parcels: parcels) })) {
                    if let job = nearby.job, job.device == d, !job.over { SendingButtons(job: job) }
                    else { Button("Send") { if Demo.on { Demo.nearby(sending: true); return }; Task { await nearby.send(parcels, title: port.title, to: d) } }.disabled(nearby.sending || nearby.here[d.id] == nil || parcels.isEmpty || port.moving) }
                    Menu { Button("Forget Device…") { forgetting = d } } label: { Image(systemName: "ellipsis") }.menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for \(d.name)")
                }
                if let job = nearby.job, job.device == d { SendingBar(job: job) }
            }
            ForEach(nearby.new.filter { f in !nearby.devices.contains { $0.id == f.id } }) { f in
                row(Device.symbol(f.name), f.name, "Ready to pair") { Button("Pair…") { if Demo.on { Demo.nearby(pairing: true); return }; Task { await nearby.pair(f) } }.disabled(nearby.pairing != nil || nearby.sending) }
            }
            if !nearby.problem.isEmpty { Label(nearby.problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary).symbolRenderingMode(.multicolor) }
        } header: {
            HStack { Text("Nearby"); if !Demo.on { ProgressView().controlSize(.mini).accessibilityLabel("Looking for devices") } }
        } footer: {
            Text(nearby.devices.isEmpty ? "To pair, open Transplant on your iPhone or iPad, then Settings, then Your Devices. No cable or shared network is needed, only Wi-Fi turned on."
                 : "Open Transplant on the device to send. To add another, open Settings, then Your Devices there.")
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func words(_ d: Device) -> String {
        if nearby.here[d.id] == nil { return "Not nearby. Open Transplant on it" }
        return "Nearby" + (nearby.stocks[d.id].map { ", \($0.free.formatted(.byteCount(style: .file))) free" } ?? "")
    }

    // MARK: an app of its own

    private var separate: some View {
        Section {
            let f = port.finished("iphone")
            row("app.badge", f.map { ($0.ipa as NSString).lastPathComponent } ?? "Separate app", f == nil ? "An IPA with only this game. You sign and install it" : "Sign and install it with the tool you use") {
                if let f { file(URL(fileURLWithPath: f.ipa)) }
                else { Button("Build") { port.target = "iphone"; Task { await port.build() }; dismiss() }.disabled(port.building || port.looking || !port.scan.stop.isEmpty) }
            }
            if let f, !f.zip.isEmpty, f.zip != port.finished("library")?.zip || port.parcels.isEmpty {
                row("doc.zipper", (f.zip as NSString).lastPathComponent, "Game files, \(size(f.zipBytes)). The app asks for them when it first opens") { file(URL(fileURLWithPath: f.zip)) }
            }
        } header: { Text("Without the Transplant app") }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, about: AnyView? = nil, @ViewBuilder _ action: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.secondary).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                about
            }
            Spacer(minLength: 8)
            action()
        }
    }
}

/// Pause, go on, stop, or OK once it is over.
struct SendingButtons: View {
    var job: Nearby.Job, nearby = Nearby.shared
    var body: some View {
        if job.over { Button("OK") { if Demo.on { Demo.nearby() } else { nearby.clear() } } }
        else {
            if job.phase == .paused { Button("Resume") { if !Demo.on { Task { await nearby.resume() } } } }
            else if job.phase != .checking { Button("Pause") { if !Demo.on { nearby.pause() } } }
            Button("Cancel") { if Demo.on { Demo.nearby() } else { nearby.cancel() } }.help("What is there already is kept for a week, and sending again goes on from there")
        }
    }
}

struct SendingBar: View {
    var job: Nearby.Job
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch job.phase {
            case .sending, .reading: ProgressView(value: Double(job.done), total: Double(max(job.total, job.done, 1)))
            case .paused, .waiting: ProgressView(value: Double(job.done), total: Double(max(job.total, job.done, 1))).tint(.secondary)
            case .done, .failed: EmptyView()
            default: ProgressView().progressViewStyle(.linear)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if job.phase == .done { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                if case .failed = job.phase { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                Text(words).font(.callout).foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
    private var words: String {
        func size(_ n: Int64) -> String { n.formatted(.byteCount(style: .file)) }
        switch job.phase {
        case .reading: return "Reading \(job.name), \(size(job.done)) of \(size(job.total))"
        case .waiting(let why): return why
        case .paused: return job.done > 0 ? "Paused at \(size(job.done)) of \(size(job.total)). What is there is kept" : "Paused"
        case .connecting: return "Connecting"
        case .sending:
            var s = "\(job.name): \(size(job.done)) of \(size(job.total))"
            if job.rate > 0, job.total - job.done > Int64(job.rate * 3) {
                s += ", about " + Duration.seconds(Double(job.total - job.done) / job.rate).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 1)) + " left"
            }
            return s
        case .checking: return "\(job.device.name) is checking and \(job.app ? "saving" : job.next < job.parcels.count && job.parcels[job.next].kind == .engine ? "signing" : "adding") \(job.name)"
        case .done where job.all: return ["Transplant and its games are the latest", job.note].filter { !$0.isEmpty }.joined(separator: ". ")
        case .done where !job.note.isEmpty: return "\(job.title) is in the library on \(job.device.name). \(job.note)"
        case .done: return job.app ? "\(job.title) is on \(job.device.name). Press Install there" : "\(job.title) is in the library on \(job.device.name)"
        case .failed(let why): return why
        }
    }
}

/// The transfer on the game's page, once the sheet is closed.
struct SendingNotice: View {
    var port: Port, library: Library
    var nearby = Nearby.shared
    var body: some View {
        if let job = nearby.job, job.title == port.title, library.sheet == nil {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(job.phase == .done ? "Sent to \(job.device.name)" : "Sending to \(job.device.name)").fontWeight(.semibold)
                    SendingBar(job: job)
                }
                SendingButtons(job: job)
            }
            .card()
        }
    }
}

/// While a device is paired: the number, and whether it is the same there. A sheet over the page or sheet that began it.
struct PairingAsk: ViewModifier {
    var here = true, nearby = Nearby.shared       // here: no, while a sheet over the page asks
    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding { here && nearby.pairing != nil } set: { if !$0, nearby.pairing != nil { if Demo.on { Demo.nearby() } else { nearby.cancelPairing() } } }) { PairingSheet() }
    }
}

struct PairingSheet: View {
    var nearby = Nearby.shared
    @State private var last: Nearby.Pairing?        // while the sheet goes away
    var body: some View {
        if let pairing = nearby.pairing ?? last { PairingWords(pairing: pairing, nearby: nearby).onAppear { last = pairing }.onChange(of: nearby.pairing?.number) { last = nearby.pairing ?? last }.onChange(of: nearby.pairing?.agreed) { last = nearby.pairing ?? last } }
    }
}
struct PairingWords: View {
    var pairing: Nearby.Pairing, nearby: Nearby
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: Device.symbol(pairing.name)).font(.system(size: 34)).foregroundStyle(.tint).accessibilityHidden(true)
            if let n = pairing.number, !pairing.agreed {
                Text("Does \(pairing.name) show this number?").font(.headline)
                Text(n.prefix(3) + " " + n.suffix(3)).font(.system(size: 52, weight: .bold, design: .rounded)).monospacedDigit().textSelection(.enabled)
                    .accessibilityLabel(n.map(String.init).joined(separator: " "))
                Text("If the numbers differ, something else is answering. Cancel and try again.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(pairing.agreed ? "Choose It Matches on \(pairing.name)" : "Connecting to \(pairing.name)").font(.headline)
                ProgressView().frame(height: 62)
            }
        }
        .padding(28).frame(width: 400)
        .interactiveDismissDisabled()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) { if Demo.on { Demo.nearby() } else if pairing.number != nil, !pairing.agreed { nearby.same(false) } else { nearby.cancelPairing() } }
            }
            if pairing.number != nil, !pairing.agreed {
                ToolbarItem(placement: .confirmationAction) { Button("It Matches") { if Demo.on { Demo.nearby() } else { nearby.same(true) } } }
            }
        }
    }
}
