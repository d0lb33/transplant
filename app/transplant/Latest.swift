// Transplant Dev: opens Transplant as the checkout has it now (latest.py). It shows itself only when that takes a while.
import SwiftUI

@MainActor @Observable final class Latest {
    var line = ""
    var problem: String?
    static let root = URL(filePath: Bundle.main.object(forInfoDictionaryKey: "TransplantCheckout") as? String ?? "/")
    static let folder = root.appending(path: "build/latest")
    private var window: NSWindow?

    func start(_ arguments: [String] = []) {
        line = ""; problem = nil
        let script = Self.root.appending(path: "app/transplant/latest.py")
        guard FileManager.default.fileExists(atPath: script.path) else { fail("The code of Transplant is not at \(Self.root.path) any more."); return }
        let p = Process(), out = Pipe()
        p.executableURL = URL(filePath: "/usr/bin/python3"); p.arguments = ["-B", script.path] + arguments
        p.standardOutput = out; p.standardError = out; p.standardInput = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            guard let last = String(decoding: data, as: UTF8.self).split(separator: "\n").last.map(String.init) else { return }
            Task { @MainActor in self.line = last; self.show() }
        }
        p.terminationHandler = { p in
            let ok = p.terminationStatus == 0
            Task { @MainActor in
                if ok { NSApp.terminate(nil); return }
                try? await Task.sleep(for: .milliseconds(200))       // for its last line
                self.fail(self.line.isEmpty ? "Transplant could not be opened." : self.line)
            }
        }
        do { try p.run() } catch { fail(error.localizedDescription) }
    }
    private func fail(_ why: String) { problem = why; show() }
    private func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: LatestView(latest: self)))
            w.title = "Transplant Dev"; w.styleMask = [.titled, .closable]; w.isReleasedWhenClosed = false
            w.center(); window = w
        }
        window?.makeKeyAndOrderFront(nil); NSApp.activate()
    }
}

struct LatestView: View {
    var latest: Latest
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let problem = latest.problem {
                Text(problem).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Show Log") { NSWorkspace.shared.open(Latest.folder.appending(path: "log.txt")) }
                    Spacer()
                    Button("Close") { NSApp.terminate(nil) }.keyboardShortcut(.cancelAction)
                    Button("Open the Last One") { latest.start(["--last"]) }.keyboardShortcut(.defaultAction)
                }
            } else {
                Text(latest.line).font(.headline)
                ProgressView().progressViewStyle(.linear)
                Text("Your current version stays until the new one is ready.").font(.callout).foregroundStyle(.secondary)
            }
        }.padding(20).frame(width: 400)
    }
}

@MainActor final class LatestDelegate: NSObject, NSApplicationDelegate {
    let latest = Latest()
    func applicationDidFinishLaunching(_ n: Notification) { latest.start() }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

@main struct LatestMain {
    static func main() {
        let app = NSApplication.shared, delegate = LatestDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
