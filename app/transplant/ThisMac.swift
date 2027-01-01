// What this Mac needs before it can build a game, and what is missing. Nothing is installed or changed here.
// tests/ios/test_this_mac.py runs this file with made-up folders.
import AppKit

struct Need: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case xcode, metal, ios, steam, rosetta, room }
    enum State: Sendable { case good, missing, note }        // note: only some games or settings want it
    enum Action: Equatable, Sendable { case page(String, URL), open(String, URL) }       // a button: its words, and what it opens
    var kind: Kind, title: String, detail: String, state: State, action: Action? = nil
    var id: String { kind.rawValue }
}

/// Where things are looked for. A test gives folders of its own.
struct MacPlaces: Sendable {
    var home = Places.now.home
    var rosetta = FileManager.default.fileExists(atPath: "/Library/Apple/usr/libexec/oah/libRosettaRuntime")
    var applications = ["/Applications", NSHomeDirectory() + "/Applications"]
    var selected: String? = MacPlaces.output("/usr/bin/xcode-select", ["-p"])       // says where, and never asks to install anything
    var others: [String] = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: "com.apple.dt.Xcode").map(\.path)
    var steam = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.valvesoftware.steam")
    var steamOpen = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.valvesoftware.steam").isEmpty
    var room: Int64?

    init() {
        var at = URL(fileURLWithPath: home.isEmpty ? NSHomeDirectory() : home)
        while at.path != "/", !FileManager.default.fileExists(atPath: at.path) { at.deleteLastPathComponent() }     // it is made with the first game
        let v = try? at.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        room = v?.volumeAvailableCapacityForImportantUsage
    }

    /// The Developer folder of a whole Xcode: the selected one, else any that is installed. Apple's command line tools alone cannot
    /// build an app, and stay selected when Xcode is installed after them.
    var developer: String? {
        ([selected].compactMap { $0 } + (applications.map { $0 + "/Xcode.app" } + others).map { $0 + "/Contents/Developer" })
            .first { FileManager.default.isExecutableFile(atPath: $0 + "/usr/bin/xcodebuild") }
    }

    /// The first line that a program prints, or the first that begins with some words. nil if it fails or has none of those.
    static func output(_ path: String, _ arguments: [String], developer: String? = nil, has: String = "") -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path); p.arguments = arguments
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        if let developer { p.environment = ProcessInfo.processInfo.environment.merging(["DEVELOPER_DIR": developer]) { $1 } }
        let ended = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in ended.signal() }
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        ended.wait()
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        return p.terminationStatus != 0 ? nil : has.isEmpty ? lines.first ?? "" : lines.first { $0.hasPrefix(has) }
    }

    func needs() -> [Need] {
        func page(_ words: String, _ s: String) -> Need.Action { .page(words, URL(string: s)!) }
        var all = [Need]()
        all += xcode(page)
        if let steam, !steamOpen {
            all.append(.init(kind: .steam, title: "Steam", detail: "Open it and sign in before you build a Steam game, so it can confirm that you own it", state: .note, action: .open("Open Steam", steam)))
        } else {
            all.append(steam != nil ? .init(kind: .steam, title: "Steam", detail: "Open. It confirms that you own a Steam game when you build it", state: .good)
                : .init(kind: .steam, title: "Steam", detail: "Only for Steam games: it confirms that you own them when you build", state: .note, action: page("Get Steam", "https://store.steampowered.com/about/")))
        }
        if !rosetta {       // Microsoft's shader tools are Intel programs
            all.append(.init(kind: .rosetta, title: "Rosetta", detail: "Only for some newer games, with DirectX 12. It is free from Apple, and lets a Mac run programs made for Intel Macs", state: .note,
                             action: page("How to Get It", "https://support.apple.com/102527")))
        }
        if let room {
            let free = room.formatted(.byteCount(style: .file))
            all.append(.init(kind: .room, title: "Free space", detail: room < 50_000_000_000 ? "\(free) free. A large game can need more than that to build" : "\(free) free", state: room < 50_000_000_000 ? .note : .good))
        }
        return all
    }

    private func xcode(_ page: (String, String) -> Need.Action) -> [Need] {
        guard let developer else {
            return [.init(kind: .xcode, title: "Xcode", detail: "Free from Apple, in the App Store. It is a large download. Open it once when it is there", state: .missing, action: page("Get Xcode", "https://apps.apple.com/app/xcode/id497799835"))]
        }
        let tool = developer + "/usr/bin/xcodebuild", app = URL(fileURLWithPath: developer).deletingLastPathComponent().deletingLastPathComponent()
        if Self.output(tool, ["-license", "check"], developer: developer) == nil || Self.output(tool, ["-checkFirstLaunchStatus"], developer: developer) == nil {
            return [.init(kind: .xcode, title: "Xcode", detail: "Almost there. Open it once, agree to its license and let it finish installing", state: .missing, action: .open("Open Xcode", app))]
        }
        let good = Need(kind: .xcode, title: "Xcode", detail: "\(Self.output(tool, ["-version"], developer: developer) ?? "Installed"), ready to use", state: .good)
        var all = [good]
        if Self.output("/usr/bin/xcrun", ["metal", "--version"], developer: developer) == nil {
            all.append(.init(kind: .metal, title: "Metal Toolchain", detail: "For preparing a game's graphics ahead of time. In Xcode, choose Settings > Components and get it there", state: .note, action: .open("Open Xcode", app)))
        }
        if Self.output(developer + "/usr/bin/simctl", ["list", "runtimes", "iOS", "available"], developer: developer, has: "iOS ") == nil {       // xcodebuild makes no app for a device without it
            all.append(.init(kind: .ios, title: "iOS for Xcode", detail: "Only for playing on an iPhone or iPad. In Xcode, choose Settings > Components and get iOS there", state: .note, action: .open("Open Xcode", app)))
        }
        return all
    }
}
