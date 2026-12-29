// Sends games, and Transplant itself, to an iPhone or iPad over the air, and reads its log. ios/Nearby.h says how the two find, pair with and talk to each
// other. Nothing here needs the rest of the app: tests/ios/nearby.sh runs it against the device's code.
import CryptoKit
import Foundation
import Network
import Observation

/// A device this Mac is paired with. The key lets this Mac add games to it, and nothing else.
struct Device: Codable, Identifiable, Hashable {
    var id: String, name: String, model: String, key: Data

    /// Only this account can read the file. The keychain would ask for a password after every build of an app without a team.
    static let file: URL = {
        if let test = ProcessInfo.processInfo.environment["TRANSPLANT_DEVICES"] { return URL(fileURLWithPath: test) }
        return URL(fileURLWithPath: Places.now.support).appending(path: "Paired Devices.plist")
    }()
    static func kept() -> [Device] { (try? Data(contentsOf: file)).flatMap { try? PropertyListDecoder().decode([Device].self, from: $0) } ?? [] }
    static func keep(_ all: [Device]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let new = file.appendingPathExtension("new")
        try? FileManager.default.removeItem(at: new)
        guard FileManager.default.createFile(atPath: new.path, contents: try PropertyListEncoder().encode(all), attributes: [.posixPermissions: 0o600]),
              rename(new.path, file.path) == 0 else { throw NearbyError.said("The pairing could not be saved on this Mac") }
        var out = file, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? out.setResourceValues(values)
    }
}

/// One file to send.
struct Parcel: Codable { enum Kind: String, Codable { case game, files, app, engine }; var kind: Kind, file: URL, game: String, version: String }

/// The engine of the Transplant app for iPhone and iPad that this Mac made last: an update without a new IPA (ios/Engine.h).
struct Engine {
    var file: URL, number: Int, made: Int64, starter: Int, shell: String, fits: [String]
    var parcel: Parcel { Parcel(kind: .engine, file: file, game: "io.github.d0lb33.transplant", version: String(made)) }
    /// Whether a game's package runs on it. Behind the version is what kind of package it is.
    func takes(_ version: String) -> Bool { fits.contains(String(version.prefix(16))) }
}

/// What a device's own app is, as it last said. An app without a starter says nothing of this.
struct Runs: Codable, Equatable {
    var made: Int64, starter: Int, shell: String, failed: Int64 = 0, why = "", holds: String?
    init(made: Int64, starter: Int, shell: String) { self.made = made; self.starter = starter; self.shell = shell }
    init?(_ m: [String: Any]) {
        guard let made = (m["made"] as? NSNumber)?.int64Value, let starter = (m["starter"] as? NSNumber)?.intValue else { return nil }
        self.init(made: made, starter: starter, shell: m["shell"] as? String ?? "")
        failed = (m["failed"] as? NSNumber)?.int64Value ?? 0; why = m["why"] as? String ?? ""; holds = m["holds"] as? String
    }
    /// It takes this engine and does not have it yet.
    func wants(_ e: Engine) -> Bool { made < e.made && starter >= e.starter }
}

enum NearbyError: LocalizedError {
    case lost               // worth another try
    case strange            // the device does not take this Mac's key
    case said(String)
    case later(String)      // not now, but by itself after a while
    var errorDescription: String? {
        switch self {
        case .lost: "The connection was lost. Keep Transplant open on the device and send again. It goes on where it stopped"
        case .strange: "The device no longer knows this Mac. Forget it here and pair again"
        case .said(let why), .later(let why): why
        }
    }
}

/// A connection that carries messages: a length, then a JSON object.
final class Wire: @unchecked Sendable {
    private let c: NWConnection, queue = DispatchQueue(label: "transplant.nearby")

    static func parameters(_ device: Device? = nil, mac: String = "") -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true; tcp.keepaliveIdle = 10; tcp.keepaliveInterval = 5; tcp.keepaliveCount = 4; tcp.connectionTimeout = 15
        var tls: NWProtocolTLS.Options?
        if let device {
            let o = NWProtocolTLS.Options(), s = o.securityProtocolOptions
            func raw(_ d: Data) -> __DispatchData { d.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData }
            sec_protocol_options_add_pre_shared_key(s, raw(device.key), raw(Data(mac.utf8)))
            sec_protocol_options_append_tls_ciphersuite(s, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
            sec_protocol_options_set_min_tls_protocol_version(s, .TLSv12)
            tls = o
        }
        let p = NWParameters(tls: tls, tcp: tcp)
        p.includePeerToPeer = true
        return p
    }

    init(_ to: NWEndpoint, _ with: NWParameters) { c = NWConnection(to: to, using: with) }
    func close() { c.cancel() }

    func open() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            nonisolated(unsafe) var over = false        // the queue's own
            @Sendable func end(_ e: Error?) {
                if over { return }
                over = true
                if let e { c.cancel(); done.resume(throwing: e) } else { done.resume() }
            }
            c.stateUpdateHandler = { state in
                switch state {
                case .ready: end(nil)
                case .failed(let e), .waiting(let e): if case .tls = e { end(NearbyError.strange) } else if case .failed = state { end(NearbyError.lost) }
                case .cancelled: end(NearbyError.lost)
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + 20) { end(NearbyError.lost) }
            c.start(queue: queue)
        }
    }
    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            c.send(content: data, completion: .contentProcessed { e in if e == nil { done.resume() } else { done.resume(throwing: NearbyError.lost) } })
        }
    }
    func send(_ message: [String: Any]) async throws {
        let json = try JSONSerialization.data(withJSONObject: message)
        try await send(withUnsafeBytes(of: UInt32(json.count).bigEndian) { Data($0) } + json)
    }
    /// A message with bytes behind it, in one piece: another one cannot come between.
    func send(_ message: [String: Any], and more: Data) async throws {
        let json = try JSONSerialization.data(withJSONObject: message)
        try await send(withUnsafeBytes(of: UInt32(json.count).bigEndian) { Data($0) } + json + more)
    }
    func bytes(_ n: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            c.receive(minimumIncompleteLength: n, maximumLength: n) { data, _, _, _ in
                if let data, data.count == n { done.resume(returning: data) } else { done.resume(throwing: NearbyError.lost) }
            }
        }
    }
    /// The next message. One that says what went wrong is thrown.
    func message() async throws -> [String: Any] {
        let n = try await bytes(4).reduce(0) { $0 << 8 | Int($1) }
        guard n > 0, n <= 256 << 10, let m = try JSONSerialization.jsonObject(with: try await bytes(n)) as? [String: Any] else { throw NearbyError.lost }
        if let why = m["error"] as? String { throw m["later"] as? Bool == true ? NearbyError.later(String(why.prefix(400))) : .said(String(why.prefix(400))) }
        return m
    }
}

enum Pair {
    static func sha(_ parts: [Data]) -> Data {
        var h = SHA256()
        for p in parts { withUnsafeBytes(of: UInt32(p.count).bigEndian) { h.update(bufferPointer: $0) }; h.update(data: p) }
        return Data(h.finalize())
    }
    static func mac(_ key: Data, _ text: String) -> Data { mac(key, Data(text.utf8)) }
    static func mac(_ key: Data, _ d: Data) -> Data { Data(HMAC<SHA256>.authenticationCode(for: d, using: SymmetricKey(data: key))) }
    static func number(_ root: Data) -> String {
        String(format: "%06llu", mac(root, "number").prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000)
    }

    /// Pairs over an open plain connection. ask shows the number and says whether the device's is the same.
    static func with(_ wire: Wire, id: String, name: String, ask: @escaping (String) async -> Bool, agreed: () -> Void = {}) async throws -> Device {
        let mine = P256.KeyAgreement.PrivateKey(), key = mine.publicKey.x963Representation
        let nonce = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
        try await wire.send(["v": 1, "id": id, "name": name, "commit": sha([key, nonce]).base64EncodedString()])
        let m = try await wire.message()
        func data(_ k: String, _ n: Int) -> Data? { (m[k] as? String).flatMap { Data(base64Encoded: $0) }.flatMap { $0.count == n ? $0 : nil } }
        guard let its = m["id"] as? String, let called = m["name"] as? String, let theirs = data("key", 65), let n = data("nonce", 32),
              let other = try? P256.KeyAgreement.PublicKey(x963Representation: theirs) else { throw NearbyError.said("The device answered in a way this version does not know. Update Transplant on both") }
        try await wire.send(["key": key.base64EncodedString(), "nonce": nonce.base64EncodedString()])
        let secret = try mine.sharedSecretFromKeyAgreement(with: other).withUnsafeBytes { Data($0) }
        let root = mac(sha([Data("transplant pairing 1".utf8), Data(id.utf8), Data(name.utf8), key, nonce, Data(its.utf8), Data(called.utf8), theirs, n]), secret)
        guard await ask(number(root)) else { throw CancellationError() }
        try await wire.send(["ok": mac(root, "mac").base64EncodedString()])
        agreed()
        guard let ok = (try await wire.message()["ok"] as? String).flatMap({ Data(base64Encoded: $0) }),
              HMAC<SHA256>.isValidAuthenticationCode(ok, authenticating: Data("device".utf8), using: SymmetricKey(data: root)) else { throw NearbyError.said("The device did not agree. Pair again") }
        return Device(id: its, name: String(called.prefix(80)), model: m["model"] as? String ?? "", key: mac(root, "key"))
    }
}

/// What a person calls a game, and when they chose that, in ms since 1970. Empty: its first name again.
struct GameName: Codable, Equatable {
    var name: String, at: Int64
    static func clean(_ text: String) -> String {
        String(text.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(80)).trimmingCharacters(in: .whitespaces)
    }
}

/// The sums of a file: of all of it, and of each piece, so that the device checks what it has as it comes. Reading 40 GB takes a
/// while, so they are kept until the file changes.
struct Sums: Codable {
    var whole: String, piece: Int64, pieces: Data

    /// Few enough that the list fits in a message.
    static func piece(_ size: Int64) -> Int64 { max(16 << 20, (size + 4095) / 4096) }
    static func key(_ file: URL) -> String? {
        var st = stat()
        return stat(file.path, &st) == 0 ? "\(file.path)|\(st.st_size)|\(st.st_ino)|\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)" : nil
    }
    private struct Kept: Codable { var sums: Sums, used: Date }
    private static let store = Device.file.deletingLastPathComponent().appending(path: "Sums.plist"), lock = NSLock()
    private static func all() -> [String: Kept] { (try? Data(contentsOf: store)).flatMap { try? PropertyListDecoder().decode([String: Kept].self, from: $0) } ?? [:] }
    static func known(_ file: URL) -> Sums? { lock.withLock { key(file).flatMap { all()[$0]?.sums } } }

    static func of(_ file: URL, stop: () -> Bool, news: (Int64) -> Void = { _ in }) throws -> Sums {
        if let k = known(file) { return k }
        guard let key = key(file) else { throw NearbyError.said("\(file.lastPathComponent) is no longer there. Build the game again") }
        let f = try FileHandle(forReadingFrom: file)
        defer { try? f.close() }
        _ = fcntl(f.fileDescriptor, F_NOCACHE, 1)           // a big game would push everything else out of memory
        let size = Int64(try f.seekToEnd()), piece = piece(size)
        try f.seek(toOffset: 0)
        var all = SHA256(), one = SHA256(), sums = Data(), at: Int64 = 0
        while try autoreleasepool(invoking: {
            guard !stop(), let d = try f.read(upToCount: Int(min(4 << 20, piece - at % piece))), !d.isEmpty else { return false }
            all.update(data: d); one.update(data: d); at += Int64(d.count)
            if at % piece == 0 { sums += Data(one.finalize()); one = SHA256() }
            news(at)
            return true
        }) {}
        if stop() { throw CancellationError() }
        if at % piece != 0 { sums += Data(one.finalize()) }
        guard at == size, key == self.key(file) else { throw NearbyError.said("\(file.lastPathComponent) changed while it was read. Send it again") }
        let made = Sums(whole: all.finalize().map { String(format: "%02x", $0) }.joined(), piece: piece, pieces: sums)
        lock.withLock {
            var kept = self.all()
            kept[key] = Kept(sums: made, used: .now)
            for (k, _) in kept.sorted(by: { $0.value.used > $1.value.used }).dropFirst(40) { kept[k] = nil }
            let e = PropertyListEncoder(); e.outputFormat = .binary
            try? e.encode(kept).write(to: store, options: .atomic)
        }
        return made
    }
}

enum Delivery {
    /// Sends one file from where the device has it. news: bytes the device has, or nil once it is adding the file. The device checks each piece.
    static func send(_ p: Parcel, sums: Sums, title: String = "", part: Int = 1, of: Int = 1, room: Int64 = 0, over wire: Wire, news: (Int64?) -> Void) async throws {
        let f = try FileHandle(forReadingFrom: p.file)
        defer { try? f.close() }
        let size = Int64(try f.seekToEnd())
        _ = fcntl(f.fileDescriptor, F_NOCACHE, 1)
        var put: [String: Any] = ["op": "put", "kind": p.kind.rawValue, "name": p.file.lastPathComponent, "size": size, "sha256": sums.whole, "game": p.game, "abi": p.version, "title": title, "part": part, "of": of]
        put["piece"] = sums.piece; put["pieces"] = sums.pieces.base64EncodedString()
        if room > size { put["room"] = room }
        try await wire.send(put)
        let m = try await wire.message()
        if m["same"] as? Bool == true { news(size); return }
        if m["ok"] as? Bool == true { news(size); return }              // it had the file elsewhere
        guard var at = (m["have"] as? NSNumber)?.int64Value, at >= 0, at <= size else { throw NearbyError.lost }
        try f.seek(toOffset: UInt64(at))
        news(at)
        while at < size {
            guard let d = try f.read(upToCount: Int(min(1 << 20, size - at))), !d.isEmpty else { throw NearbyError.said("\(p.file.lastPathComponent) changed while it was sent. Send it again") }
            try await wire.send(d)
            at += Int64(d.count)
            news(at)
        }
        news(nil)
        guard try await wire.message()["ok"] as? Bool == true else { throw NearbyError.lost }
    }
}

/// What a device has, as it last said.
struct Stock {
    struct Game { var package: Int64, data: Int64, zip: Int64, sum: String, abi = "", sent = "" }
    var free: Int64, size: Int64, games: [String: Game], zips: Set<Int64>, parts: [String: Int64]

    init(free: Int64, size: Int64, games: [String: Game] = [:], zips: Set<Int64> = [], parts: [String: Int64] = [:]) { self.free = free; self.size = size; self.games = games; self.zips = zips; self.parts = parts }
    init?(_ m: [String: Any]) {
        func n(_ v: Any?) -> Int64 { max(0, (v as? NSNumber)?.int64Value ?? 0) }
        guard m["free"] is NSNumber else { return nil }
        self.init(free: n(m["free"]), size: n(m["size"]),
                  games: (m["games"] as? [String: [String: Any]] ?? [:]).mapValues { Game(package: n($0["package"]), data: n($0["data"]), zip: n($0["zip"]), sum: $0["sum"] as? String ?? "", abi: $0["abi"] as? String ?? "", sent: $0["sent"] as? String ?? "") },
                  zips: Set((m["zips"] as? [Any] ?? []).map { n($0) }), parts: (m["parts"] as? [String: Any] ?? [:]).mapValues { n($0) })
    }

    /// How much less is free once these are there. A game is played from its zip, but its small files are unpacked beside it.
    func takes(_ parcels: [Parcel]) -> Int64 {
        parcels.reduce(0) { sum, p in
            let size = Unpacked.size(p.file), more = Unpacked.of(p), has = games[p.game], known = Sums.known(p.file)?.whole, here = known.flatMap { parts[$0] } ?? 0
            switch p.kind {
            case .app, .engine: return sum + size - here
            case .game: return sum + more - (has?.package ?? 0) - here
            case .files:
                if let has, has.zip > 0, known.map({ $0 == has.sum }) ?? (has.zip >= size && has.zip < size + 65536) { return sum }
                let zip = zips.contains(size) ? 0 : size - here
                return sum + zip + max(0, more - (has?.data ?? 0)) - (has.map { $0.sum.isEmpty || zip == 0 ? 0 : $0.zip } ?? 0)
            }
        }
    }
    /// What has to be free for one file while it comes in.
    func room(_ p: Parcel) -> Int64 { Unpacked.size(p.file) + (p.kind == .app ? 0 : p.kind == .engine ? 3 * Unpacked.size(p.file) : max(0, Unpacked.of(p) - (p.kind == .files ? games[p.game]?.data ?? 0 : 0))) }
}

/// What a device unpacks from a zip, read from the zip's own list: everything in a package, and of a game's files those that
/// ios/game_import.m does not leave in the zip.
enum Unpacked {
    nonisolated(unsafe) private static var known = [String: Int64]()
    private static let lock = NSLock()
    static func size(_ file: URL) -> Int64 { Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    static func of(_ p: Parcel) -> Int64 {
        guard p.kind != .app, p.kind != .engine, let key = Sums.key(p.file) else { return 0 }
        if let n = lock.withLock({ known[key] }) { return n }
        let n = read(p.file, all: p.kind == .game) ?? 0
        lock.withLock { known[key] = n }
        return n
    }
    private static func read(_ file: URL, all: Bool) -> Int64? {
        guard let f = try? FileHandle(forReadingFrom: file), let end = try? f.seekToEnd() else { return nil }
        defer { try? f.close() }
        func part(_ at: UInt64, _ n: UInt64) -> [UInt8]? { guard at <= end, n <= end - at, (try? f.seek(toOffset: at)) != nil, let d = try? f.read(upToCount: Int(n)), d.count == Int(n) else { return nil }; return [UInt8](d) }
        func n(_ b: [UInt8], _ at: Int, _ bytes: Int) -> UInt64 { (0..<bytes).reduce(0) { $0 | UInt64(b[at + $1]) << (8 * $1) } }
        let tail = min(end, 65557)
        guard tail >= 22, let t = part(end - tail, tail), let e = (0...(t.count - 22)).last(where: { n(t, $0, 4) == 0x06054b50 }) else { return nil }
        var length = n(t, e + 12, 4), at = n(t, e + 16, 4)
        if e >= 20, n(t, e - 20, 4) == 0x07064b50, let big = part(n(t, e - 12, 8), 56), n(big, 0, 4) == 0x06064b50 { length = n(big, 40, 8); at = n(big, 48, 8) }
        guard length <= 1 << 30, let c = part(at, length) else { return nil }
        var i = 0, sum: Int64 = 0
        while i + 46 <= c.count, n(c, i, 4) == 0x02014b50 {
            let name = Int(n(c, i + 28, 2)), extra = Int(n(c, i + 30, 2)), next = i + 46 + name + extra + Int(n(c, i + 32, 2))
            guard next <= c.count else { return nil }
            var size = n(c, i + 24, 4)
            if size == 0xffffffff, extra >= 12, n(c, i + 46 + name, 2) == 1 { size = n(c, i + 50 + name, 8) }
            let ending = String(decoding: c[(i + 46 + max(0, name - 7))..<(i + 46 + name)], as: UTF8.self).lowercased()
            let stays = !all && (ending.hasSuffix(".daisyz") || (size > 1 << 20 && n(c, i + 10, 2) == 0 && !ending.hasSuffix(".exe") && !ending.hasSuffix(".dll")))
            if !stays, size < 1 << 50 { sum += Int64((size + 4095) / 4096 * 4096) }
            i = next
        }
        return sum
    }
}

@MainActor @Observable final class Nearby {
    static let shared = Nearby()

    struct Found: Identifiable, Hashable { var id: String, name: String, endpoint: NWEndpoint, covers = false, saves = false }
    struct Pairing { var name: String, number: String? = nil, agreed = false }
    struct Job {
        /// waiting: it goes on by itself. paused: the person here did that.
        enum Phase: Equatable { case connecting, reading, sending, checking, waiting(String), paused, done, failed(String) }
        var device: Device, title: String, name = "", phase = Phase.connecting
        var done: Int64 = 0, total: Int64 = 1, rate = 0.0      // bytes a second
        var app = false                                        // Transplant itself, which is only saved there
        var parcels = [Parcel](), next = 0
        var all = false, refreshed = false                     // to bring up to date; the engine was asked for
        var note = ""                                          // what the person has to know once it is over
        var over: Bool { if case .failed = phase { true } else { phase == .done } }
    }
    private(set) var devices = Device.kept()
    private(set) var new = [Found]()                    // that wait to be paired
    private(set) var here = [String: NWEndpoint]()      // paired ones with their library open
    private(set) var savers = Set<String>()             // of those, the ones that also keep saves the same (SaveSync.swift)
    private(set) var pairing: Pairing?
    private(set) var job: Job?
    var problem = ""

    let mac: (id: String, name: String) = {
        let known = UserDefaults.standard.string(forKey: "NearbyID"), id = known ?? UUID().uuidString
        if known == nil { UserDefaults.standard.set(id, forKey: "NearbyID") }
        return (id, String((Host.current().localizedName ?? "Mac").prefix(80)))
    }()
    @ObservationIgnored private var browsers = [NWBrowser]()
    @ObservationIgnored private var lookers = 0
    @ObservationIgnored private var near = 0                    // those that also want devices without a network in common
    @ObservationIgnored private var answer: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var wire: Wire?
    @ObservationIgnored private var stopped = false

    /// Looks for devices while something needs to know. Every call with true needs one with false. idly: for the sidebar, which
    /// always looks, so only on the network. Peer-to-peer Wi-Fi takes turns with the Mac's own connection and slows it.
    func look(_ on: Bool, idly: Bool = false) {
        let was = (lookers > 0, near > 0)
        lookers += on ? 1 : -1
        if !idly { near += on ? 1 : -1 }
        guard was != (lookers > 0, near > 0) else { return }
        browsers.forEach { $0.cancel() }; browsers = []
        if lookers == 0 { new = []; here = [:]; savers = []; return }
        browsers = [browse("_transplant-pair._tcp", near > 0) { $0.new = $1 }, browse("_transplant._tcp", near > 0) { n, f in
            n.here = Dictionary(f.map { ($0.id, $0.endpoint) }) { a, _ in a }
            n.savers = Set(f.filter(\.saves).map(\.id))
            f.filter(\.covers).forEach { n.keepCovers($0.id) }
        }]
    }
    private func browse(_ type: String, _ peers: Bool, _ found: @escaping @MainActor (Nearby, [Found]) -> Void) -> NWBrowser {
        let p = NWParameters()
        p.includePeerToPeer = peers
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: p)
        b.browseResultsChangedHandler = { [weak self, weak b] results, _ in
            let all = results.compactMap { r -> Found? in
                guard case .service(let name, _, _, _) = r.endpoint, case .bonjour(let t) = r.metadata, let id = t["id"] else { return nil }
                return Found(id: id, name: name, endpoint: r.endpoint, covers: t["covers"] == "1", saves: t["saves"] == "1")
            }.sorted { $0.name < $1.name }
            MainActor.assumeIsolated { if let self, let b, self.browsers.contains(where: { $0 === b }) { found(self, all) } }
        }
        b.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .waiting, .failed: self?.problem = "This Mac cannot look for devices. Turn Wi-Fi on, and allow Transplant in System Settings > Privacy & Security > Local Network"
                case .ready: self?.problem = ""
                default: break
                }
            }
        }
        b.start(queue: .main)
        return b
    }

    /// Made-up devices, for pictures.
    func showLog(_ d: Device, _ lines: [String]) { log(of: d).show(lines) }
    func show(_ devices: [Device], new: [Found], here: [String: NWEndpoint], job: Job? = nil, pairing: Pairing? = nil) {
        self.devices = devices; self.new = new; self.here = here; self.job = job; self.pairing = pairing
    }

    // MARK: pairing

    func pair(_ f: Found) async {
        guard pairing == nil else { return }
        problem = ""
        pairing = Pairing(name: f.name)
        let w = Wire(f.endpoint, Wire.parameters())
        wire = w
        defer { w.close(); pairing = nil; wire = nil }
        do {
            try await w.open()
            let device = try await Pair.with(w, id: mac.id, name: mac.name) { number in
                await withCheckedContinuation { self.answer = $0; self.pairing?.number = number }
            } agreed: { self.pairing?.agreed = true }
            try Device.keep(devices.filter { $0.id != device.id } + [device])
            devices = Device.kept()
        } catch is CancellationError { } catch NearbyError.lost { problem = "Pairing with \(f.name) stopped. Keep Your Devices open there, and try again" } catch { problem = error.localizedDescription }
    }
    func same(_ yes: Bool) { answer?.resume(returning: yes); answer = nil; if !yes { wire?.close() } }
    func cancelPairing() { if answer != nil { same(false) } else { wire?.close() } }
    func forget(_ d: Device) {
        if job?.device == d { cancel(); job = nil }
        stocks[d.id] = nil
        builds[d.id] = nil; runs[d.id] = nil
        logs[d.id]?.follow(false); logs[d.id] = nil
        do { try Device.keep(devices.filter { $0.id != d.id }); devices = Device.kept() } catch { problem = error.localizedDescription }
    }

    // MARK: what a device says about itself

    /// The number of the Transplant IPA that each device had when it last said so.
    private(set) var builds = UserDefaults.standard.dictionary(forKey: "NearbyBuilds") as? [String: Int] ?? [:]
    /// What runs on each device, the same way.
    private(set) var runs = (UserDefaults.standard.data(forKey: "NearbyRuns")).flatMap { try? JSONDecoder().decode([String: Runs].self, from: $0) } ?? [:]
    func show(runs r: Runs?, on d: Device) { runs[d.id] = r }
    func heard(_ hello: [String: Any], from d: Device) {
        let r = Runs(hello)
        if runs[d.id] != r { runs[d.id] = r; UserDefaults.standard.set(try? JSONEncoder().encode(runs), forKey: "NearbyRuns") }
        guard let n = (hello["build"] as? String).flatMap({ Int($0) }), builds[d.id] != n else { return }
        builds[d.id] = n
        UserDefaults.standard.set(builds, forKey: "NearbyBuilds")
    }
    @ObservationIgnored private var logs = [String: DeviceLog]()
    func log(of d: Device) -> DeviceLog {
        if let l = logs[d.id] { return l }
        let l = DeviceLog(d, self)
        logs[d.id] = l
        return l
    }

    // MARK: sending

    /// A transfer that is not over, also a paused one.
    var sending: Bool { job.map { !$0.over } ?? false }
    func clear() { if !sending { job = nil } }

    /// What is left to send. It stays when the app quits or crashes, and goes on when it is open again.
    private struct Left: Codable { var device: String, title: String, parcels: [Parcel], next: Int, paused: Bool, all: Bool, refreshed: Bool }
    private static let left = Device.file.deletingLastPathComponent().appending(path: "Sending.plist")
    private func keep() {
        guard let j = job, !j.over else { try? FileManager.default.removeItem(at: Self.left); return }
        try? PropertyListEncoder().encode(Left(device: j.device.id, title: j.title, parcels: j.parcels, next: j.next, paused: j.phase == .paused, all: j.all, refreshed: j.refreshed)).write(to: Self.left, options: .atomic)
    }
    /// Once, when the app opens.
    func restore(at fixed: NWEndpoint? = nil) {
        guard job == nil, let l = (try? Data(contentsOf: Self.left)).flatMap({ try? PropertyListDecoder().decode(Left.self, from: $0) }), l.next < l.parcels.count,
              let d = devices.first(where: { $0.id == l.device }) else { return }
        job = Job(device: d, title: l.title, phase: l.paused ? .paused : .connecting, app: l.parcels.first?.kind == .app, parcels: l.parcels, next: l.next, all: l.all, refreshed: l.refreshed)
        self.fixed = fixed
        if !l.paused { Task { await run(asked: false) } }
    }

    @ObservationIgnored private var fixed: NWEndpoint?          // a test's
    @ObservationIgnored private var telling: Task<Void, Never>?
    @ObservationIgnored private var moved = ContinuousClock.now  // when bytes last went out
    @ObservationIgnored private var running = false

    func pause() {
        guard sending, job?.phase != .paused, job?.phase != .checking else { return }
        halt(.paused, "pause")
    }
    func resume() async { guard job?.phase == .paused else { return }; await run(asked: true) }
    func cancel() { guard sending else { return }; halt(nil, "stop") }
    private func halt(_ phase: Job.Phase?, _ word: String) {
        guard let was = job else { return }
        stopped = true; wire?.close()
        if let phase { job?.phase = phase } else { job = nil }
        keep()
        /* So the device can say why nothing comes. It does well without. */
        guard let to = fixed ?? here[was.device.id], was.phase != .reading else { return }
        telling = Task {
            let w = Wire(to, Wire.parameters(was.device, mac: mac.id)), late = Task { try? await Task.sleep(for: .seconds(4)); w.close() }
            defer { w.close(); late.cancel() }
            guard (try? await w.open()) != nil, (try? await w.send(["v": 1, "id": mac.id, "name": mac.name, "new": true])) != nil,
                  let its = try? await w.message(), its["pieces"] != nil else { return }
            try? await w.send(["op": word]); _ = try? await w.message()
        }
    }

    /// The engine that is as new as this app, made first if need be. news: what is being done for it. nil: there is none, and why is said in the note.
    @ObservationIgnored var engine: (_ news: @escaping @MainActor (String) -> Void) async -> (Engine?, String) = { _ in (nil, "") }
    /// The packages and files of every game that is ready here for a device.
    @ObservationIgnored var ready: () -> [(title: String, parcels: [Parcel])] = { [] }

    /// What goes to the device before the rest, asked once for each time something is sent: the engine, if the device has an older
    /// one, and then the games on it that would no longer run, or that are newer here if all is to be brought up to date.
    private func refresh(_ d: Device) async throws {
        job?.refreshed = true
        guard let has = runs[d.id], let all = job?.all, job?.parcels.contains(where: { $0.kind == .app || $0.kind == .engine }) == false else { return }
        let (e, why) = await engine { [weak self] words in if self?.stopped == false { self?.job?.phase = .waiting(words) } }
        if stopped { throw CancellationError() }
        guard let e else { job?.note = why; return }
        let asked = job?.parcels ?? []
        if let old = asked.first(where: { $0.kind == .game && !e.takes($0.version) }) {
            job?.note = "\(old.file.deletingPathExtension().lastPathComponent) was built for an older Transplant. Build it again, and the update for \(d.name) goes with it"
            return
        }
        if has.starter < e.starter { job?.note = "\(d.name) needs the new Transplant app. Send it the app and install it there"; return }
        let updates = has.wants(e) && (all || has.failed != e.made)
        var first = updates ? [e.parcel] : [], late = [String]()
        let here = Dictionary(ready().flatMap { r in r.parcels.filter { $0.kind == .game }.map { ($0.game, r) } }) { a, _ in a }
        if all, let stock = stocks[d.id] {
            job?.phase = .waiting("Looking for games that are newer here")
            for r in here.values where !stopped { await Self.learn(r.parcels, on: stock) }
            if stopped { throw CancellationError() }
        }
        for (id, g) in stocks[d.id]?.games ?? [:] where !asked.contains(where: { $0.game == id }) {
            let fits = g.abi.isEmpty || e.takes(g.abi), r = here[id], p = r?.parcels.first
            if let r, let p, e.takes(p.version), !fits || (all && Self.newer(p, than: g, on: e)) { first += r.parcels }
            else if !fits { late.append(r?.title ?? "A game that was not built on this Mac") }
        }
        if !late.isEmpty { job?.note = "Build again for iPhone and iPad, then send: \(late.sorted().joined(separator: ", "))" }
        let at = job?.next ?? 0
        job?.parcels.insert(contentsOf: first, at: at)
        keep()
    }
    /// Reads the packages of games that a device has and that were built since the last one was sent, once each.
    static func learn(_ parcels: [Parcel], on stock: Stock) async {
        for p in parcels where p.kind == .game && stock.games[p.game]?.sent.isEmpty == false && Sums.known(p.file) == nil {
            _ = try? await Task.detached(priority: .utility) { try Sums.of(p.file, stop: { false }) }.value
        }
    }
    /// Whether this Mac has another package of a game than the device got, or the device's no longer runs.
    static func newer(_ p: Parcel, than g: Stock.Game, on e: Engine?) -> Bool {
        (!g.sent.isEmpty && Sums.known(p.file).map { $0.whole != g.sent } == true) || (e.map { !g.abi.isEmpty && !$0.takes(g.abi) && $0.takes(p.version) } ?? false)
    }

    /// Until the device has started again with its new engine. The person there may have to close a game first.
    private func started(_ d: Device, made: Int64, wait: (String, Double) async throws -> Void) async throws {
        let began = ContinuousClock.now
        runs[d.id]?.holds = nil
        while true {
            try await wait(runs[d.id]?.holds.flatMap { $0.isEmpty ? nil : $0 } ?? (.now - began < .seconds(25) ? "Transplant on \(d.name) starts again with its update" : "Open Transplant on \(d.name). It goes on by itself"), 1)
            guard let to = fixed ?? here[d.id] else { runs[d.id]?.holds = nil; continue }
            await ask(d, at: to)
            guard let r = runs[d.id] else { continue }
            if r.made >= made { return }
            if r.failed == made { throw NearbyError.said("The update did not start on \(d.name), so the Transplant from before runs there. \(r.why)") }
        }
    }

    /// Brings a device up to date: the engine, then what is newer here of the games on it.
    func update(_ device: Device, at fixed: NWEndpoint? = nil) async {
        guard !sending else { return }
        job = Job(device: device, title: "Update for \(device.name)", all: true)
        self.fixed = fixed
        await run(asked: true)
    }

    /// Sends the files one after another. Whatever comes between, it goes on from there until it is done or the person stops it.
    func send(_ parcels: [Parcel], title: String, to device: Device, at fixed: NWEndpoint? = nil) async {
        guard !sending, !parcels.isEmpty else { return }
        job = Job(device: device, title: title, app: parcels.first?.kind == .app, parcels: parcels)
        self.fixed = fixed
        await run(asked: true)
    }

    /// asked: the person pressed a button just now.
    private func run(asked: Bool) async {
        while running { try? await Task.sleep(for: .milliseconds(20)) }      // the one that was paused
        guard let device = job?.device, let title = job?.title else { return }
        running = true; stopped = false
        look(true)
        keep()
        let watch = Task {                                  // a connection can stand still without an end
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(5)); if job?.phase == .sending, .now - moved > .seconds(30) { wire?.close() } }
        }
        defer { watch.cancel(); wire = nil; look(false); running = false; if !stopped { keep() } }
        await telling?.value
        var asked = asked, tries = 0, closed = 0, furthest: Int64 = -1
        func wait(_ why: String, _ seconds: Double) async throws {
            if stopped { throw CancellationError() }
            job?.phase = .waiting(why)
            for _ in 0..<Int(seconds * 5) where !stopped { try await Task.sleep(for: .milliseconds(200)) }
            if stopped { throw CancellationError() }
        }
        func near(_ d: Device) async -> NWEndpoint? {
            for _ in 0..<12 where fixed == nil && here[d.id] == nil && !stopped { try? await Task.sleep(for: .milliseconds(250)) }
            return fixed ?? here[d.id]
        }
        do {
            if job?.refreshed == false {
                while true {
                    if let to = await near(device) { await ask(device, at: to); break }
                    try await wait("\(device.name) is not nearby. It goes on when Transplant is open there", 1)
                }
                try await refresh(device)
            }
            while let next = job?.next, let parcels = job?.parcels, next < parcels.count {
                if stopped { throw CancellationError() }
                do {
                    var sums = [Sums]()                                 // of all that is left, so that one connection takes them
                    for p in parcels[next...] {
                        let file = p.file
                        if Sums.known(file) == nil { job?.name = file.lastPathComponent; job?.total = max(1, Unpacked.size(file)); job?.done = 0; job?.phase = .reading }
                        sums.append(try await Task.detached { [weak self] in
                            var said = ContinuousClock.now, stop = false
                            return try Sums.of(file) { stop } news: { at in
                                guard .now - said > .milliseconds(100) else { return }
                                said = .now
                                DispatchQueue.main.sync { MainActor.assumeIsolated { stop = self?.stopped ?? true; if !stop { self?.job?.done = at } } }
                            }
                        }.value)
                        if stopped { throw CancellationError() }
                    }
                    if job?.phase == .reading { job?.phase = .connecting; job?.done = 0 }
                    for _ in 0..<12 where fixed == nil && here[device.id] == nil && !stopped { try await Task.sleep(for: .milliseconds(250)) }
                    guard let endpoint = fixed ?? here[device.id] else {
                        try await wait("\(device.name) is not nearby. It goes on when Transplant is open there", 1); continue
                    }
                    if stocks[device.id] == nil { await ask(device, at: endpoint) }
                    if stopped { throw CancellationError() }
                    let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Sending a game")
                    defer { ProcessInfo.processInfo.endActivity(awake) }
                    let w = Wire(endpoint, Wire.parameters(device, mac: mac.id))
                    wire = w
                    defer { w.close() }
                    try await w.open()
                    try await w.send(["v": 1, "id": mac.id, "name": mac.name, "again": !asked, "new": asked, "pieces": 1])
                    var its = try await w.message()
                    asked = false
                    while its["paused"] as? Bool == true { job?.phase = .waiting("Paused on \(device.name)"); its = try await w.message() }
                    heard(its, from: device)
                    if parcels[next].kind == .app, !(its["takes"] as? [String] ?? []).contains("app") {
                        throw NearbyError.said("The Transplant on \(device.name) is too old to take its own update. Install this one another way, and the next can come like this")
                    }
                    for n in next..<parcels.count {
                        var first: (at: ContinuousClock.Instant, bytes: Int64)?
                        job?.name = parcels[n].file.lastPathComponent; job?.total = max(1, Unpacked.size(parcels[n].file)); job?.done = 0; job?.rate = 0
                        let room = stocks[device.id]?.room(parcels[n]) ?? 0
                        try await Delivery.send(parcels[n], sums: sums[n - next], title: title, part: n + 1, of: parcels.count, room: room, over: w) { at in
                            guard !stopped else { return }
                            moved = .now
                            guard let at else { job?.phase = .checking; return }
                            job?.phase = .sending; job?.done = at
                            if at > furthest { furthest = at; tries = 0 }
                            if let first {
                                let took = (ContinuousClock.now - first.at) / .seconds(1)
                                if took > 0.5 { job?.rate = Double(at - first.bytes) / took }
                            } else { first = (.now, at) }
                        }
                        if stopped { throw CancellationError() }
                        if parcels[n].kind == .engine {
                            w.close()
                            try await started(device, made: Int64(parcels[n].version) ?? 0, wait: wait)
                            stocks[device.id] = nil
                        }
                        job?.next = n + 1; furthest = -1; closed = 0
                        keep()
                        if parcels[n].kind == .engine { break }         // the rest goes to the new one, over a new connection
                    }
                } catch NearbyError.lost where !stopped {
                    if job?.phase == .checking {
                        closed += 1
                        if closed > 2 { throw NearbyError.said("Transplant closed on \(device.name) each time it added \(job?.name ?? title). All of it is there, so it is not sent again. Its Live Log says why it closed") }
                    }
                    tries += 1
                    try await wait("The connection to \(device.name) was lost. It goes on by itself", Double(min(2 * tries, 15)))
                } catch NearbyError.later(let why) where !stopped { try await wait(why, 5) }
            }
            if job?.parcels.isEmpty == true, let note = job?.note, !note.isEmpty { throw NearbyError.said(note) }
            job?.phase = .done
            stocks[device.id] = nil
            let to = fixed ?? here[device.id]
            Task { await ask(device, at: to) }
        } catch {
            if !stopped { job?.phase = .failed(error.localizedDescription) }
        }
    }

    // MARK: covers and names

    /// The covers of the games here, by bundle ID: when each was chosen, in ms since 1970, less than 0 if it was taken away then.
    /// The app sets these, and take stores one that a device has later, or takes it away without data.
    @ObservationIgnored var covers: (() -> [String: Int64])?
    @ObservationIgnored var cover: (String) -> Data? = { _ in nil }
    @ObservationIgnored var takeCover: (String, Data?, Int64) -> Void = { _, _, _ in }
    /// What the person calls each game that was ever renamed here, and what stores a later one from a device.
    @ObservationIgnored var names: () -> [String: GameName] = { [:] }
    @ObservationIgnored var takeName: (String, GameName) -> Void = { _, _ in }
    @ObservationIgnored private var covering = Set<String>()

    /// For as long as the device is near, so that a cover changed on one side is on the other within a second.
    func keepCovers(_ id: String, at fixed: NWEndpoint? = nil) {
        guard covers != nil, let d = devices.first(where: { $0.id == id }), covering.insert(id).inserted else { return }
        Task {
            while let to = fixed ?? here[id], devices.contains(d) {
                await shareCovers(d, to)
                try? await Task.sleep(for: .seconds(1))
            }
            covering.remove(id)
        }
    }
    private func shareCovers(_ d: Device, _ to: NWEndpoint) async {
        let w = Wire(to, Wire.parameters(d, mac: mac.id))
        var its = [String: Int64](), told: [String: Int64]?, toldNames: [String: GameName]?
        func compare() async throws {
            let mine = covers?() ?? [:], called = names()
            if mine != told || called != toldNames {
                told = mine; toldNames = called
                try await w.send(["op": "covers", "games": mine, "names": called.mapValues { ["name": $0.name, "at": $0.at] as [String: Any] }])
            }
            for (game, at) in mine where at.magnitude > (its[game] ?? at).magnitude {
                let data = at > 0 ? cover(game) : nil
                guard at < 0 || (data.map { !$0.isEmpty && $0.count <= 8 << 20 } ?? false) else { continue }
                its[game] = at
                try await w.send(["op": "cover", "game": game, "at": at, "size": data?.count ?? 0], and: data ?? Data())
            }
        }
        guard (try? await w.open()) != nil, (try? await w.send(["v": 1, "id": mac.id, "name": mac.name, "for": "covers"])) != nil, (try? await w.message()) != nil else { w.close(); return }
        let look = Task {
            while !Task.isCancelled, devices.contains(d) {
                do { try await compare() } catch { break }
                try? await Task.sleep(for: .seconds(1))
            }
            w.close()
        }
        while let m = try? await w.message() {
            if m["op"] as? String == "covers", let games = m["games"] as? [String: NSNumber] {
                its = games.mapValues(\.int64Value)
                let mine = covers?() ?? [:], called = names()
                for (game, n) in m["names"] as? [String: [String: Any]] ?? [:] {
                    guard mine[game] != nil, let name = n["name"] as? String, name.count <= 200, let at = (n["at"] as? NSNumber)?.int64Value, at > called[game]?.at ?? 0 else { continue }
                    takeName(game, GameName(name: name, at: at))
                }
                if (try? await compare()) == nil { break }
            } else if m["op"] as? String == "cover", let game = m["game"] as? String, let at = (m["at"] as? NSNumber)?.int64Value, at != 0,
                      let size = (m["size"] as? NSNumber)?.intValue, (0...(8 << 20)).contains(size), (size > 0) == (at > 0) {
                guard let data = size > 0 ? try? await w.bytes(size) : Data() else { break }
                its[game] = at
                if let mine = covers?()[game], at.magnitude > mine.magnitude { takeCover(game, size > 0 ? data : nil, at) }
            } else { break }
        }
        look.cancel()
        w.close()
    }

    // MARK: room on a device

    private(set) var stocks = [String: Stock]()
    func show(stock: Stock, of d: Device) { stocks[d.id] = stock }
    /// Asks a device how much is free there.
    func ask(_ d: Device, at to: NWEndpoint? = nil) async {
        guard let to = to ?? here[d.id] else { return }
        let w = Wire(to, Wire.parameters(d, mac: mac.id)), late = Task { try? await Task.sleep(for: .seconds(15)); w.close() }
        defer { w.close(); late.cancel() }
        guard (try? await w.open()) != nil, (try? await w.send(["v": 1, "id": mac.id, "name": mac.name, "for": "about"])) != nil, let m = try? await w.message() else { return }
        heard(m, from: d)
        if let s = Stock(m) { stocks[d.id] = s }
    }
}

/// The log of a device, line by line as it is written there, and kept in a file on this Mac. Nothing is lost when the connection
/// is: the device goes on from what is here, and sends the end of a run that crashed once Transplant is open there again.
@MainActor @Observable final class DeviceLog {
    enum State: Equatable { case off, away, connecting, live, notAllowed, tooOld, failed(String) }
    private(set) var state = State.off
    private(set) var lines = [String]()                 // the last ones; the file has all
    private(set) var total = 0                          // all that ever came, to know what is new
    private(set) var file: URL?
    let device: Device
    private unowned let nearby: Nearby
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var run = ""
    @ObservationIgnored private var at: Int64 = 0
    @ObservationIgnored private var rest = Data()
    static let most = 5000

    init(_ d: Device, _ n: Nearby) { device = d; nearby = n }

    static var folder: URL { ProcessInfo.processInfo.environment["TRANSPLANT_LOGS"].map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: Places.now.logs) }

    var on: Bool { task != nil }
    func follow(_ yes: Bool, at fixed: NWEndpoint? = nil) {
        if !yes { task?.cancel(); task = nil; state = .off; return }
        guard task == nil else { return }
        task = Task { [weak self] in
            self?.nearby.look(true)
            while !Task.isCancelled {
                guard let self else { return }
                if let to = fixed ?? self.nearby.here[self.device.id] { await self.listen(to) } else { self.state = .away }
                try? await Task.sleep(for: .seconds(self.state == .away ? 1 : 2))
            }
            self?.nearby.look(false)
        }
    }
    func clear() { lines = [] }
    func show(_ made: [String]) { lines = made; total = made.count; state = .live }

    private func listen(_ to: NWEndpoint) async {
        if state == .off || state == .away { state = .connecting }
        let w = Wire(to, Wire.parameters(device, mac: nearby.mac.id))
        await withTaskCancellationHandler {
            defer { w.close() }
            do {
                try await w.open()
                try await w.send(["v": 1, "id": nearby.mac.id, "name": nearby.mac.name, "for": "watch", "run": run, "from": at])
                let hello = try await w.message()
                nearby.heard(hello, from: device)
                guard let may = hello["log"] as? Bool else { state = .tooOld; return }
                guard may else { state = .notAllowed; return }
                state = .live
                while !Task.isCancelled {
                    let m = try await w.message()
                    guard let r = m["run"] as? String, let n = (m["at"] as? NSNumber)?.int64Value, let d = (m["bytes"] as? String).flatMap({ Data(base64Encoded: $0) }) else { throw NearbyError.lost }
                    take(d, run: r, at: n)
                }
            } catch NearbyError.strange { state = .failed(NearbyError.strange.localizedDescription) } catch { if !Task.isCancelled { state = .away } }
        } onCancel: { w.close() }
    }
    private func take(_ d: Data, run r: String, at n: Int64) {
        if r != run {
            if !rest.isEmpty { add([String(decoding: rest, as: UTF8.self)]); rest = Data() }
            if !run.isEmpty { add(["", "Transplant was opened again", ""]) }
            run = r
            begin()
        } else if n != at { add(["", "Some lines are missing here", ""]); rest = Data() }
        at = n + Int64(d.count)
        if let file, let f = try? FileHandle(forWritingTo: file) { _ = try? f.seekToEnd(); try? f.write(contentsOf: d); try? f.close() }
        rest += d
        guard let end = rest.lastIndex(of: 10) else { return }
        add(String(decoding: rest[rest.startIndex..<end], as: UTF8.self).components(separatedBy: "\n"))
        rest = Data(rest[rest.index(after: end)...])
    }
    private func add(_ new: [String]) {
        lines += new; total += new.count
        if lines.count > Self.most { lines.removeFirst(lines.count - Self.most) }
    }
    /// A file for each run. The last 30 stay.
    private func begin() {
        let m = FileManager.default, f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        try? m.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let name = device.name.replacing("/", with: "-").replacing(":", with: "-")
        let u = Self.folder.appending(path: "\(f.string(from: .now)) \(name) \(run.prefix(4)).log")
        file = m.createFile(atPath: u.path, contents: nil, attributes: [.posixPermissions: 0o600]) ? u : nil
        let old = ((try? m.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "log" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        old.dropFirst(30).forEach { try? m.removeItem(at: $0) }
    }
}
