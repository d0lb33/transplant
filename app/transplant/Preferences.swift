// The Settings window: where everything is and how much room it takes, what this Mac needs, and what is in this app.
import SwiftUI

struct Preferences: View {
    @AppStorage("settingsTab") private var tab = "storage"
    var body: some View {
        TabView(selection: $tab) {
            StorageTab().tabItem { Label("Storage", systemImage: "internaldrive") }.tag("storage")
            MacTab().tabItem { Label("This Mac", systemImage: "macbook") }.tag("mac")
            AboutTab().tabItem { Label("About", systemImage: "info.circle") }.tag("about")
        }
        .frame(width: 580, height: 520)
    }
}

struct StorageTab: View {
    var folder = SharedFolder.shared
    var body: some View {
        Form {
            Section {
                FolderCard(plain: true)
            } header: { Text("Transplant folder") } footer: {
                Text("Moving it takes your games, settings and builds along. Nothing has to be built again. Saves are kept by macOS with each game and do not move.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                LabeledContent {
                    Button("Show Storage") { Delegate.library.showStorage() }
                } label: { Text("What takes room"); Text("Each game's files, zips and builds, and the build cache with its limit") }
            }
        }
        .formStyle(.grouped)
    }
}

struct MacTab: View {
    var body: some View { Checklist() }
}

struct AboutTab: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112).accessibilityHidden(true)
            Text("Transplant").font(.system(size: 24, weight: .black).width(.expanded))
            Text("Version \(Places.version)").foregroundStyle(.secondary).textSelection(.enabled)
            Text("Transplant is based on DAISY by NullMoth Systems, and is free for noncommercial use. It has no connection to Apple, Microsoft, Valve or the makers of any game. Use it with games you own.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 400).padding(.top, 6)
            HStack {
                Button("Licenses") { NSWorkspace.shared.open(Bundle.main.resourceURL!.appending(path: "Licenses")) }
                Link("Project Page", destination: URL(string: "https://github.com/d0lb33/transplant")!)
            }
            .padding(.top, 8)
            UpdateSettings().padding(.top, 14)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
