// The iPhones and iPads this Mac is paired with: a list at the bottom of the sidebar, and a page for each with what can be sent
// to it and its log as it is written.
import AppKit
import SwiftUI

extension Device { var symbol: String { Device.symbol(model) } }
extension Device {
    static func symbol(_ model: String) -> String { model.localizedCaseInsensitiveContains("iphone") ? "iphone.gen3" : model.localizedCaseInsensitiveContains("mac") ? "macbook" : "ipad" }
}

/// Under the games in the sidebar, always there. It is a list like the one above it, so a device is chosen like a game.
struct DevicesPanel: View {
    @Bindable var library: Library
    var nearby = Nearby.shared
    @ScaledMetric private var row: CGFloat = 42
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Devices").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { library.show(.new) } label: { Image(systemName: "plus") }.buttonStyle(.borderless).help("Pair an iPhone or iPad").accessibilityLabel("Pair a device")
            }
            .padding(.horizontal, 18).padding(.top, 10)
            List(selection: Binding { library.device } set: { if let to = $0 { library.show(to) } }) {
                if nearby.devices.isEmpty { Label("Pair iPhone or iPad", systemImage: "iphone.gen3").frame(height: row - 8).tag(Library.Place.new) }
                ForEach(nearby.devices) { d in
                    DeviceLine(device: d, words: words(d), near: nearby.here[d.id] != nil, part: part(d)).frame(height: row - 8).tag(Library.Place.one(d.id))
                        .contextMenu {
                            Button("Show Device") { library.show(.one(d.id)) }
                            Button("Forget Device…") { library.forgetting = d }
                        }
                }
            }
            .listStyle(.sidebar).scrollContentBackground(.hidden).scrollDisabled(nearby.devices.count <= 4)
            .environment(\.defaultMinListRowHeight, row)
            .frame(height: CGFloat(min(max(nearby.devices.count, 1), 4)) * row + 20)
        }
        .onAppear { if !Demo.on { nearby.look(true, idly: true) } }
        .onDisappear { if !Demo.on { nearby.look(false, idly: true) } }
    }
    private func part(_ d: Device) -> Double? {
        guard let j = nearby.job, j.device == d, !j.over, j.phase == .sending || j.phase == .paused else { return nil }
        return Double(j.done) / Double(max(j.total, 1))
    }
    private func words(_ d: Device) -> String {
        if let j = nearby.job, j.device == d, !j.over { let part = "\(Int(100 * Double(j.done) / Double(max(j.total, 1))))%"
            switch j.phase { case .sending: return "Sending, " + part; case .paused: return "Paused"; case .waiting: return "Waiting to go on"; default: return "Sending" } }
        return nearby.here[d.id] == nil ? "Not nearby" : "Nearby"
    }
}
struct DeviceLine: View {
    var device: Device, words: String, near: Bool, part: Double?
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).lineLimit(1)
                HStack(spacing: 5) {
                    if near { Circle().fill(.green).frame(width: 6, height: 6).accessibilityHidden(true) }
                    Text(words).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    if let part { ProgressView(value: part).controlSize(.mini).accessibilityHidden(true) }
                }
            }
        } icon: { Image(systemName: device.symbol) }
        .help(device.name).accessibilityElement(children: .combine)
    }
}

/// A device that is not paired yet.
struct NewDevicePage: View {
    var library: Library
    var nearby = Nearby.shared
    var body: some View {
        Form {
            Section {
                let new = nearby.new.filter { f in !nearby.devices.contains { $0.id == f.id } }
                ForEach(new) { f in
                    HStack(spacing: 12) {
                        Image(systemName: Device.symbol(f.name)).font(.title2).foregroundStyle(.tint).frame(width: 28)
                        Text(f.name)
                        Spacer()
                        Button("Pair…") { pair(f) }.disabled(nearby.pairing != nil || nearby.sending)
                    }
                }
                if new.isEmpty { HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Looking for devices").foregroundStyle(.secondary) } }
                if !nearby.problem.isEmpty { Label(nearby.problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary).symbolRenderingMode(.multicolor) }
            } header: { Text("Ready to pair") }
            Section("How to pair") {
                Text("1. Open Transplant on your iPhone or iPad, then Settings, then Your Devices.")
                Text("2. Press Pair here, next to its name.")
                Text("3. Both show a number. Say on both that it is the same.")
                Text("No cable or shared network is needed, only Wi-Fi turned on.").foregroundStyle(.secondary)
            }
            Section("No Transplant on it yet?") { PhoneAppRow() }
        }
        .formStyle(.grouped)
        .navigationTitle("Pair a Device").navigationSubtitle("")
        .modifier(PairingAsk(here: library.sheet == nil && !library.gettingApp))
        .onAppear { if !Demo.on { nearby.look(true) } }
        .onDisappear { if !Demo.on { nearby.cancelPairing(); nearby.look(false) } }
    }
    private func pair(_ f: Nearby.Found) {
        if Demo.on { Demo.nearby(pairing: true); return }
        let before = Set(nearby.devices.map(\.id))
        Task { await nearby.pair(f); if library.device == .new, let d = nearby.devices.first(where: { !before.contains($0.id) }) { library.show(.one(d.id)) } }
    }
}

struct DevicePage: View {
    @Bindable var library: Library
    var device: Device
    var nearby = Nearby.shared, app = PhoneApp.shared
    enum Tab: String, CaseIterable { case send = "Send", log = "Live Log" }

    var body: some View {
        let here = nearby.here[device.id] != nil
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: device.symbol).font(.system(size: 34)).foregroundStyle(.tint).frame(width: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(device.name).font(.title2.bold()).lineLimit(1)
                    HStack(spacing: 6) {
                        Circle().fill(here ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary)).frame(width: 8, height: 8).accessibilityHidden(true)
                        Text(here ? "Nearby" : "Not nearby. Open Transplant on it").foregroundStyle(.secondary)
                        if let n = nearby.builds[device.id], n > 0 { Text("· Has Transplant \(n)").foregroundStyle(.secondary) }
                    }
                    .font(.callout)
                }
                Spacer(minLength: 12)
                if let s = nearby.stocks[device.id], s.size > 0 { Storage(stock: s) }
            }
            .frame(maxWidth: 706).padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 18).frame(maxWidth: .infinity)
            if let job = nearby.job, job.device == device {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(job.phase == .done ? job.all ? "\(job.device.name) is up to date" : "Sent \(job.title)" : job.over ? job.all ? "\(job.device.name) was not updated" : "\(job.title) was not sent" : job.all ? "Updating \(job.device.name)" : "Sending \(job.title)").fontWeight(.semibold).lineLimit(1)
                        SendingBar(job: job)
                    }
                    SendingButtons(job: job)
                }
                .card().frame(maxWidth: 706).padding(.horizontal, 20).padding(.bottom, 14).frame(maxWidth: .infinity)
            }
            if library.deviceTab == .send { send(here) } else { LogView(log: nearby.log(of: device)) }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)     // text that wraps asks for a great height otherwise, and the window gives it
        .navigationTitle(device.name).navigationSubtitle("")
        .modifier(NoTitle()).modifier(ClearToolbar())            // the page has it, with more
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $library.deviceTab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            ToolbarItem(placement: .primaryAction) {
                Menu { Button("Forget Device…", systemImage: "minus.circle") { library.forgetting = device } } label: { Label("More", systemImage: "ellipsis") }.menuIndicator(.hidden).help("More for \(device.name)").accessibilityLabel("More for \(device.name)")
            }
        }
        .onAppear { if !Demo.on { nearby.look(true) } }
        .onDisappear { if !Demo.on { nearby.look(false) } }
        .task(id: "\(device.id) \(here)") { if !Demo.on, here, nearby.job?.device != device || nearby.job?.over == true { await nearby.ask(device) } }
    }

    private func send(_ here: Bool) -> some View {
        Form {
            Section {
                Toggle(isOn: Binding { !SaveSync.shared.off.contains(device.id) } set: { SaveSync.shared.sync($0, with: device) }) {
                    Text("Sync saves with this device")
                    Text(here && !nearby.savers.contains(device.id) && !Demo.on ? "The Transplant on it is too old for this. Send it the latest one and install it."
                         : "Saves and launch options of games that are on both.").fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                let need = app.need(device)
                if nearby.runs[device.id] != nil { UpdateRow(device: device, ports: library.ports) }
                if case .app(let why) = need { Label(why, systemImage: "square.and.arrow.down").foregroundStyle(.secondary) }
                else if app.looksNew(device) { Label("The app’s icon or settings changed too. Install the new app when it suits you", systemImage: "square.and.arrow.down").foregroundStyle(.secondary) }
                if nearby.runs[device.id] == nil || need != .nothing && need != .engine || app.looksNew(device) { PhoneAppRow(to: device) }
            } header: { Text("Transplant") } footer: {
                Text(nearby.runs[device.id] != nil ? "Updates go over Wi-Fi, also with each game you send. The device signs them, and Transplant starts again by itself. Saves and games stay."
                     : "It is saved in Transplant’s folder on the device. Install it from there with the tool you use, such as SideStore.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                let all = library.ports.filter { !$0.parcels.isEmpty }
                ForEach(all) { port in
                    HStack(spacing: 12) {
                        CoverView(port: port, radius: 3).frame(width: 26, height: 39).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(port.title).lineLimit(1)
                            Text(size(port)).font(.callout).foregroundStyle(.secondary)
                            if let s = nearby.stocks[device.id] { AfterText(stock: s, parcels: port.parcels) }
                        }
                        Spacer(minLength: 8)
                        Button("Send") { if Demo.on { Demo.nearby(sending: true) } else { Task { await nearby.send(port.parcels, title: port.title, to: device) } } }
                            .disabled(!here || nearby.sending || port.moving).accessibilityLabel("Send \(port.title)")
                    }
                }
                if all.isEmpty { Text("Nothing to send yet").foregroundStyle(.secondary) }
            } header: { Text("Games") } footer: {
                Text("Games you built for iPhone and iPad. Files that are there already are not sent again.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
    }
    private func size(_ port: Port) -> String {
        guard let f = port.finished("library") else { return "" }
        return ((f.packageBytes ?? 0) + (port.parcels.count > 1 ? f.zipBytes : 0)).formatted(.byteCount(style: .file)) + (port.parcels.count > 1 ? " with its files" : "")
    }
}

struct NoTitle: ViewModifier {
    func body(content: Content) -> some View { if #available(macOS 15, *) { content.toolbar(removing: .title) } else { content } }
}

/// How full the device is.
struct Storage: View {
    var stock: Stock
    var body: some View {
        let used = Double(stock.size - stock.free) / Double(stock.size)
        VStack(alignment: .trailing, spacing: 6) {
            Text("\(stock.free.formatted(.byteCount(style: .file))) free of \(stock.size.formatted(.byteCount(style: .file)))").font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            Gauge(value: used) { Text("Storage") }.gaugeStyle(.accessoryLinearCapacity).labelsHidden().tint(used > 0.92 ? .orange : .accentColor).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .frame(minWidth: 130, maxWidth: 230)
    }
}

/// Under a game: what is free on the device once it is there.
struct AfterText: View {
    var stock: Stock, parcels: [Parcel]
    @State private var takes: Int64?
    var body: some View {
        Group {
            if let takes, !parcels.isEmpty {
                let left = stock.free - takes
                if left < 0 { Label("Needs about \((-left).formatted(.byteCount(style: .file))) more than is free", systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor) }
                else if takes > 1_000_000 { Text("About \(left.formatted(.byteCount(style: .file))) free after sending") }
                else { Text("Its files are there already") }
            }
        }
        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
        .task(id: "\(stock.free) \(parcels.map(\.file.path))") { let s = stock, p = parcels; takes = await Task.detached { s.takes(p) }.value }
    }
}

struct LogView: View {
    var log: DeviceLog
    @State private var search = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle().fill(log.state == .live ? AnyShapeStyle(.green) : log.on ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary)).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(words).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                TextField("Filter", text: $search, prompt: Text("Filter")).textFieldStyle(.roundedBorder).frame(width: 170)
            }
            if log.lines.isEmpty {
                ContentUnavailableView(title, systemImage: "text.alignleft", description: Text(help)).frame(maxHeight: .infinity)
            } else {
                LogText(lines: log.lines, total: log.total, search: search)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator) }
            }
            HStack {
                Button(log.on ? "Stop" : "Follow") { log.follow(!log.on) }
                Button("Clear") { log.clear() }.disabled(log.lines.isEmpty).help("Empties this view. The file keeps everything")
                Spacer()
                Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(LogText.pick(log.lines, search).joined(separator: "\n"), forType: .string) }.disabled(log.lines.isEmpty)
                Button("Show File") { if let f = log.file { NSWorkspace.shared.activateFileViewerSelecting([f]) } }.disabled(log.file == nil).help("Everything that came, as a file on this Mac")
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 20)
        .onAppear { if !Demo.on { log.follow(true) } }           // it goes on when another page is open
    }
    private var words: String {
        switch log.state {
        case .off: "Not following"
        case .away: "Waiting for the device"
        case .connecting: "Connecting"
        case .live: "Live"
        case .notAllowed: "Off on the device"
        case .tooOld: "The Transplant on it is too old for this"
        case .failed(let why): why
        }
    }
    private var title: String { log.state == .notAllowed ? "Turn It On There" : log.state == .tooOld ? "Update Transplant There" : "No Log Yet" }
    private var help: String {
        switch log.state {
        case .notAllowed: "In Transplant on \(log.device.name), open Settings, then Your Devices, and turn on Live Log."
        case .tooOld: "Send it the latest Transplant app and install it."
        default: "What Transplant and the game write on \(log.device.name) shows here, also while you play."
        }
    }
}

/// Text that grows at its end, and stays there unless the person scrolled up.
struct LogText: NSViewRepresentable {
    var lines: [String], total: Int, search: String
    static func pick(_ all: some Sequence<String>, _ search: String) -> [String] { search.isEmpty ? Array(all) : all.filter { $0.localizedStandardContains(search) } }
    final class Shown { var total = 0, search = "", count = 0 }
    func makeCoordinator() -> Shown { Shown() }
    func makeNSView(context: Context) -> NSScrollView {
        let s = NSTextView.scrollableTextView(), t = s.documentView as! NSTextView
        t.isEditable = false; t.isRichText = false; t.usesFindBar = true
        t.font = .monospacedSystemFont(ofSize: 11, weight: .regular); t.textContainerInset = NSSize(width: 6, height: 8)
        t.setAccessibilityLabel("Log")
        return s
    }
    func updateNSView(_ s: NSScrollView, context: Context) {
        let t = s.documentView as! NSTextView, was = context.coordinator, new = total - was.total
        guard new != 0 || was.search != search || was.count == 0 || lines.isEmpty else { return }
        let atEnd = s.contentView.bounds.maxY >= t.frame.height - 30 || was.count == 0
        let grows = was.search == search && was.count > 0 && new > 0 && new < lines.count && was.count < 2 * DeviceLog.most
        let add = Self.pick(grows ? lines.suffix(new) : lines[...], search)
        let style: [NSAttributedString.Key: Any] = [.font: t.font!, .foregroundColor: NSColor.textColor]
        let text = NSAttributedString(string: add.isEmpty ? "" : add.joined(separator: "\n") + "\n", attributes: style)
        if grows { t.textStorage?.append(text) } else { t.textStorage?.setAttributedString(text) }
        was.count = grows ? was.count + add.count : max(add.count, 1); was.total = total; was.search = search
        if atEnd { t.scrollToEndOfDocument(nil) }
    }
}
