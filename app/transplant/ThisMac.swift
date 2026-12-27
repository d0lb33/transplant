// What this Mac needs before it can build a game, and what is missing. Nothing is installed or changed here.
// tests/ios/test_this_mac.py runs this file with made-up folders.
import AppKit

struct Need: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case tools, daisy, xcode, metal, steam, room }
    enum State: Sendable { case good, missing, note }        // note: only some games or settings want it
    enum Action: Equatable, Sendable { case page(String, URL), open(String, URL) }       // a button: its words, and what it opens
    var kind: Kind, title: String, detail: String, state: State, action: Action? = nil
    var id: String { kind.rawValue }
}

/// Where things are looked for. A test gives folders of its own.
struct MacPlaces: Sendable {
    var checkout = Bundle.main.object(forInfoDictionaryKey: "TransplantCheckout") as? String ?? ""
    var applications = ["/Applications", NSHomeDirectory() + "/Applications"]
    var selected: String? = MacPlaces.output("/usr/bin/xcode-select", ["-p"])       // says where, and never asks to install anything
    var others: [String] = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: "com.apple.dt.Xcode").map(\.path)
    var steam = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.valvesoftware.steam")
    var steamOpen = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.valvesoftware.steam").isEmpty
    var room: Int64?

    init() {
        let v = try? URL(fileURLWithPath: checkout.isEmpty ? NSHomeDirectory() : checkout).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        room = v?.volumeAvailableCapacityForImportantUsage
    }

    var python: String? {
        applications.map { $0 + "/DAISY.app/Contents/Resources/py/arm64/bin/python3" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    /// The Developer folder of a whole Xcode: the selected one, else any that is installed. Apple's command line tools alone cannot
    /// build an app, and stay selected when Xcode is installed after them.
    var developer: String? {
        ([selected].compactMap { $0 } + (applications.map { $0 + "/Xcode.app" } + others).map { $0 + "/Contents/Developer" })
            .first { FileManager.default.isExecutableFile(atPath: $0 + "/usr/bin/xcodebuild") }
    }

    /// The first line that a program prints, or nil if it fails.
    static func output(_ path: String, _ arguments: [String], developer: String? = nil) -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path); p.arguments = arguments
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        if let developer { p.environment = ProcessInfo.processInfo.environment.merging(["DEVELOPER_DIR": developer]) { $1 } }
        let ended = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in ended.signal() }
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        ended.wait()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? "" : nil
    }

    func needs() -> [Need] {
        func page(_ words: String, _ s: String) -> Need.Action { .page(words, URL(string: s)!) }
        var all = [Need]()
        if !FileManager.default.fileExists(atPath: checkout + "/tools/port_setup.py") {
            all.append(.init(kind: .tools, title: "Transplant's folder", detail: "The folder this app was made in has moved. Put it back at \(checkout), or run app/transplant/build.sh in its new place", state: .missing))
        }
        all.append(python != nil ? .init(kind: .daisy, title: "DAISY", detail: "Its tools turn Windows programs into Mac and iPhone ones", state: .good)
            : .init(kind: .daisy, title: "DAISY", detail: "A free app whose tools Transplant uses. Download it and move it to Applications", state: .missing,
                    action: page("Get DAISY", "https://github.com/nullmoth/daisy/releases/latest")))
        all += xcode(page)
        if let steam, !steamOpen {
            all.append(.init(kind: .steam, title: "Steam", detail: "Open it and sign in before you build a Steam game, so it can confirm that you own it", state: .note, action: .open("Open Steam", steam)))
        } else {
            all.append(steam != nil ? .init(kind: .steam, title: "Steam", detail: "Open. It confirms that you own a Steam game when you build it", state: .good)
                : .init(kind: .steam, title: "Steam", detail: "Only for Steam games: it confirms that you own them when you build", state: .note, action: page("Get Steam", "https://store.steampowered.com/about/")))
        }
        if let room {
            let free = room.formatted(.byteCount(style: .file))
            all.append(.init(kind: .room, title: "Free space", detail: room < 50_000_000_000 ? "\(free) free. A large game can need more than that to build" : "\(free) free", state: room < 50_000_000_000 ? .note : .good))
        }
        return all
    }

    private func xcode(_ page: (String, String) -> Need.Action) -> [Need] {
        guard let developer else {
            return [.init(kind: .xcode, title: "Xcode", detail: "Apple's free app for making apps. It is a large download, and you need to open it once", state: .missing, action: page("Get Xcode", "https://apps.apple.com/app/xcode/id497799835"))]
        }
        let tool = developer + "/usr/bin/xcodebuild", app = URL(fileURLWithPath: developer).deletingLastPathComponent().deletingLastPathComponent()
        if Self.output(tool, ["-license", "check"], developer: developer) == nil || Self.output(tool, ["-checkFirstLaunchStatus"], developer: developer) == nil {
            return [.init(kind: .xcode, title: "Xcode", detail: "Installed, but not set up. Open it once, agree to its license and let it finish installing", state: .missing, action: .open("Open Xcode", app))]
        }
        let good = Need(kind: .xcode, title: "Xcode", detail: "\(Self.output(tool, ["-version"], developer: developer) ?? "Installed"), ready to use", state: .good)
        if Self.output("/usr/bin/xcrun", ["metal", "--version"], developer: developer) != nil { return [good] }
        return [good, .init(kind: .metal, title: "Metal Toolchain", detail: "For preparing a game's graphics ahead of time. In Xcode, choose Settings > Components and get it there", state: .note, action: .open("Open Xcode", app))]
    }
}
