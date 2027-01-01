// Only in a test build (build.sh --test): opens a game, tries the choices, builds, and writes pictures of its own window.
//   SNAPSHOT_CONFIG=1 with SNAPSHOT_GAME set to a synthetic 64-bit game with steam_api64.dll
//   SNAPSHOT_FILE_SET=<file> with SNAPSHOT_GAME set to a made-up 32-bit or 64-bit game: the Steam choices, and adding that file
//   TRANSPLANT_HOME=<empty folder> SNAPSHOT_DIR=<folder> SNAPSHOT_GAME=<game folder> [SNAPSHOT_BUILD=mac|iphone] [SNAPSHOT_LAUNCHER=1]
//   TRANSPLANT_HOME=<folder> SNAPSHOT_DIR=<folder> SNAPSHOT_OUTSIDE=<seconds to follow builds that something else starts>
//   TRANSPLANT_DEMO=1 SNAPSHOT_DIR=<folder> SNAPSHOT_TOUR=1      every view with made-up games, light and dark, small and large
//   With SNAPSHOT_TOUR, SNAPSHOT_ONLY=library,ready: only these pictures
//   With SNAPSHOT_GAME, SNAPSHOT_COVER=<picture>: only checks when a cover was chosen, which decides whose a device and the Mac keep
//   TRANSPLANT_HOME=<folder with a made-up game> SNAPSHOT_MOVE=<folder>: moves its files there and back
//   TRANSPLANT_HOME=<folder> TRANSPLANT_DEVICES=<file> TRANSPLANT_SYNC=<folder> TRANSPLANT_CONTAINERS=<folder> SNAPSHOT_SYNC=<file>
//       with made-up games: does what each new line of the file says, and says what syncing shows for the first game
//   TRANSPLANT_CONTAINERS=<folder> SNAPSHOT_MODS=<app with a made-up game> SNAPSHOT_DIR=<folder with a.zip, b.zip and other.zip>: its mods, as the sheet has them
//   TRANSPLANT_DEMO=1 SNAPSHOT_QUEUE=1: made-up builds one after another, as the queue has them (tests/ios/queue.sh)
//   SNAPSHOT_UPDATE=<file>, in an app made with TRANSPLANT_BUILD and TRANSPLANT_FEED: updates itself as the sheet does, after a window was closed. Says each step in the file
//   SNAPSHOT_OPEN=<port folder of a built Mac game>: opens it as the Open button does, or says what is in the way (tests/ios/mac_files.sh)
import AppKit
import SwiftUI
import Network

@MainActor enum Snapshot {
    static func run(_ library: Library) async {
        let env = ProcessInfo.processInfo.environment
        if let dir = env["SNAPSHOT_DIR"], env["SNAPSHOT_TOUR"] != nil, Demo.on { await tour(library, dir) }
        if env["SNAPSHOT_QUEUE"] != nil, Demo.on { await queue(library) }
        if let app = env["SNAPSHOT_MODS"], let dir = env["SNAPSHOT_DIR"] { await mods(URL(fileURLWithPath: app), dir) }
        if let at = env["SNAPSHOT_OPEN"] {
            guard let port = Port(saved: URL(fileURLWithPath: at)) else { print("FAILED: no game there"); exit(1) }
            if let why = port.macFiles.trouble { print("\(why.title). \(why.text)"); exit(0) }
            await port.open(); print("opened \(port.playing) \(port.problem)"); exit(0)
        }
        if let to = env["SNAPSHOT_MOVE"] { await move(library, to) }
        if let file = env["SNAPSHOT_UPDATE"] { await update(library, file) }
        if let file = env["SNAPSHOT_SYNC"] { await sync(library, file) }
        guard let dir = env["SNAPSHOT_DIR"], let game = env["SNAPSHOT_GAME"] ?? env["SNAPSHOT_OUTSIDE"] else { return }
        func shot(_ name: String) async {
            try? await Task.sleep(for: .milliseconds(700))
            guard let view = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })?.contentView?.superview,
                  let map = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { print("no window for \(name)"); return }
            view.cacheDisplay(in: view.bounds, to: map)
            try? map.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }
        if let seconds = env["SNAPSHOT_OUTSIDE"].flatMap(Int.init) {   // says every half second what the list shows, for builds started elsewhere
            var last = ""
            for _ in 0..<seconds * 2 {
                let now = library.ports.map { "\($0.title) for \($0.target): \($0.phase), outside \($0.outside != nil), \($0.words), \($0.log.count) lines, last \($0.log.last ?? "")" }.joined(separator: "\n")
                if now != last { last = now; print(now, terminator: "\n\n"); fflush(stdout); await shot("outside-\(library.ports.first?.outside != nil ? "building" : "over")") }
                try? await Task.sleep(for: .milliseconds(500))
            }
            exit(0)
        }
        await shot("1-empty")
        let adding = Task { await library.add(URL(fileURLWithPath: game)) }
        await shot("2-looking")
        await adding.value
        guard let port = library.selected else { print("FAILED \(library.problem ?? "")"); exit(1) }
        await shot("3-found")
        if port.isMacGame {
            guard port.targets == ["library"], port.target == "library", port.canBuild, !port.canMove else { exit(1) }
            await port.build()
            await shot("9-finished")
            guard let saved = Port(saved: port.place), saved.isMacGame, saved.settings == port.settings,
                  saved.parcels.count == 1, let game = saved.parcels.first, game.kind == .game,
                  game.file.pathExtension == "transplant", game.version.hasSuffix("-mac2") else {
                print("FAILED Mac library package: \(port.phase) \(port.problem)")
                exit(1)
            }
            print("Mac library package: \(game.file.path)")
            exit(0)
        }
        if let file = env["SNAPSHOT_FILE_SET"].map(URL.init(fileURLWithPath:)) {
            guard port.place.path.hasPrefix(dir + "/") else { exit(1) }
            var good = true
            func now(_ what: String, _ ok: Bool) { good = good && ok; print("\(ok ? "ok" : "FAILED") \(what): set '\(port.activeSet)', Steam \(port.steamMode), sets \(port.customSets.map(port.setTitle)) \(port.setError) \(port.problem)") }
            func sheet(_ view: some View, _ name: String) async {
                let window = NSWindow(contentViewController: NSHostingController(rootView: view))
                window.orderFront(nil)
                try? await Task.sleep(for: .seconds(1.5))
                try? drawn(window)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
                window.close()
            }
            NSApp.windows.first { $0.isVisible }?.setContentSize(NSSize(width: 1020, height: 1000))
            await shot("a-first")
            for _ in 0..<3 { await port.chooseSteam("game"); await port.chooseSteam("none") }
            now("three times there and back", port.original && port.steamMode == "none" && port.customSets.isEmpty && (port.fileSet?.names.count ?? 0) <= 1)
            await port.chooseSteam("game"); now("the game's own files", !port.customized && port.steamMode == "game"); await shot("a-own")
            await port.chooseSteam("none")
            let what = await Incoming.look(file, for: port)
            print("places: \(what.spots.map(\.title))")
            await sheet(PlaceSheet(what: what, add: { _ in }, cancel: {}), "a-place")
            await port.changeSet("import", file.path, path: what.spots[0].path); now("added", port.customized && port.customSets.count == 1 && port.fileSet?.problem == "")
            await port.changeSet("rename", "With mods"); now("renamed", port.customSets.map(port.setTitle) == ["With mods"]); await shot("a-added")
            await sheet(FileSetEditor(port: port), "a-files")
            await port.chooseSteam("game"); now("Steam of the set", port.customized && port.steamMode == "game" && port.settings.steam == "none")
            now("opened again", Port(saved: port.place).map { $0.customized && $0.steamMode == "game" && $0.customSets.map($0.setTitle) == ["With mods"] } == true)
            await port.changeSet("use"); now("only the game's files", !port.customized && port.steamMode == "none" && port.canBuild)
            await port.changeSet("use", port.customSets[0]); await port.changeSet("delete"); now("deleted", !port.customized && port.customSets.isEmpty)
            port.phase = .building; port.fraction = 0.84; port.words = "Compressing the game files"
            port.step = Step(done: 24_400_000_000, total: 40_400_000_000, left: 170); await shot("a-step")
            port.fraction = 0.02; port.words = "Checking the saved parts"
            port.step = Step(done: 2270, total: 4990, left: 324, unit: "count"); now("a count", port.step?.words == "2,270 of 4,990, about 5 min left"); await shot("a-count")
            now("a share", Step(done: 43, total: 100, left: 9000, unit: "percent").words == "43%, about 2.5 hours left")
            exit(good ? 0 : 1)
        }
        if env["SNAPSHOT_CONFIG"] != nil {
            guard port.scan.bits == 64, port.original, port.place.path.hasPrefix(dir + "/") else { exit(1) }
            NSApp.windows.first { $0.isVisible }?.setContentSize(NSSize(width: 1020, height: 940))
            await port.chooseSteam("game")
            await shot("steam-files")
            guard !port.original, port.steamMode == "game", port.fileSet?.plan != nil,
                  let saved = Port(saved: port.place), saved.steamMode == "game", saved.activeSet == port.activeSet,
                  let snapshot = port.history.first else {
                print("File set failed", port.problem, port.setError, port.buildProblem); exit(1)
            }
            await port.configure(restore: snapshot)
            guard port.original, port.steamMode == "none", port.problem.isEmpty else { exit(1) }
            let host = NSHostingController(rootView: FileSetEditor(port: port))
            let sheet = NSWindow(contentViewController: host)
            sheet.orderFront(nil)
            try? await Task.sleep(for: .seconds(1))
            if let view = sheet.contentView, let map = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: map)
                try? map.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/files.png"))
            }
            guard port.original, port.fileSet?.modules.contains("steam_api64.dll") == true else { exit(1) }
            let next = URL(fileURLWithPath: dir).appending(path: "newer")
            do {
                try FileManager.default.createDirectory(at: next, withIntermediateDirectories: false)
                for file in ["scan.json", "port.json"] {
                    try FileManager.default.copyItem(at: port.place.appending(path: file), to: next.appending(path: file))
                }
                try Data(#"{"schemaVersion":99}"#.utf8).write(to: next.appending(path: "variants64.json"))
            } catch { print(error); exit(1) }
            guard let future = Port(saved: next), !future.readOnly.isEmpty, !future.canBuild, !future.canMove else { exit(1) }
            print("Configuration passed: direct selection, reopen, restore, browse Original, future schema read-only")
            exit(0)
        }
        if let picture = env["SNAPSHOT_COVER"].flatMap({ try? Data(contentsOf: URL(fileURLWithPath: $0)) }) {    // when a cover was chosen, as devices are told
            var last: Int64 = 0
            func now(_ what: String, _ good: Bool) { print("\(good ? "ok" : "FAILED") \(what): \(port.coverAt), a picture: \(port.cover != nil) \(port.problem)"); last = port.coverAt }
            now("nothing yet", port.coverAt == 0 && port.coverData == nil)
            port.setCover(picture); now("chosen", port.coverAt > 0 && port.coverData != nil)
            port.setCover(picture); now("chosen again", port.coverAt > last)
            port.removeCover(); now("taken away", port.coverAt < 0 && port.coverAt.magnitude >= last.magnitude && port.cover == nil)
            let at = Int64(last.magnitude) + 5000
            port.takeCover(picture, at: at); now("from a device", port.coverAt == at && port.cover != nil)
            port.lookForCover(); now("looked again", port.coverAt == at)
            port.takeCover(Data("no picture".utf8), at: at + 1); now("no picture from a device", port.coverAt == at && port.cover != nil)
            port.takeCover(nil, at: -at - 2); now("taken away on a device", port.coverAt == -at - 2 && port.cover == nil)
            port.takeCover(picture, at: at + 9)
            var before: Int64 = 0
            func called(_ what: String, _ name: String, _ good: Bool = true) { print("\(good && port.title == name ? "ok" : "FAILED") name \(what): \(port.title), \(port.named?.at ?? 0)"); before = port.named?.at ?? 0 }
            let first = port.settings.title
            called("never changed", first, port.named == nil)
            library.rename(port, "  A Better\nName "); called("changed", "A Better Name", port.named!.at > 0 && port.settings.title == first && port.renamed)
            library.rename(port, "A Better Name"); called("the same again", "A Better Name", port.named!.at == before)
            port.takeName(GameName(name: "Too Old", at: before - 1)); called("an older one from a device", "A Better Name")
            port.takeName(GameName(name: "From the Phone", at: before + 5)); called("a later one from a device", "From the Phone", port.named!.at == before + 5)
            called("after opening again", Library().ports.first { $0.place == port.place }?.title ?? "none")
            library.rename(port, " "); called("emptied", first, !port.renamed && port.named!.at > before)
            let again = Library(); now("kept", again.ports.first { $0.place == port.place }?.coverAt == at + 9)
            exit(0)
        }
        func tables(_ v: NSView) -> [NSTableView] { (v as? NSTableView).map { [$0] } ?? v.subviews.flatMap(tables) }
        func words(_ e: Any?, _ depth: Int = 0) -> [String] {
            guard depth < 12, let e = e as? NSAccessibilityProtocol else { return [] }
            return [e.accessibilityValue() as? String, e.accessibilityLabel()].compactMap { $0 }.filter { !$0.isEmpty }
                + (e.accessibilityChildren() ?? []).flatMap { words($0, depth + 1) }
        }
        for t in NSApp.windows.compactMap(\.contentView).flatMap(tables) {   // the sidebar's material hides it in a picture
            print("list: \(t.numberOfRows) rows, selected \(t.selectedRow), \(Set(words(t)).sorted()), frame \(t.frame)")
        }
        NSApp.windows.first { $0.isVisible }?.setContentSize(NSSize(width: 920, height: 1500))
        await shot("4-whole")
        func scrolls(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrolls) }
        let form = NSApp.windows.compactMap(\.contentView).flatMap(scrolls).max { $0.frame.width < $1.frame.width }
        if let form, let page = form.documentView { page.scroll(NSPoint(x: 0, y: page.isFlipped ? page.bounds.height : 0)) }
        port.settings.gameFiles = env["SNAPSHOT_FILES"] ?? "blocks"
        await shot("4-end")
        form?.documentView?.scroll(.zero)
        port.settings.steam = "account"; await shot("5-account")
        port.settings.steam = "game"; await shot("6-own-files")
        if env["SNAPSHOT_LAUNCHER"] != nil {
            func state(_ what: String) { print("\(what): starts with \(port.launcher), then \(port.settings.exe), files \(port.settings.launcherFiles ?? []), \(port.total) in all \(port.problem)") }
            port.settings.steam = "none"
            print("offer: \(String(describing: port.offer))")
            await port.look(program: "launcher.exe"); print("offer for the launcher itself: \(String(describing: port.offer))"); await shot("6-offer")
            await port.start(with: "launcher.exe"); state("set"); await shot("6-launcher")
            await port.look(program: "bin/child.exe"); state("another game")
            await port.look(skip: true); state("skipped"); await shot("6-skipped")
            await port.look(skip: false); state("not skipped")
        }
        if let art = env["SNAPSHOT_COVER"] { port.setCover(try? Data(contentsOf: URL(fileURLWithPath: art))); print("cover: \(port.cover != nil) \(port.problem)"); await shot("6-cover") }
        if let g = port.scan.groups.first(where: { $0.id == "tools" }) { port.set(g, true) }
        let named = port.settings.title
        port.settings.title = " "; try? await Task.sleep(for: .seconds(1)); await shot("7-problem")
        port.settings.title = named
        if let target = env["SNAPSHOT_BUILD"] {
            if port.scan.bits == 64 || port.scan.steam.choices[port.settings.steam] != "" { port.settings.steam = "none" }
            port.target = target
            let building = Task { _ = await port.build() }
            try? await Task.sleep(for: .seconds(2))
            await shot("8-building")
            await building.value
            await shot("9-finished")
            print("phase \(port.phase)")
            try? await Task.sleep(for: .seconds(2.5))      // it is not shown again as a build from outside
            print("later \(port.phase), outside \(port.outside != nil)")
            // SNAPSHOT_PAIR=<port>: pairs with an app on this Mac, whose number is agreed to there, and SNAPSHOT_SEND=<port file> sends
            if let p = env["SNAPSHOT_PAIR"].flatMap(NWEndpoint.Port.init) {
                library.sheet = .init(kind: .send, port: port)
                let near = Nearby.shared
                let pairing = Task { await near.pair(.init(id: "", name: "Simulator", endpoint: .hostPort(host: "127.0.0.1", port: p))) }
                while near.pairing != nil && near.pairing?.number == nil || near.pairing == nil && near.problem.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
                print("number \(near.pairing?.number ?? "none") \(near.problem)"); fflush(stdout)
                await shot("10-pairing"); near.same(true); await pairing.value
                print("devices \(near.devices.map(\.name)) \(near.problem)"); fflush(stdout)
                while !FileManager.default.fileExists(atPath: env["SNAPSHOT_SEND"] ?? "/") { try? await Task.sleep(for: .milliseconds(200)) }
                let to = (try? String(contentsOfFile: env["SNAPSHOT_SEND"] ?? "", encoding: .utf8)).flatMap { NWEndpoint.Port($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                if let to, let d = near.devices.first { await near.send(port.parcels, title: port.title, to: d, at: .hostPort(host: "127.0.0.1", port: to)) }
                if let d = near.devices.first {
                    try? await Task.sleep(for: .seconds(2))          // again, and to the device as Bonjour finds it
                    let began = Date.now; await near.send(port.parcels, title: port.title, to: d); print("again in \(Date.now.timeIntervalSince(began)) s: \(String(describing: near.job?.phase))")
                }
                print("found by Bonjour: to pair \(near.new.map(\.name)), paired \(near.here.keys.count) \(near.problem)")
                print("sent \(String(describing: near.job?.phase))"); await shot("11-sent")
            }
        }
        if let file = env["SNAPSHOT_ADD"] {
            print("missing: \(port.missing.map(\.name)), added: \(port.added.map(\.name))")
            await port.addMissing(from: URL(fileURLWithPath: file))
            print("after \(file): missing \(port.missing.map(\.name)), added \(port.added.map { $0.name + " from " + $0.source }) \(port.problem)"); await shot("9-added")
        }
        if env["SNAPSHOT_WHY"] != nil { await port.findOut(); print("ending: \(String(describing: port.ending)) \(port.problem)"); await shot("9-why") }
        if let zip = env["SNAPSHOT_EXPORT"] { print("exported: \(await port.export(to: URL(fileURLWithPath: zip))) \(port.problem)") }
        if env["SNAPSHOT_REMOVE"] != nil {
            let disk = FileManager.default, place = port.place.path
            func state(_ what: String) { print("\(what): listed \(library.ports.count), settings \(disk.fileExists(atPath: place + "/port.json")), on list \(disk.fileExists(atPath: place + "/scan.json")), game \(disk.fileExists(atPath: game + "/loader-test.exe"))") }
            port.settings.launch = "-kept"
            _ = await port.save(); state("before")
            await library.remove(port, trash: false); state("removed")
            await library.add(URL(fileURLWithPath: game)); try? await Task.sleep(for: .seconds(1)); state("added again")
            guard let again = library.selected else { print("FAILED"); exit(1) }
            print("launch options: \(again.settings.launch)")
            again.settings.launch = "-late"   // a save that is waiting must not bring the folder back
            await library.remove(again, trash: true); try? await Task.sleep(for: .seconds(1)); state("trashed")
        }
        try? await Task.sleep(for: .seconds(1))
        exit(0)
    }

    private static func mods(_ app: URL, _ dir: String) async -> Never {
        let list = ModList(app)
        func file(_ n: String) -> URL { URL(fileURLWithPath: dir + "/" + n) }
        func say(_ what: String) { print("\(what): on \(list.shown.mods.filter(\.on).map(\.name)), off \(list.shown.mods.filter { !$0.on }.map { $0.name + ($0.blocked.isEmpty ? "" : " blocked") }), clashes \(list.shown.mods.map(\.clashes)), \(list.shown.profile) of \(list.shown.profiles)\(list.problem.isEmpty ? "" : ", a problem")") }
        func mod(_ n: String) -> ModList.Mod { list.shown.mods.first { $0.name == n }! }
        await list.change(); say(list.state == .notOpened ? "not opened" : "first")
        if list.state == .notOpened { exit(0) }
        await list.add([file("a.zip"), file("b.zip"), file("other.zip")]); say("added")
        await list.set(mod("A"), true); await list.set(mod("B"), true); say("on")
        await list.move(mod("B"), by: -1); say("moved")
        await list.make("Second"); await list.set(mod("A"), false); say("a profile")
        await list.use("Default"); say("back")
        await list.add([file("nothing.zip")]); say("no file")
        await list.remove(mod("B")); await list.deleteProfile(); say("removed")
        exit(0)
    }

    /// The first game, which is made up, to this folder and back, as the page's buttons do it. Then one that is canceled.
    private static func move(_ library: Library, _ to: String) async -> Never {
        let port = library.ports[0], mover = Mover.shared, disk = FileManager.default
        func say(_ what: String) { print("\(what): \(port.status.rawValue), folder \(port.settings.folder), there \(disk.fileExists(atPath: port.settings.folder)), scan \(port.scan.folder == port.settings.folder), zips \(port.zipFiles.filter(disk.fileExists).count), away \(port.away ?? "no"), \(port.moveEnded.map { "\($0.good) \($0.text)" } ?? "no end") \(port.problem)"); fflush(stdout) }
        func done() async { var most = 0.0; while mover.busy { most = max(most, mover.fraction); try? await Task.sleep(for: .milliseconds(20)) }; print("progress to \(most)") }
        say("first")
        mover.add([port], to: URL(fileURLWithPath: to)); say("begun"); await done(); say("moved")
        port.settings.launch = "-after"; try? await Task.sleep(for: .seconds(1.5)); say("changed")
        mover.add([port], to: nil); await done(); say("back")
        mover.add([port], .keepZip); await done(); say("only the zip \(port.zipOnly)")
        mover.add([port], .restore); await done(); say("restored, only the zip \(port.zipOnly)")
        mover.add([port], to: URL(fileURLWithPath: to)); while mover.fraction < 0.05 && mover.busy { try? await Task.sleep(for: .milliseconds(2)) }; mover.stop(port); await done(); say("canceled")
        print("kept: \(Port(saved: port.place)?.settings.launch ?? "none")")
        exit(0)
    }

    private static func queue(_ library: Library) async -> Never {
        let q = BuildQueue.shared; var bad = 0, most = 0, seen = [String]()
        func game(_ t: String) -> Port { library.ports.first { $0.title == t }! }
        func check(_ what: String, _ ok: Bool) { print("\(ok ? "ok  " : "FAIL") \(what)"); fflush(stdout); if !ok { bad += 1 } }
        let moth = game("Moth & Lantern"), harbor = game("Harbor Lights"), copper = game("Copper Canyon"), rally = game("Rally Dust 98"), nine = game("Station Nine"), tide = game("Tidebreaker")
        Demo.step = 4; Demo.failing = rally.title
        await q.add([(harbor, "mac"), (rally, "mac"), (copper, "mac"), (copper, "library"), (nine, "library"), (harbor, "mac"), (tide, "mac")])
        try? await Task.sleep(for: .milliseconds(200))
        check("nothing starts while another game is built", q.now == nil && !harbor.building)
        check("no build twice, and none whose drive is away", q.waiting.count == 5)
        q.move(q.waiting[4], by: nil); q.move(q.waiting[1], by: 1); q.remove(copper, "library")
        check("moved and removed", q.waiting.map { $0.port.title } == [nine.title, rally.title, harbor.title, copper.title])
        moth.phase = .idle
        while q.busy {
            let now = library.ports.filter(\.building).map(\.title); most = max(most, now.count)
            if let n = now.first, seen.last != n { seen.append(n) }
            if harbor.building { harbor.stop() }
            try? await Task.sleep(for: .milliseconds(2))
        }
        check("one at a time", most == 1)
        check("in their order", seen == [nine.title, rally.title, harbor.title, copper.title])
        check("one that fails or is stopped does not hold up the next", q.ended.reversed().map(\.how) == [.finished, .failed, .stopped, .finished])
        check("each for its own system", nine.target == "library" && nine.finished("library") != nil && copper.finished("mac") != nil)
        await q.add([(harbor, "mac")]); while q.busy { try? await Task.sleep(for: .milliseconds(5)) }
        check("it starts again later", q.ended.first?.how == .finished)
        exit(bad == 0 ? 0 : 1)
    }

    static var port: NWEndpoint.Port?        // where a device on this Mac waits, for a test without a look at the network
    private static func sync(_ library: Library, _ file: String) async -> Never {
        let near = Nearby.shared, sync = SaveSync.shared
        var done = 0, last = ""
        func say(_ s: String) { print(s); fflush(stdout) }
        near.look(true)
        while true {
            let lines = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            for line in lines.dropFirst(done) {
                done += 1
                let w = line.split(separator: " ", maxSplits: 1).map(String.init), port = library.ports[0]
                switch w[0] {
                case "pair":
                    guard let f = NWEndpoint.Port(w[1]).map({ .init(id: "", name: "Simulator", endpoint: .hostPort(host: "127.0.0.1", port: $0)) }) ?? near.new.first(where: { $0.name == w[1] }) else { say("not found, only \(near.new.map(\.name))"); continue }
                    let pairing = Task { await near.pair(f) }
                    while near.pairing != nil && near.pairing?.number == nil || near.pairing == nil && near.problem.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
                    say("number \(near.pairing?.number ?? "none") \(near.problem)")
                    near.same(true); await pairing.value
                    say("devices \(near.devices.map(\.name)) \(near.problem)")
                case "at": Self.port = NWEndpoint.Port(w[1])
                case "here": sync.use(w[1] == "on", here: port)
                case "keep": sync.keepMine(port)
                case "take": sync.take(port, from: sync.state(port).peer)
                case "launch": port.settings.launch = w[1] == "none" ? "" : w[1]
                case "ready": let ok = await sync.ready(port); say("ready \(ok), asked \(library.choosing != nil)"); library.choosing = nil
                case "closed": sync.closed(port)
                case "forget": near.devices.forEach(near.forget)
                case "quit": exit(0)
                default: say("what is \(line)?")
                }
            }
            if let port = library.ports.first {
                let s = sync.state(port), now = "\(s.kind) with \(s.name), mine \(s.mine.files) of \(s.mine.on), folder \(sync.folders[port.appID ?? ""] ?? .unknown), launch '\(port.settings.launch)', linked \(sync.linked.count) \(port.problem) \(s.problem)"
                if now != last { last = now; say(now) }
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    /// A picture of this app's own window as it is on the screen, with its materials. Needs no permission for a window of one's own.
    private static func picture(_ window: NSWindow) -> CGImage? {
        typealias Make = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(f, to: Make.self)(.null, 1 << 3, UInt32(window.windowNumber), 1)?.takeRetainedValue()
    }

    /// The system gives no picture of an alert, so it draws itself, without its material.
    private static func drawn(_ window: NSWindow) -> NSBitmapImageRep? {
        guard let view = window.contentView?.superview, let map = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: map)
        return map
    }

    private static func update(_ library: Library, _ file: String) async {
        let up = Updates.shared
        func say(_ s: String) { let f = fopen(file, "a"); fputs(s + "\n", f); fclose(f) }          // the new one goes on in it
        library.gettingApp = true
        await up.look(asked: true); say("\(up.build) \(up.state) \(up.update?.version ?? "")")
        if up.state == .newest { exit(0) }
        up.install()
        for _ in 0..<1200 { if up.state == .waiting { break }; if case .failed(let why) = up.state { say("failed \(why)"); exit(1) }; try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .seconds(3))
        say("\(up.state) for \(up.inTheWay ?? "nothing")")
        library.gettingApp = false
        try? await Task.sleep(for: .milliseconds(100)); up.asking = true       // it closes its own sheet
        try? await Task.sleep(for: .seconds(20)); say("still here: \(up.state)"); exit(1)
    }

    private static func tour(_ library: Library, _ dir: String) async -> Never {
        try? await Task.sleep(for: .seconds(1))
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.toolbar != nil }) else { print("no window"); exit(1) }
        let only = ProcessInfo.processInfo.environment["SNAPSHOT_ONLY"]?.split(separator: ",").map(String.init)      // names of pictures, by their beginning
        let all = library.ports
        func game(_ name: String) -> Port { all.first { $0.title == name }! }
        func shot(_ name: String) async {
            if let only, !only.contains(where: { name.hasPrefix($0) }) { return }
            try? await Task.sleep(for: .milliseconds(only == nil ? 900 : 600))
            var shown = window
            while let over = shown.attachedSheet { shown = over }          // a pairing is over the sheet it began in
            guard let map = picture(shown).map(NSBitmapImageRep.init(cgImage:)) ?? drawn(shown), let data = map.representation(using: .png, properties: [:]) else { print("no picture of \(name)"); return }
            try? data.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }
        // The keyboard: Tab to the grid, two to the right, one down, Return
        func press(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) async {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) { window.sendEvent(e) }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        window.setContentSize(NSSize(width: 1240, height: 860))
        window.makeKey()
        for tabs in 1...6 where library.selected == nil {
            await press(48, "\t")
            await press(124, "\u{F703}", [.function, .numericPad]); await press(124, "\u{F703}", [.function, .numericPad]); await shot("keyboard")
            await press(125, "\u{F701}", [.function, .numericPad]); await press(36, "\r")
            print("after \(tabs) tabs: \(library.selected?.title ?? "none")")
        }
        library.selected = nil
        let paper = game("Paper Kingdoms")
        paper.setCover(Data("no picture".utf8)); print("not a picture: \(paper.problem), \(paper.status.rawValue)"); paper.problem = ""
        paper.setCover(try? Data(contentsOf: game("Station Nine").place.appending(path: "cover.jpg"))); print("cover set: \(paper.cover != nil) \(paper.problem)")
        paper.removeCover(); print("cover removed: \(paper.cover == nil) \(paper.problem)")
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            for (size, w, h) in [("small", 720.0, 500.0), ("large", 1240.0, 860.0)] {
                window.setContentSize(NSSize(width: w, height: h)); window.center()
                let end = "-\(look)-\(size)"
                library.ports = all; library.selected = nil; await shot("library" + end)
                func devices() async {
                    Demo.nearby(sending: true); library.deviceTab = .send; library.show(.one("a")); await shot("device-sending" + end); Demo.nearby(); await shot("device" + end)
                    library.deviceTab = .log; await shot("device-log" + end); library.show(.new); await shot("device-new" + end); library.selected = nil
                }
                if ProcessInfo.processInfo.environment["SNAPSHOT_TOUR"] == "devices" { await devices(); continue }
                func updates() async {
                    let u = Update(version: "1.0.693", build: 693, system: "14.0", url: Updates.page, size: 1, sha256: "", unpacked: 1, page: Updates.page, changes: [
                        .init(build: 693, text: "Get Microsoft’s libraries by itself when a game needs them"), .init(build: 692, text: "Make every key work, tell games on a Mac about its mouse and gamepad, and name their apps"),
                        .init(build: 691, text: "Open and save files with the picker of iOS in Mac, 32-bit and 64-bit games")])
                    let up = Updates.shared
                    up.show(u, .found); await shot("update-line" + end); up.asking = true; await shot("update" + end)
                    up.show(u, .getting(0.4)); await shot("update-getting" + end); up.show(u, .waiting); await shot("update-waiting" + end)
                    up.show(u, .failed(Update.Problem.damaged.localizedDescription)); await shot("update-failed" + end); up.show(nil, .newest); await shot("update-newest" + end)
                    up.asking = false; up.show(nil, .quiet); try? await Task.sleep(for: .milliseconds(500))
                }
                if ProcessInfo.processInfo.environment["SNAPSHOT_TOUR"] == "updates" { await updates(); continue }
                await updates()
                library.ports = []; await shot("empty" + end)
                var places = MacPlaces(); places.applications = ["/nowhere"]; places.selected = nil; places.others = []; places.steam = nil; places.steamOpen = false; places.room = 81_000_000_000; places.rosetta = false
                ThisMac.shared.show(places.needs())
                for step in 0..<4 { Self.step = step; library.welcoming = false; try? await Task.sleep(for: .milliseconds(250)); library.welcoming = true; await shot("welcome-\(step + 1)" + end) }
                library.welcoming = false
                ThisMac.shared.show(MacPlaces().needs()); ThisMac.shared.asking = true; await shot("setup-ready" + end)
                ThisMac.shared.asking = false; ThisMac.shared.show([]); try? await Task.sleep(for: .milliseconds(600))
                library.ports = all
                for (name, title) in [("ready", "Harbor Lights"), ("building", "Moth & Lantern"), ("yellow", "The Long Orchard"), ("failed", "Rally Dust 98"), ("away", "Tidebreaker"), ("iphone", "Station Nine")] {
                    library.selected = game(title); await shot(name + end)
                }
                func scrolls(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrolls) }
                for (free, adds) in [(214, 5), (214, 40), (30, 27)] as [(Int64, Int64)] {       // it fits, it goes over the limit, the disk is full
                    var u = Demo.cache; u.free = free * BuildCache.GB
                    print("cache question: \(BuildCache.question(u, adds: adds * BuildCache.GB).map { "\($0.title). \($0.text) raise \($0.raise ?? 0)" } ?? "none")")
                }
                let q = BuildQueue.shared
                library.showBuilds(); await shot("builds-one" + end)
                q.show(waiting: [.init(port: game("The Long Orchard"), target: "mac"), .init(port: game("Copper Canyon"), target: "mac"), .init(port: game("Copper Canyon"), target: "library")],
                       ended: [.init(port: game("Rally Dust 98"), target: "mac", how: .failed, words: "Could not translate physics.dll. Switch it off if the game can do without it, then build again", seconds: 240), .init(port: game("Harbor Lights"), target: "mac", how: .finished, words: "", seconds: 2520)])
                await shot("builds" + end); library.selected = game("Copper Canyon"); await shot("queued" + end); library.selected = nil; await shot("library-queued" + end)
                unfolded = true; library.addingBuilds = true; await shot("builds-add" + end); library.addingBuilds = false; unfolded = false; try? await Task.sleep(for: .milliseconds(500))
                q.show(waiting: [], ended: [])
                library.showStorage(); await shot("storage" + end)
                unfolded = true; library.selected = nil; try? await Task.sleep(for: .milliseconds(400)); library.showStorage(); await shot("storage-open" + end);
                if let s = scrolls(window.contentView!).last(where: { $0.frame.width > 400 }) { s.contentView.scroll(to: NSPoint(x: 0, y: 700)); s.reflectScrolledClipView(s.contentView) }
                await shot("storage-rest" + end); unfolded = false
                library.selected = game("The Long Orchard"); try? await Task.sleep(for: .milliseconds(500))
                if let s = scrolls(window.contentView!).first(where: { $0.frame.width > 400 }) { s.contentView.scroll(to: NSPoint(x: 0, y: 420)); s.reflectScrolledClipView(s.contentView) }
                await shot("scrolled" + end)
                if let s = scrolls(window.contentView!).first(where: { $0.frame.width > 400 }) { s.contentView.scroll(to: NSPoint(x: 0, y: 1e6)); s.contentView.scroll(to: NSPoint(x: 0, y: max(0, (s.documentView?.frame.height ?? 0) - s.contentView.bounds.height))); s.reflectScrolledClipView(s.contentView) }
                await shot("game-storage" + end)
                library.selected = game("Harbor Lights"); game("Harbor Lights").picture = ["DaisyResolution": 900, "DaisyMetalHUD": 1]; try? await Task.sleep(for: .milliseconds(500))
                if let s = scrolls(window.contentView!).first(where: { $0.frame.width > 400 }) { s.contentView.scroll(to: NSPoint(x: 0, y: 620)); s.reflectScrolledClipView(s.contentView) }
                await shot("game-picture" + end)
                advanced = true; library.selected = game("Copper Canyon"); await shot("advanced" + end); advanced = false
                let trilogy = game("Lantern Trilogy")
                library.selected = trilogy; await shot("collection" + end)
                trilogy.set(trilogy.scan.libraries!.files[2], false); await shot("library-off" + end); trilogy.set(trilogy.scan.libraries!.files[2], true)
                trilogy.setLibrary("lantern2/lantern2.dll", "lantern2/lantern2.dll", false, suggested: true)
                library.selected = nil; try? await Task.sleep(for: .milliseconds(400)); advanced = true; unfolded = true; library.selected = trilogy; await shot("library-list" + end)
                if let s = scrolls(window.contentView!).first(where: { $0.frame.width > 400 }) { s.contentView.scroll(to: NSPoint(x: 0, y: 560)); s.reflectScrolledClipView(s.contentView) }
                await shot("library-rest" + end); advanced = false; unfolded = false; trilogy.settings.libraries = [:]
                library.sheet = .init(kind: .log, port: game("Moth & Lantern")); await shot("log" + end)
                library.sheet = nil; try? await Task.sleep(for: .milliseconds(600))
                library.sheet = .init(kind: .send, port: game("Station Nine")); await shot("send" + end)
                library.sheet = nil; try? await Task.sleep(for: .milliseconds(600))
                let old = game("Station Nine"); library.rename(old, "Station Nine: Night Shift"); library.renaming = old; await shot("rename" + end)
                if let alert = window.attachedSheet {
                    func buttons(_ v: NSView) -> [NSButton] { ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }
                    let all = alert.contentView.map(buttons) ?? []
                    print("rename: \(all.map(\.title))"); all.first { $0.title == "Use Original Name" }?.performClick(nil)
                    try? await Task.sleep(for: .milliseconds(600)); print("original name: \(old.title), over: \(library.renaming == nil)")
                }
                library.renaming = nil
                func apart(_ view: some View, _ name: String, _ wait: Double = 1) async {
                    if let only, !only.contains(where: { name.hasPrefix($0) }) { return }
                    let odd = NSWindow(contentViewController: NSHostingController(rootView: view)); odd.orderFront(nil); try? await Task.sleep(for: .seconds(wait))
                    let map = picture(odd).map(NSBitmapImageRep.init(cgImage:)) ?? drawn(odd)
                    try? map?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + end + ".png")); odd.close()
                }
                if size == "large" {
                    await apart(Preferences(), "settings"); await apart(AboutTab().frame(width: 580, height: 480), "about")
                    await apart(Guide("phone").frame(width: 860, height: 760), "guide"); await apart(Guide("how").frame(width: 860, height: 640), "guide-how")
                    await apart(BlockedPage(symbol: "externaldrive.badge.questionmark", title: "Transplant Cannot Open Your Library", text: "Your Transplant folder is on Game Drive, which is not connected. Connect it, then try again.") {}.frame(width: 860, height: 560), "blocked")
                }
                let odd = NSWindow(contentViewController: NSHostingController(rootView: ModsSheet(port: old, list: ModList(shown: .init(mods: [
                    .init(id: "1", name: "Winter Harbour", version: "1.2", about: "Snow on every roof", blocked: "", files: 40, on: true, clashes: 2, clash: "art/roof.dds"),
                    .init(id: "2", name: "Sharper Signs", version: "", about: "", blocked: "", files: 12, on: true, clashes: 2, clash: "art/roof.dds"),
                    .init(id: "3", name: "Night Radio", version: "0.9", about: "Other music", blocked: "native code, plugins or launcher packages", files: 3, on: false, clashes: 0, clash: "")], profile: "Default", profiles: ["Default", "Winter"])))))
                odd.orderFront(nil); try? await Task.sleep(for: .seconds(1)); try? drawn(odd)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/mods" + end + ".png")); odd.close()
                library.rename(old, ""); try? await Task.sleep(for: .milliseconds(600))
                let far = game("Copper Canyon"); library.selected = far; Mover.shared.add([far, game("Harbor Lights")], to: URL(fileURLWithPath: "/Volumes/Game Drive")); try? await Task.sleep(for: .seconds(1)); await shot("moving" + end)
                library.selected = nil; Mover.shared.stop(); try? await Task.sleep(for: .milliseconds(600)); far.moveEnded = .init(good: true, title: "The game's files were moved", text: "They are in /Volumes/Game Drive/Copper Canyon now."); library.selected = far; await shot("moved" + end); far.moveEnded = nil
                far.chooseKeepZip(); while Mover.shared.busy { try? await Task.sleep(for: .milliseconds(200)) }; await shot("zip-only" + end)
                far.showZipOnly(false); far.moveEnded = nil
                library.gettingApp = true; await shot("phone-app" + end)
                let making = Task { await PhoneApp.shared.make() }; await shot("phone-app-making" + end); await making.value; await shot("phone-app-made" + end)
                library.gettingApp = false; try? await Task.sleep(for: .milliseconds(600))
                Demo.nearby(sending: true); library.sheet = .init(kind: .send, port: game("The Long Orchard")); await shot("sending" + end)
                Demo.nearby(pairing: true); await shot("pairing" + end)
                library.sheet = nil; try? await Task.sleep(for: .milliseconds(600))
                let split = game("The Long Orchard"); library.choosing = .init(port: split, state: SaveSync.shared.state(split), play: true); await shot("saves" + end)
                library.choosing = nil; try? await Task.sleep(for: .milliseconds(600)); await devices()
                Demo.nearby(sending: true); library.sheet = nil; library.selected = game("The Long Orchard"); await shot("orchard" + end); Demo.nearby()
            }
        }
        exit(0)
    }
    static var advanced = false
    static var step = 0                 // of the welcome
    static var unfolded = false         // the lists of libraries
}
