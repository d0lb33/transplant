// A newer version of this app: reading about it, checking whose it is, fetching it, and putting it in this one's place. Nothing here needs
// the rest of the app: tests/ios/update_probe.swift runs it with made-up releases. Updates.swift says when, and shows it.
import CryptoKit
import Foundation

/// What a release says about itself (release.py). It is only read after its signature was checked.
struct Update: Codable, Equatable, Sendable {
    struct Change: Codable, Equatable, Sendable { var build: Int, text: String }
    var version: String, build: Int, system: String, url: URL, size: Int64, sha256: String, unpacked: Int64, page: URL, changes: [Change]

    enum Problem: LocalizedError, Equatable {
        case offline(String), notOurs, damaged, room(Int64), place(String), broken(String)
        var errorDescription: String? {
            switch self {
            case .offline(let why): "Transplant could not reach GitHub. \(why)"
            case .notOurs: "What GitHub sent is not signed by this project, so Transplant did not use it."
            case .damaged: "The download arrived damaged. Try again."
            case .room(let need): "The update needs \(need.formatted(.byteCount(style: .file))) of free space for a moment."
            case .place(let folder): "Transplant may not change the folder it is in (\(folder)). Download the new version and drag it to Applications yourself."
            case .broken(let why): "The new version did not pass its checks, so Transplant stays as it is. \(why)"
            }
        }
    }

    /// Everything since the version that someone has, the newest first.
    func changes(since mine: Int) -> [String] { changes.filter { $0.build > mine }.map(\.text) }
    func runs(on v: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        let need = system.split(separator: ".").map { Int($0) ?? 0 } + [0, 0], have = [v.majorVersion, v.minorVersion, v.patchVersion]
        return !have.lexicographicallyPrecedes(need.prefix(3))
    }

    private struct Signed: Decodable { var update: Data, signature: Data }
    static func read(_ data: Data, key: String) throws -> Update {
        guard let signed = try? JSONDecoder().decode(Signed.self, from: data), let raw = Data(base64Encoded: key), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              key.isValidSignature(signed.signature, for: signed.update), let update = try? JSONDecoder().decode(Update.self, from: signed.update) else { throw Problem.notOurs }
        return update
    }

    /// Without cookies, a cache or anything else that is kept. GitHub gets the address of this Mac, as from every visit, and "Transplant".
    private static func session(_ delegate: URLSessionDelegate? = nil) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.httpAdditionalHeaders = ["User-Agent": "Transplant", "Accept-Language": "en"]; c.httpCookieStorage = nil; c.urlCache = nil
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c, delegate: delegate, delegateQueue: nil)
    }
    private static func good(_ r: URLResponse) throws { if let r = r as? HTTPURLResponse, r.statusCode != 200 { throw Problem.offline("It answered with \(r.statusCode).") } }

    static func newest(_ feed: URL, key: String) async throws -> Update {
        let s = session(); defer { s.finishTasksAndInvalidate() }
        let data: Data
        do { let (d, r) = try await s.data(from: feed); try good(r); data = d } catch let e as URLError where e.code != .cancelled { throw Problem.offline(e.localizedDescription) }
        return try read(data, key: key)
    }

    // MARK: getting it

    private final class Progress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let to: URL, limit: Int64, tell: @Sendable (Int64) -> Void
        var done: CheckedContinuation<Void, Error>?, moved: Error?
        init(to: URL, limit: Int64, tell: @escaping @Sendable (Int64) -> Void) { self.to = to; self.limit = limit; self.tell = tell }
        func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten n: Int64, totalBytesExpectedToWrite: Int64) {
            if n > limit { moved = Problem.damaged; t.cancel() } else { tell(n) }
        }
        func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo at: URL) {
            do { if let r = t.response { try good(r) }; try FileManager.default.moveItem(at: at, to: to) } catch { moved = error }
        }
        func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
            if let e = moved ?? e { done?.resume(throwing: e) } else { done?.resume() }
            done = nil
        }
    }

    /// A new folder on the disk of the app, so that the two can change places at once. Nothing else is in it.
    static func folder(for app: URL) throws -> URL {
        let parent = app.deletingLastPathComponent()
        guard access(parent.path, W_OK) == 0, access(app.path, W_OK) == 0 else { throw Problem.place(parent.path) }
        do { return try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true) } catch { throw Problem.place(parent.path) }
    }

    /// Fetches the new app into a folder and returns it, unpacked and checked. The app that runs is only read.
    func get(into folder: URL, mine: URL, tell: @escaping @Sendable (Int64) -> Void = { _ in }) async throws -> URL {
        let need = size + unpacked + 200_000_000
        if let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free > 0, free < need { throw Problem.room(need) }
        let zip = folder.appending(path: "Transplant.zip"), progress = Progress(to: zip, limit: size, tell: tell), s = Self.session(progress)
        defer { s.invalidateAndCancel() }
        let task = s.downloadTask(with: url)
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { c in progress.done = c; task.resume() }
            } onCancel: { task.cancel() }
        } catch let e as URLError { if e.code == .cancelled { throw CancellationError() }; throw Problem.offline(e.localizedDescription) }
        return try await Task.detached { try unpack(zip, in: folder, mine: mine) }.value
    }

    private func unpack(_ zip: URL, in folder: URL, mine: URL) throws -> URL {
        guard try zip.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) == size, try Self.sum(zip) == sha256 else { throw Problem.damaged }
        let out = folder.appending(path: "New")
        if let why = Self.run("/usr/bin/ditto", ["-xk", zip.path, out.path]) { throw Problem.broken(why) }
        try? FileManager.default.removeItem(at: zip)
        guard let app = try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }) else { throw Problem.broken("There is no app in it.") }
        try check(app, mine: mine)
        return app
    }

    /// It has to be this app, newer, whole, and able to start on this Mac.
    func check(_ app: URL, mine: URL) throws {
        let new = Self.info(app), old = Self.info(mine)
        guard let id = new["CFBundleIdentifier"] as? String, id == old["CFBundleIdentifier"] as? String else { throw Problem.broken("It is another app.") }
        guard new["CFBundleVersion"] as? String == String(build), build > Int(old["CFBundleVersion"] as? String ?? "") ?? .max else { throw Problem.broken("It is not newer.") }
        if let why = Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) { throw Problem.broken(why) }
        if let why = Self.run(app.path + "/Contents/MacOS/" + (new["CFBundleExecutable"] as? String ?? ""), ["--version"], says: version) { throw Problem.broken(why) }
    }

    static func info(_ app: URL) -> [String: Any] {
        (try? Data(contentsOf: app.appending(path: "Contents/Info.plist"))).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
    }
    static func sum(_ file: URL) throws -> String {
        let f = try FileHandle(forReadingFrom: file); defer { try? f.close() }
        var h = SHA256()
        while let d = try f.read(upToCount: 1 << 22), !d.isEmpty { h.update(data: d) }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
    /// Nil when it ended well, else what it said. A program that does not end within a minute has failed.
    private static func run(_ path: String, _ arguments: [String], says: String? = nil) -> String? {
        let p = Process(), out = Pipe(), ended = DispatchSemaphore(value: 0)
        p.executableURL = URL(fileURLWithPath: path); p.arguments = arguments
        p.standardOutput = out; p.standardError = out; p.standardInput = FileHandle.nullDevice
        p.terminationHandler = { _ in ended.signal() }
        do { try p.run() } catch { return error.localizedDescription }
        let late = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: late)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        ended.wait(); late.cancel()
        if p.terminationStatus == 0, says == nil || says == text { return nil }
        return text.isEmpty ? "\(p.executableURL!.lastPathComponent) ended with \(p.terminationStatus)." : String(text.suffix(300))
    }

    // MARK: taking its place

    /// The new app is where the old one was, and the old one where the new one was. One of the two is always there.
    static func swap(_ new: URL, _ app: URL) throws {
        if renamex_np(new.path, app.path, UInt32(RENAME_SWAP)) == 0 { return }
        let why = errno
        guard why == ENOTSUP || why == EINVAL else { throw Problem.place(app.deletingLastPathComponent().path) }
        let aside = new.deletingLastPathComponent().appending(path: "Old.app")         // a disk that cannot swap
        guard rename(app.path, aside.path) == 0 else { throw Problem.place(app.deletingLastPathComponent().path) }
        guard rename(new.path, app.path) == 0 else { rename(aside.path, app.path); throw Problem.place(app.deletingLastPathComponent().path) }
        rename(aside.path, new.path)
    }

    /// Waits until this app has ended, opens the new one and removes the old. If the new one does not open, the old one is put back.
    static func reopen(_ app: URL, old: URL, folder: URL, after pid: Int32 = getpid(), with open: String = "/usr/bin/open") throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", """
            while kill -0 "$1" 2>/dev/null; do sleep 0.1; done
            if ! "$5" "$2"; then mv "$2" "$4/Failed.app" && mv "$3" "$2"; "$5" "$2"; fi
            rm -rf "$4"
            """, "sh", String(pid), app.path, old.path, folder.path, open]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
    }
}
