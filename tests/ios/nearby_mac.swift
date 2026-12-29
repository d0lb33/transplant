// The Mac's side of the test in nearby.sh. pair <port> [no] | send <port> <kind> <file> <game> [stop after bytes] | wrong <port> | raw <port> <json>… | send-all <port> <file> <title> [seconds a stop comes after]
// watch <port> <seconds>: follows the log, says what it is, and keeps its place in $TRANSPLANT_LOGS
import Foundation
import Network

/// Stands in for Places.swift, which asks the tools inside the app. The scripts give a place for everything instead.
enum Places { static let now = (support: "/nowhere", logs: "/nowhere") }

@main struct Main {
    @MainActor static func main() async {
        let a = CommandLine.arguments, to = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(a[2])!)
        let id = "test-mac"
        do {
            switch a[1] {
            case "pair":
                let w = Wire(to, Wire.parameters())
                try await w.open()
                let d = try await Pair.with(w, id: id, name: "Test Mac") { print("number \($0)"); return a.count < 4 }
                try Device.keep([d]); print("paired \(d.name)")
            case "send", "wrong":
                var d = Device.kept()[0]
                if a[1] == "wrong" { d.key[0] ^= 1 }
                let w = Wire(to, Wire.parameters(d, mac: id))
                try await w.open()
                try await w.send(["v": 1, "id": id, "name": "Test Mac"])
                _ = try await w.message()
                if a[1] == "wrong" { print("got in"); exit(1) }
                let p = Parcel(kind: .init(rawValue: a[3])!, file: URL(fileURLWithPath: a[4]), game: a[5], version: "")
                let stop = a.count > 6 ? Int64(a[6])! : .max, began = Date()
                var from: Int64 = -1
                try await Delivery.send(p, sums: try Sums.of(p.file) { false }, over: w) { at in
                    if from < 0, let at { from = at; print("from \(at)") }
                    if let at, at >= stop { print("stopped at \(at)"); exit(0) }
                }
                print("sent in \(Date().timeIntervalSince(began))")
            case "send-all":           // as the app does, with its tries
                let u = URL(fileURLWithPath: a[3])
                await Nearby.shared.send([Parcel(kind: u.pathExtension == "ipa" ? .app : .files, file: u, game: "test.game", version: "")], title: a[4], to: Device.kept()[0], at: to)
                print("ended \(Nearby.shared.job.map { "\($0.phase)" } ?? "none") build \(Nearby.shared.builds)")
            case "refresh":            // refresh <port> send|update <engine> <made> <package> <its version> [<another game's package> <its version>]: as the app does, with an engine
                let near = Nearby.shared, d = Device.kept()[0], f = { URL(fileURLWithPath: $0) }
                near.engine = { news in news("Making it"); try? await Task.sleep(for: .milliseconds(150)); return a[4] == "-" ? (nil, "No engine") : (Engine(file: f(a[4]), number: 5, made: Int64(a[5])!, starter: Int(ProcessInfo.processInfo.environment["STARTER"] ?? "1")!, shell: "s", fits: ["aaaaaaaaaaaaaaaa"]), "") }
                if a.count > 9 { near.ready = { [("Other", [Parcel(kind: .game, file: f(a[8]), game: "test.other", version: a[9])])] } }
                let sends = Task { a[3] == "update" ? await near.update(d, at: to) : await near.send([Parcel(kind: .game, file: f(a[6]), game: "test.game", version: a[7])], title: "Test Game", to: d, at: to) }
                let watch = Task { var was = ""; while !Task.isCancelled { if case .waiting(let w)? = near.job?.phase, w != was { print("waits: \(w)"); fflush(stdout); was = w }; try? await Task.sleep(for: .milliseconds(20)) } }
                await sends.value; watch.cancel()
                print("ended \(near.job.map { "\($0.phase)" } ?? "none")"); print("sent \(near.job?.parcels.map { "\($0.kind)" }.joined(separator: " ") ?? "")"); print("note \(near.job?.note ?? "")"); print("runs \(near.runs[d.id]?.made ?? 0)")
            case "drive", "restore":   // drive <port> <file> <title> | restore <port>: says each phase, and does what the files in $DRIVE say
                let near = Nearby.shared, hands = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DRIVE"]!)
                if a[1] == "restore" { near.restore(at: to) } else { Task { await near.send([Parcel(kind: a[3].hasSuffix("ipa") ? .app : .files, file: URL(fileURLWithPath: a[3]), game: "test.game", version: "")], title: a[4], to: Device.kept()[0], at: to) } }
                func told(_ w: String) -> Bool { (try? FileManager.default.removeItem(at: hands.appending(path: w))) != nil }
                var was = "", began = false
                while true {
                    try await Task.sleep(for: .milliseconds(20))
                    let now = near.job.map { "\($0.phase)" } ?? "none"
                    if now != was { print("phase \(now) at \(near.job?.done ?? 0)"); fflush(stdout); was = now }
                    if near.job != nil { began = true }
                    if near.job?.over ?? began { break }
                    if told("pause") { near.pause() }
                    if told("resume") { Task { await near.resume() } }
                    if told("cancel") { near.cancel(); try await Task.sleep(for: .seconds(1)) }
                }
            case "about":
                await Nearby.shared.ask(Device.kept()[0], at: to)
                let s = Nearby.shared.stocks.values.first
                print("free \(s?.free ?? -1) of \(s?.size ?? -1), \(s?.games["test.game"].map { "\($0.package) \($0.data) \($0.zip) \($0.sum)" } ?? "none"), \(s?.zips.sorted() ?? [])")
            case "covers":             // covers <port> <folder> <seconds>: covers as files, like the device's in nearby.m
                let dir = URL(fileURLWithPath: a[3]), near = Nearby.shared, m = FileManager.default
                near.covers = { Dictionary(uniqueKeysWithValues: ((try? m.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".at") }.map {
                    (String($0.dropLast(3)), Int64((try? String(contentsOf: dir.appending(path: $0), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0) }) }
                near.cover = { try? Data(contentsOf: dir.appending(path: $0 + ".cover")) }
                near.takeCover = { game, d, at in
                    let u = dir.appending(path: game + ".cover")
                    if let d { try? d.write(to: u) } else { try? m.removeItem(at: u) }
                    try? String(at).write(to: dir.appending(path: game + ".at"), atomically: true, encoding: .utf8)
                }
                near.names = { Dictionary(uniqueKeysWithValues: ((try? m.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".name") }.compactMap {
                    let t = ((try? String(contentsOf: dir.appending(path: $0), encoding: .utf8)) ?? "").split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
                    return t.count == 2 ? (String($0.dropLast(5)), GameName(name: t[1].trimmingCharacters(in: .newlines), at: Int64(t[0]) ?? 0)) : nil }) }
                near.takeName = { game, n in try? "\(n.at) \(n.name)\n".write(to: dir.appending(path: game + ".name"), atomically: true, encoding: .utf8) }
                near.keepCovers(Device.kept()[0].id, at: to)
                try await Task.sleep(for: .seconds(Double(a[4])!))
            case "unpacked": print(Unpacked.of(Parcel(kind: .init(rawValue: a[4])!, file: URL(fileURLWithPath: a[3]), game: "", version: "")))
            case "watch":
                let l = DeviceLog(Device.kept()[0], Nearby.shared)
                l.follow(true, at: to)
                for _ in 0..<Int(Double(a[3])! * 10) {
                    try await Task.sleep(for: .milliseconds(100))
                    if let go = ProcessInfo.processInfo.environment["WATCH_TO"], let p = (try? String(contentsOfFile: go, encoding: .utf8)).flatMap({ NWEndpoint.Port($0.trimmingCharacters(in: .whitespacesAndNewlines)) }), p.rawValue != UInt16(a[2]), l.state == .away {
                        l.follow(false); try await Task.sleep(for: .milliseconds(300)); l.follow(true, at: .hostPort(host: "127.0.0.1", port: p))
                    }
                }
                print("state \(l.state)"); l.lines.forEach { print("line \($0)") }
            case "raw":
                let w = Wire(to, Wire.parameters(Device.kept()[0], mac: id))
                try await w.open()
                try await w.send(["v": 1, "id": id, "name": "Test Mac"])
                _ = try await w.message()
                try await w.send(JSONSerialization.jsonObject(with: Data(a[3].utf8)) as! [String: Any])
                print("answer \(try await w.message())")
            default: exit(2)
            }
        } catch { print("error: \(error.localizedDescription)"); exit(3) }
        exit(0)
    }
}
