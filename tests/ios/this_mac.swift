// Prints what app/transplant/ThisMac.swift says about a made-up Mac: this_mac <folder> <selected developer folder or -> <free bytes> <steam>
import Foundation
/// Stands in for Places.swift, which asks the tools inside the app.
enum Places { static let now = (home: "/", 0), engine = URL(fileURLWithPath: "/nowhere") }
@main enum Probe {
    static func main() {
        let a = CommandLine.arguments
        var m = MacPlaces()
        m.rosetta = FileManager.default.fileExists(atPath: a[1] + "/rosetta"); m.applications = [a[1] + "/Applications"]; m.selected = a[2] == "-" ? nil : a[2]; m.others = []
        m.room = Int64(a[3]); m.steam = a[4] == "none" ? nil : URL(fileURLWithPath: "/Steam.app"); m.steamOpen = a[4] == "open"
        for n in m.needs() {
            var does = ""
            switch n.action { case .page(let w, let u): does = "\(w) \(u.host() ?? "")"; case .open(let w, _): does = w; case nil: break }
            print(n.kind.rawValue, n.state, does, separator: "|")
        }
        print("developer", m.developer?.replacingOccurrences(of: a[1], with: "") ?? "none", separator: "|")
    }
}
