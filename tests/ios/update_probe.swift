// Runs app/transplant/Update.swift as the app does, with made-up releases: test_updates.py. It prints what happened.
//   key                                       a new key: its private and its public half
//   look <feed> <key> <build> [<macOS>]       the newest version, whether this Mac runs it, and what changed since a build
//   install <feed> <key> <app> <open>         the whole update of an app. <open> stands in for /usr/bin/open
import CryptoKit
import Foundation

@main enum Probe {
    static func main() async {
        let a = CommandLine.arguments
        do {
            switch a[1] {
            case "key":
                let k = Curve25519.Signing.PrivateKey()
                print(k.rawRepresentation.base64EncodedString()); print(k.publicKey.rawRepresentation.base64EncodedString())
            case "look":
                let u = try await Update.newest(URL(string: a[2])!, key: a[3])
                let on = a.count > 5 ? a[5].split(separator: ".").map { Int($0)! } : [99, 0, 0]
                print(u.version, u.runs(on: .init(majorVersion: on[0], minorVersion: on[1], patchVersion: on[2])) ? "runs" : "too new"); u.changes(since: Int(a[4])!).forEach { print("-", $0) }
            default:
                let u = try await Update.newest(URL(string: a[2])!, key: a[3]), app = URL(fileURLWithPath: a[4])
                let folder = try Update.folder(for: app)
                print("folder", folder.path)
                do {
                    let new = try await u.get(into: folder, mine: app)
                    try Update.swap(new, app)
                    try Update.reopen(app, old: new, folder: folder, with: a[5])
                    print("installed", u.version)
                } catch { try? FileManager.default.removeItem(at: folder); throw error }
            }
        } catch let e as Update.Problem {
            print("problem", String(describing: e).split(separator: "(")[0]); print(e.localizedDescription)
        } catch { print("other", error) }
    }
}
