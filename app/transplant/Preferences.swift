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
    @State private var clearing = false
    var body: some View {
        Form {
            Section {
                FolderCard(plain: true)
            } header: { Text("Transplant folder") } footer: {
                Text("Moving it takes your games, settings and builds along. Nothing has to be built again. Saves are kept by macOS with each game and do not move.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section("In the folder") {
                size("Your games", "The copies Transplant works with, and their zips", folder.sizes?.games)
                size("Builds", "The apps and packages made from them", folder.sizes?.builds)
                LabeledContent {
                    HStack {
                        if folder.clearing { ProgressView().controlSize(.small) } else { amount(folder.sizes?.cache) }
                        Button("Clear…") { clearing = true }.disabled(folder.clearing || folder.sizes?.cache == 0)
                    }
                } label: { Text("Build cache"); Text("Finished pieces of builds, so that the next one is quicker. Safe to clear") }
                Picker(selection: Binding { folder.cacheGB ?? 0 } set: { folder.cacheGB = $0 == 0 ? nil : $0 }) {
                    Text("Automatic").tag(0)
                    Divider()
                    ForEach([10, 20, 40, 60, 100, 200], id: \.self) { Text("\($0) GB").tag($0) }
                } label: { Text("Largest cache"); Text("The oldest pieces go first. Automatic now allows \(folder.place.cacheLimit.formatted(.byteCount(style: .memory)))") }
            }
        }
        .formStyle(.grouped)
        .task { await folder.measure() }
        .confirmationDialog("Clear the build cache?", isPresented: $clearing) {
            Button("Clear Cache", role: .destructive) { Task { await folder.clearCache() } }
        } message: { Text("Your games, builds, settings and saves stay. The next build of each game takes as long as the first one did.") }
    }
    private func size(_ title: String, _ about: String, _ n: Int64?) -> some View { LabeledContent { amount(n) } label: { Text(title); Text(about) } }
    @ViewBuilder private func amount(_ n: Int64?) -> some View { if let n { Text(n.formatted(.byteCount(style: .file))).monospacedDigit() } else { ProgressView().controlSize(.small) } }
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
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
