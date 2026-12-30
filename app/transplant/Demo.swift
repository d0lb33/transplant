// Made-up games for pictures and for trying the app (TRANSPLANT_DEMO=1). Nothing here is read from, or written to, a real game.
import Network
import SwiftUI

@MainActor enum Demo {
    nonisolated static let on = ProcessInfo.processInfo.environment["TRANSPLANT_DEMO"] != nil
    private static let home = FileManager.default.temporaryDirectory.appending(path: "Transplant Demo \(ProcessInfo.processInfo.processIdentifier)")

    static let ending = Ending(title: "The game stopped by itself", detail: "It ran for 4 minutes and then closed without an error of its own.",
                               advice: "Try again with the launch option -nointro", said: "Could not open movies/intro.bik", when: "2026-01-01 12:00")

    static func finished(_ target: String, _ title: String, gigabytes: Double = 1.3) -> Finished {
        let name = title.filter { $0.isLetter || $0.isNumber }, there = home.path + "/"
        return Finished(app: target == "mac" ? there + name + ".app" : "", ipa: target == "iphone" ? there + name + "-3.ipa" : "", zip: there + name + "-files.zip",
                        steam: "No Steam", added: ["d3dx9_43.dll"], zipBytes: Int64(gigabytes * 1e9), gameFiles: "blocks",
                        package: target == "library" ? there + title + ".transplant" : nil, packageBytes: 48_300_000, packageID: "demo." + name, packageVersion: "")
    }

    static var failing = "", step = 120        // a game whose build fails, and the milliseconds of each step
    static func build(_ port: Port) async {
        for i in 0...50 where port.building {
            port.fraction = Double(i) / 50
            port.step = i < 12 ? nil : i < 40 ? Step(done: Int64(i * 9), total: 360, left: i < 15 ? nil : (40 - i) * 10, unit: "count") : Step(done: Int64(i - 40) * 420_000_000, total: 4_200_000_000, left: i < 43 ? nil : (50 - i) * 20)
            port.words = i >= 40 && i < 50 ? "Compressing the game files" : i < 12 ? "Translated engine\(i).dll" : i < 40 ? "Compiling and reusing game code" : "Building the app"
            port.log.append("[\(i)] \(port.words)")
            try? await Task.sleep(for: .milliseconds(step))
        }
    }

    static func port(_ title: String, bits: Int = 32, engine: String = "", gigabytes: Double = 4.2, launcher: Bool = false, lacks: Bool = false) -> Port {
        func file(_ name: String, _ on: Bool = true, own: Bool = false) -> GameFile { GameFile(name: name, path: name, bytes: 900_000, on: on, askedBy: on ? ["game.exe"] : [], own: own) }
        let lacking = Scan.Lacking(name: "d3dx9_43.dll", product: "DirectX End-User Runtimes (June 2010)", askedBy: ["game.exe"], source: lacks ? "" : "DAISY")
        let programs = [Scan.Program(exe: "game.exe", why: "", opens: nil, launcher: false, problem: ""), Scan.Program(exe: "setup.exe", why: "", opens: nil, launcher: false, problem: "")]
            + (launcher ? [Scan.Program(exe: "Launcher.exe", why: "", opens: ["game.exe"], launcher: true, problem: "")] : [])
        let place = home.appending(path: title.replacing("/", with: "-"))
        let scan = Scan(runtime: .init(needs: [lacking], missing: [], absent: []), folder: "/Games/" + title, title: title, bits: bits, engine: engine, bytes: Int64(gigabytes * 1e9), count: 1200, exe: "game.exe",
                        programs: programs, groups: [FileGroup(id: "game", title: "Game libraries", detail: "The program asks for these when it starts", files: [file("engine.dll"), file("physics.dll"), file("sound.dll", own: true)]),
                                                     FileGroup(id: "tools", title: "Tools", detail: "Not part of playing the game", files: [file("editor.dll", false), file("crashreport.dll", false)])],
                        stop: "", notes: [], preset: "", steam: .init(files: [file("steam_api.dll")], appID: 0, choices: ["none": "", "account": "", "game": ""]),
                        suggested: .init(steam: "none", launch: "", touch: "xinput", menuEscape: false, launcher: launcher ? "Launcher.exe" : nil, libraries: nil), port: place.path, launcher: nil, launcherFiles: nil)
        return Port(demo: scan, settings: Port.first(scan), place: place)
    }

    /// A 64-bit program with several games in it, of which one is not in the folder.
    static func collection() -> Port {
        let p = port("Lantern Trilogy", bits: 64, gigabytes: 31.4)
        func file(_ path: String, _ mb: Int64, _ why: String, reason: String = "name", from: String = "", on: Bool = true, fixed: Bool = false, auto: Bool = false, parts: [String] = [], product: String = "", source: String = "") -> Libraries.File {
            .init(path: path, name: (path as NSString).lastPathComponent, bytes: mb * 1_000_000, on: on, fixed: fixed, auto: auto, reason: reason, why: why, askedBy: from.isEmpty ? [] : [from], parts: parts, product: product, source: source)
        }
        let one = "lantern1/lantern1.dll", two = "lantern2/lantern2.dll"
        p.scan.runtime = .init(needs: [], missing: [], absent: [])
        p.scan.libraries = .init(programBytes: 210_000_000, files: [
            file("bin/network.dll", 14, "game.exe needs it to start", reason: "import", from: "game.exe", fixed: true, auto: true),
            file("concrt140.dll", 1, "network.dll needs it to start", reason: "import", from: "network.dll", fixed: true, product: "Visual C++ 2015-2022 Redistributable (x64)", source: "Redist/vc_redist.x64.exe"),
            file("engine/physics.dll", 26, "game.exe asks for it while the game runs", reason: "delay", from: "game.exe"),
            file("engine/physicscooking.dll", 4, "It is kept with physics.dll, which the game uses", reason: "set", from: "physics.dll"),
            file(one, 118, "game.exe opens it by name", from: "game.exe", parts: [one]),
            file("lantern1/reverb.dll", 6, "lantern1.dll opens it by name", from: "lantern1.dll", parts: [one]),
            file(two, 163, "game.exe opens it by name", from: "game.exe", parts: [two]),
            file("bin/steam_api64.dll", 1, "Transplant answers for Steam. The Steam choice decides about it", reason: "steam", on: false, fixed: true),
            file("web/libcef.dll", 600, "Part of a web browser, which writes code while it runs. That cannot be translated", reason: "browser", on: false, fixed: true),
            file("tools/leveleditor.dll", 31, "Nothing that is included mentions it", reason: "", on: false),
        ], parts: [.init(path: one, title: "Lantern", bytes: 124_000_000), .init(path: two, title: "Lantern II: The Long Night", bytes: 163_000_000)], absentParts: ["Lantern III"])
        p.settings.libraries = [:]
        return p
    }

    static let cache = BuildCache.Usage(bytes: 33_200_000_000, limit: 60_000_000_000, chosen: false, free: 214_000_000_000, games: [
        .init(title: "Station Nine", folder: "a", bytes: 12_000_000_000), .init(title: "The Long Orchard", folder: "b", bytes: 7_000_000_000), .init(title: "Harbor Lights", folder: "c", bytes: 3_000_000_000)],
        other: 9_600_000_000, unlisted: [])
    static let space: Space = {
        let there = home
        func game(_ title: String, _ parts: [(String, Double, Int)]) -> Space.Game { .init(folder: there.appending(path: title).path, parts: parts.map { .init(kind: $0.0, path: "/tmp", bytes: Int64($0.1 * 1e9), count: $0.2) }) }
        return Space(games: [
            game("Station Nine", [("files", 11.6, 1), ("zips", 14.6, 2), ("mac", 5.2, 1), ("device", 3.1, 1), ("cache", 12.9, 1), ("shaders", 0.6, 1), ("settings", 0.02, 1)]),
            game("The Long Orchard", [("files", 6.1, 1), ("zips", 3.9, 1), ("device", 2.2, 1), ("cache", 7.5, 1), ("shaders", 0.3, 1)]),
            game("Harbor Lights", [("files", 2.4, 1), ("zips", 1.3, 1), ("mac", 1.9, 1), ("cache", 3.2, 1)]),
            game("Paper Kingdoms", [("files", 1.8, 1), ("mac", 0.8, 1)]), game("Copper Canyon", [("files", 4.2, 1)])],
            shared: [.init(kind: "old", path: "/tmp", bytes: 9_600_000_000, count: 1), .init(kind: "tools", path: "/tmp", bytes: 3_700_000_000, count: 1), .init(kind: "phone", path: "/tmp", bytes: 680_000_000, count: 1)],
            cache: cache, free: 214_000_000_000, size: 994_000_000_000)
    }()
    /// One game for each thing it can say.
    static func forecasts(_ p: Port) -> [String: Forecast] {
        func f(_ state: String, _ kept: Int, _ why: String, _ seconds: Int) -> Forecast { .init(state: state, kept: kept, parts: 960, why: why, changed: false, seconds: seconds, adds: 0) }
        let all: [String: Forecast] = ["Harbor Lights": f("ready", 960, "", 95), "The Long Orchard": f("functions", 960, "translator", 420), "Station Nine": f("all", 0, "translator", 3900), "Paper Kingdoms": f("some", 610, "stopped", 900)]
        return all[p.settings.title].map { one in Dictionary(uniqueKeysWithValues: p.targets.map { ($0, one) }) } ?? [:]
    }

    static func nearby(sending: Bool = false, pairing: Bool = false) {
        let there = NWEndpoint.hostPort(host: "127.0.0.1", port: 9), ipad = Device(id: "a", name: "Living Room iPad", model: "iPad", key: Data())
        var job = Nearby.Job(device: ipad, title: "The Long Orchard")
        job.name = "TheLongOrchard-files.zip"; job.phase = .sending; job.done = 1_530_000_000; job.total = 3_900_000_000; job.rate = 38e6
        var runs = Runs(made: 3, starter: 1, shell: "")
        if sending { runs.made = 4 }
        Nearby.shared.show(runs: runs, on: ipad)
        Nearby.shared.show(stock: Stock(free: 83_400_000_000, size: 256_000_000_000), of: ipad)
        Nearby.shared.show([ipad], new: [.init(id: "b", name: "iPhone 4F2A", endpoint: there)], here: ["a": there], job: sending ? job : nil,
                           pairing: pairing ? .init(name: "iPhone 4F2A", number: "482913") : nil)
    }

    /// One in each state, some with a picture of their own.
    static func ports() -> [Port] {
        let harbor = port("Harbor Lights", engine: "Unity", gigabytes: 2.4), copper = port("Copper Canyon", launcher: true), moth = port("Moth & Lantern", gigabytes: 0.9)
        let rally = port("Rally Dust 98", gigabytes: 0.7), nine = port("Station Nine", bits: 64, engine: "Unity", gigabytes: 11.6)
        let orchard = port("The Long Orchard", gigabytes: 6.1), tide = port("Tidebreaker", gigabytes: 8.8, lacks: true), paper = port("Paper Kingdoms", gigabytes: 1.8)
        for (p, k) in [(harbor, 0), (nine, 1), (orchard, 2)] {
            let art = ImageRenderer(content: Painting(title: p.settings.title, kind: k).frame(width: 600, height: 900))
            p.setCover(art.nsImage?.tiffRepresentation)
        }
        harbor.finish(finished("mac", "Harbor Lights")); paper.finish(finished("mac", "Paper Kingdoms")); paper.phase = .idle
        nine.finish(finished("iphone", "Station Nine", gigabytes: 7.4))
        orchard.finish(finished("library", "The Long Orchard", gigabytes: 3.9)); orchard.target = "library"
        moth.phase = .building; moth.fraction = 0.46; moth.words = "Compiled 168 of 360 parts"
        moth.log = (1...60).map { "\($0)/360 compiled m_engine_\($0).c" }
        rally.phase = .failed("Could not translate physics.dll. Switch it off if the game can do without it, then build again")
        let day = Date.now.addingTimeInterval(-86_400), split = SaveSync.State(kind: .split, peer: "a", name: "Living Room iPad", mine: .init(files: 14, bytes: 2_600_000, at: day, on: "This Mac"), theirs: .init(files: 12, bytes: 2_400_000, at: .now, on: "Living Room iPad"))
        SaveSync.shared.show(["demo.TheLongOrchard": split], linked: ["a"], here: ["demo.TheLongOrchard"])
        tide.showAway("Game Drive")
        nearby()
        Nearby.shared.showLog(Nearby.shared.devices[0], (0..<220).map { String(format: "[%8.3f] perf: 60.0 fps, frame %.1f ms, GPU %.1f ms, processor %.1f ms", Double($0) * 1.02, 16.6, 6 + Double($0 % 7) * 0.4, 9 + Double($0 % 5) * 0.3) })
        return [copper, harbor, collection(), moth, paper, rally, nine, orchard, tide]
    }

    /// Stands in for a picture that someone chose.
    struct Painting: View {
        var title: String, kind: Int
        var body: some View {
            let sky: [Color] = [[Color(hue: 0.62, saturation: 0.7, brightness: 0.35), Color(hue: 0.05, saturation: 0.65, brightness: 0.98)],
                                [Color(hue: 0.72, saturation: 0.8, brightness: 0.18), Color(hue: 0.80, saturation: 0.65, brightness: 0.75)],
                                [Color(hue: 0.13, saturation: 0.75, brightness: 1), Color(hue: 0.11, saturation: 0.85, brightness: 0.95)]][kind]
            ZStack(alignment: kind == 1 ? .top : .bottom) {
                LinearGradient(colors: sky, startPoint: .top, endPoint: .bottom)
                Canvas { c, s in
                    c.fill(Path(ellipseIn: CGRect(x: 170, y: 330, width: 260, height: 260)), with: .linearGradient(Gradient(colors: [.white.opacity(0.95), sky[1]]), startPoint: CGPoint(x: 0, y: 330), endPoint: CGPoint(x: 0, y: 600)))
                    if kind == 1 { c.stroke(Path(ellipseIn: CGRect(x: 60, y: 410, width: 480, height: 90)), with: .color(.white.opacity(0.8)), lineWidth: 10) }
                    for i in 0..<4 {
                        let y = 560 + CGFloat(i) * 85
                        c.fill(Path { p in
                            p.move(to: CGPoint(x: 0, y: s.height))
                            for x in stride(from: 0.0, through: 600, by: 10) { p.addLine(to: CGPoint(x: x, y: y + 34 * sin(x / (70 + 22 * Double(i)) + Double(i * 2 + kind)))) }
                            p.addLine(to: CGPoint(x: 600, y: s.height)); p.closeSubpath()
                        }, with: .color(Color(hue: [0.62, 0.74, 0.30][kind], saturation: 0.7, brightness: 0.5 - 0.11 * Double(i))))
                    }
                }
                Text(title.uppercased()).font(.system(size: 62, weight: .heavy, design: .serif)).multilineTextAlignment(.center)
                    .foregroundStyle(kind == 2 ? Color(hue: 0.13, saturation: 0.3, brightness: 1) : .white).padding(44)
            }
        }
    }
}
