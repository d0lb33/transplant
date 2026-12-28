// The first run: what Transplant does, what this Mac needs, where games go, and the first game. Then an empty library, and the
// pages for when the app cannot start its work yet.
import SwiftUI

struct Welcome: View {
    var library: Library
    var over: Bool                  // something is held over the window
    var done: () -> Void
    @State var step = 0
    @Environment(\.accessibilityReduceMotion) private var still
    private let steps = 4

    var body: some View {
        GeometryReader { g in
            HStack(spacing: 0) {
                Sunrise(grown: step == 0 ? 0 : step < 3 ? 1 : 2).frame(width: min(g.size.width * 0.38, 440)).ignoresSafeArea()
                VStack(spacing: 0) {
                    ScrollView {
                        Group {
                            switch step {
                            case 0: hello
                            case 1: ready
                            case 2: place
                            default: first
                            }
                        }
                        .frame(maxWidth: 520, alignment: .leading).padding(.horizontal, 36).padding(.top, 40).padding(.bottom, 16)
                        .frame(maxWidth: .infinity, minHeight: max(0, g.size.height - 76), alignment: .center)
                        .id(step).transition(still ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    controls.padding(.horizontal, 28).padding(.vertical, 18)
                }
            }
        }
        .modifier(ClearToolbar())
        .navigationTitle("")
#if SNAPSHOT
        .onAppear { if Demo.on { step = Snapshot.step } }
#endif
    }

    private var controls: some View {
        HStack {
            if step > 0 { Button("Back") { go(-1) }.controlSize(.large) }
            Spacer()
            HStack(spacing: 7) { ForEach(0..<steps, id: \.self) { Circle().fill($0 == step ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary)).frame(width: 7, height: 7) } }
                .accessibilityElement().accessibilityLabel("Step \(step + 1) of \(steps)")
            Spacer()
            if step < steps - 1 { Button("Continue") { go(1) }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction) }
            else { Button("Look Around First", action: done).controlSize(.large) }
        }
    }
    private func go(_ by: Int) { withAnimation(.smooth(duration: 0.35)) { step += by } }

    private func title(_ text: String, _ under: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).font(.system(size: 30, weight: .black).width(.expanded)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            Text(under).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 22)
    }

    private var hello: some View {
        VStack(alignment: .leading, spacing: 18) {
            title("Give Your Games a New Home", "Transplant turns Windows games you own into apps for this Mac, your iPhone and your iPad.").padding(.bottom, -8)
            Point("square.and.arrow.down", "Add a game", "Drop in the folder of a Windows game, or a Mac game. Transplant looks through it and picks settings for you.")
            Point("hammer", "Build it once", "Building translates the game for Apple’s chips. A small game takes minutes, and a very large one can take hours.")
            Point("play", "Play", "Open it here, or send it to your iPhone or iPad over Wi-Fi. Touch controls and game controllers work.")
            Text("Transplant comes with no games, and not every game works. Games with anti-cheat software usually do not.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 0) {
            title("Get This Mac Ready", "Transplant uses Xcode, Apple’s free tool for making apps. You never have to write any code.")
            VStack(spacing: 0) {
                let needs = ThisMac.shared.needs
                if needs.isEmpty { HStack { ProgressView().controlSize(.small); Text("Checking this Mac").foregroundStyle(.secondary) }.padding(14).frame(maxWidth: .infinity, alignment: .leading) }
                ForEach(needs) { n in
                    NeedRow(need: n).padding(.horizontal, 14).padding(.vertical, 7)
                    if n != needs.last { Divider().padding(.leading, 52) }
                }
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text(ThisMac.shared.missing.isEmpty ? "You can check this again at any time in Settings." : "This page checks again by itself. You can continue now and add a game while Xcode downloads.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
        }
        .task { while !Task.isCancelled { await ThisMac.shared.look(); try? await Task.sleep(for: .seconds(3)) } }
    }

    private var place: some View {
        VStack(alignment: .leading, spacing: 18) {
            title("One Folder for Everything", "Your games, their settings and what Transplant builds stay together, where you can see them.").padding(.bottom, -8)
            FolderCard()
            Point("externaldrive", "Short on space?", "Put the folder on an external drive, now or later. Transplant moves everything and keeps your builds.")
            Point("hand.raised", "Your own copy is safe", "Transplant never changes the game folder you drop in. It works with its own copy.")
        }
    }

    private var first: some View {
        VStack(alignment: .leading, spacing: 18) {
            title("Plant Your First Game", "Pick a small game to begin with. It is the quickest way to see how this works.").padding(.bottom, -8)
            DropCard(library: library, over: over)
            if library.hasSample {
                HStack(spacing: 12) {
                    Image(systemName: "leaf.fill").font(.title2).foregroundStyle(.green).frame(width: 30).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No game at hand?").fontWeight(.semibold)
                        Text("Try Little Sprout, a tiny Windows game made for Transplant.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("Try It") { library.addSample() }.disabled(library.adding != nil)
                }
                .card()
            }
        }
    }
}

/// One thing to know, with a picture.
struct Point: View {
    var symbol: String, title: String, text: String
    init(_ symbol: String, _ title: String, _ text: String) { self.symbol = symbol; self.title = title; self.text = text }
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Where the shared folder is, and moving it.
struct FolderCard: View {
    var folder = SharedFolder.shared, plain = false      // plain: in a form, which has a ground of its own
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: Disk.name(of: folder.place.home) == nil ? "folder.fill" : "externaldrive.fill").font(.title2).foregroundStyle(.tint).frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text((folder.place.home as NSString).abbreviatingWithTildeInPath).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(folder.place.home)
                    Text(free).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if FileManager.default.fileExists(atPath: folder.place.home) { Button("Show") { NSWorkspace.shared.open(URL(fileURLWithPath: folder.place.home)) } }
                Button("Change…") { folder.choose() }.disabled(folder.moving)
            }
            if folder.moving {
                ProgressView(value: folder.fraction)
                HStack { Text(folder.words).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle); Spacer(); Button("Stop") { folder.stopMoving() } }
            }
            if !folder.problem.isEmpty { Label(folder.problem, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor).font(.callout).fixedSize(horizontal: false, vertical: true) }
        }
        .modifier(Ground(plain: plain))
    }
    private struct Ground: ViewModifier { var plain: Bool; func body(content: Content) -> some View { if plain { content.padding(.vertical, 4) } else { content.card() } } }
    private var free: String {
        var at = URL(fileURLWithPath: folder.place.home)
        while !FileManager.default.fileExists(atPath: at.path), at.path != "/" { at.deleteLastPathComponent() }
        return (Disk.name(of: folder.place.home) ?? "On this Mac") + (Disk.free(at).map { ", \($0.formatted(.byteCount(style: .file))) free" } ?? "")
    }
}

/// Where a game can be dropped. The whole window takes it: this shows it.
struct DropCard: View {
    var library: Library, over: Bool
    var body: some View {
        VStack(spacing: 10) {
            if let name = library.adding {
                ProgressView()
                Text("Looking through \(name)").font(.headline)
                Text("Finding its program and picking settings").foregroundStyle(.secondary)
            } else {
                Image(systemName: over ? "arrow.down.circle.fill" : "arrow.down.circle").font(.system(size: 34)).foregroundStyle(.tint).accessibilityHidden(true)
                Text(over ? "Drop it here" : "Drop a game here").font(.headline)
                Text("The game’s own folder, with its .exe inside. Or a Mac game as an app, ZIP or DMG.").foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button("Choose Game…") { library.choose() }.modifier(MainButton()).padding(.top, 4)
            }
        }
        .padding(22).frame(maxWidth: .infinity, minHeight: 190)
        .background(.quaternary.opacity(over ? 0.9 : 0.4), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(over ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary), style: StrokeStyle(lineWidth: 2, dash: [7, 6])) }
    }
}

/// The library without a game in it.
struct EmptyLibrary: View {
    var library: Library
    var body: some View {
        VStack(spacing: 18) {
            Sprout(grown: 1).frame(width: 150)
            Text("Your Library Is Ready").font(.system(size: 26, weight: .black).width(.expanded))
            DropCard(library: library, over: false).frame(maxWidth: 440)
            if library.hasSample { Button("Or try the sample game") { library.addSample() }.buttonStyle(.link).disabled(library.adding != nil) }
        }
        .padding(30)
    }
}

/// In place of everything while the shared folder cannot be used, or the app is not in Applications yet.
struct BlockedPage: View {
    var symbol: String, title: String, text: String, again: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 48)).foregroundStyle(.tint).accessibilityHidden(true)
            Text(title).font(.system(size: 26, weight: .black).width(.expanded)).multilineTextAlignment(.center)
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440).textSelection(.enabled)
            HStack {
                if let again { Button("Try Again", action: again).modifier(MainButton()) }
                Button("Quit") { NSApp.terminate(nil) }.controlSize(.extraLarge)
            }
            .padding(.top, 6)
        }
        .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
