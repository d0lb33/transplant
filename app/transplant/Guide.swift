// Help > Transplant Guide: how things work, in plain words, with the steps for an iPhone or iPad.
import SwiftUI

struct Topic: Identifiable, Hashable {
    enum Part: Hashable { case text(String), step(Int, String, String), point(String, String, String), note(String) }
    var id: String, title: String, symbol: String, parts: [Part]

    static let all = [
        Topic(id: "how", title: "How It Works", symbol: "leaf", parts: [
            .text("A Windows game is written for a kind of processor and a system that your Mac, iPhone and iPad do not have. Transplant reads the game’s program, translates it for Apple’s chips, and puts it together with its own version of the parts of Windows that games use. The result is an app."),
            .text("All of that happens before you play. The finished game runs directly on the device, without Windows and without an emulator."),
            .step(1, "Add", "Drop the game’s folder on the window. Transplant makes its own copy and picks settings."),
            .step(2, "Build", "Press Build on the game’s page. You can keep using your Mac. If you stop, the next build goes on with the finished pieces."),
            .step(3, "Play", "Press Play, or send the game to your iPhone or iPad."),
            .note("Not every game works yet. Games that need anti-cheat software, or an online service that checks the original program, usually do not.")]),
        Topic(id: "add", title: "Adding a Game", symbol: "plus.square", parts: [
            .text("Transplant needs the installed game: the folder with its .exe file and everything around it. An installer such as setup.exe is not enough."),
            .point("folder", "From a Windows PC", "Copy the game’s whole folder to your Mac or to a drive. For a Steam game on Windows, right-click it in Steam and choose Manage, then Browse local files."),
            .point("macwindow", "A Mac game", "Drop the app, or its ZIP or DMG. These are built for iPhone and iPad, since they already run on your Mac."),
            .point("externaldrive", "On another drive", "A large game stays on its drive until you move it with Move Game Files. Keep the drive connected to build."),
            .point("person.badge.key", "Steam games", "Open Steam and sign in before you build. It confirms that you own the game."),
            .note("Transplant only reads the folder you drop. It never changes it.")]),
        Topic(id: "build", title: "Building", symbol: "hammer", parts: [
            .text("Building translates the game’s code, prepares its graphics and packs its files. The game’s page shows each part and about how long it still takes."),
            .point("list.number", "Several games, or overnight", "Press Build on more games, or choose Add Builds under Builds in the sidebar. They are built one after another, and your Mac stays awake until all are done. If one fails, the next one still starts."),
            .point("clock", "The first build is the long one", "It keeps finished pieces in the build cache, so building again after a change of settings is much quicker."),
            .point("cup.and.saucer", "Leave it running", "Keep the Mac plugged in for a large game. You can use other apps, though they may feel slower."),
            .point("exclamationmark.triangle", "If it stops", "The page says why. Show Log has every detail, and Export Settings and Logs makes one file for someone who can help. It has no game files in it.")]),
        Topic(id: "phone", title: "Playing on iPhone and iPad", symbol: "iphone.gen3", parts: [
            .text("Your games go into one app on the device, also named Transplant. It is not in the App Store, so you install it yourself. This takes a while once. After that, games arrive over Wi-Fi."),
            .step(1, "Make the app", "In Transplant on your Mac, choose File, then Get Transplant for iPhone and iPad, and press Make App."),
            .step(2, "Sign and install it", "Apple only lets apps run that are signed for you. A tool such as SideStore does that with your own Apple Account and installs the app. With a free account, the app has to be renewed every 7 days."),
            .step(3, "Turn on Developer Mode", "On the device, open Settings, then Privacy & Security, then Developer Mode. It is listed there once an app is installed this way."),
            .step(4, "Add your signing certificate", "Open Transplant on the device and choose Add Certificate on its first pages, or later in Settings. It signs each game with it. With SideStore, choose Get from SideStore."),
            .step(5, "Pair it with your Mac", "On the device, press Pair Now on the first pages, or open Settings, then Your Devices. Allow it to look for devices when iOS asks. On your Mac, press + next to Devices, then Pair next to the device’s name. Choose It Matches on both if they show the same number."),
            .step(6, "Send a game", "Build it for iPhone and iPad, then press Send on its page."),
            .note("A certificate file with its password can sign apps in your name. Do not share it.")]),
        Topic(id: "controls", title: "Controls", symbol: "gamecontroller", parts: [
            .point("gamecontroller", "Game controllers", "Connect one in your Mac’s or device’s Bluetooth settings. Most games see it as an Xbox controller."),
            .point("hand.tap", "Touch", "On iPhone and iPad the game shows buttons and sticks. You can move them, change their size, and save a layout for each game."),
            .point("keyboard", "Mouse and keyboard", "On a Mac they work as on Windows. On iPhone and iPad there is a trackpad and keyboard on the screen, or connect your own."),
            .point("slider.horizontal.3", "If buttons do nothing", "Under Controls in the game’s settings, choose what the touch controls act as, then build again. Older games often want a DirectInput gamepad or a keyboard.")]),
        Topic(id: "saves", title: "Saves", symbol: "externaldrive.badge.checkmark", parts: [
            .text("Each game keeps its saves with its app. Building again, moving the Transplant folder, or clearing the cache does not touch them."),
            .point("arrow.triangle.2.circlepath", "The same saves everywhere", "With paired devices, Transplant can keep a game’s saves the same on your Mac, iPhone and iPad. Switch it on under Saves on the game’s page. If two devices have played apart, it asks which to keep."),
            .point("tray.and.arrow.down", "Backups", "On iPhone and iPad, open the game’s page and choose Saves to back them up, restore or share them."),
            .note("Deleting the Transplant app from an iPhone or iPad deletes the saves on it. Back them up first.")]),
        Topic(id: "words", title: "Words You May See", symbol: "text.book.closed", parts: [
            .point("shippingbox", "Package (.transplant)", "One finished game for the Transplant app on iPhone and iPad."),
            .point("app.badge", "IPA", "The file of an iPhone or iPad app, before it is installed."),
            .point("signature", "Signing and certificate", "Apple’s proof of who made an app. A device only runs what is signed for it."),
            .point("paintbrush", "Shaders", "Small programs that draw a game’s graphics. Preparing them ahead of time avoids stutter while you play."),
            .point("puzzlepiece.extension", "Libraries (.dll)", "Parts of a game’s program in files of their own. Transplant finds the ones a game needs."),
            .point("archivebox", "Build cache", "Finished pieces of earlier builds. It makes the next build quicker. Storage shows how full it is, and nothing in it is deleted unless you choose it.")]),
        Topic(id: "help", title: "If Something Goes Wrong", symbol: "lifepreserver", parts: [
            .point("moon.zzz", "The game closes by itself", "On its page, press Find Out Why. Transplant reads the log of the last run and says what it can tell."),
            .point("photo", "Black screen or missing graphics", "Build again with the game’s suggested settings. If the game lets you pick, try another DirectX version in its launch options."),
            .point("tortoise", "It runs slowly", "Lower the resolution in the game’s own settings first."),
            .point("questionmark.folder", "A game is not found", "If its files are on a drive, connect that drive. The game comes back by itself."),
            .point("square.and.arrow.up", "Ask for help", "On the game’s page, open the log and choose Export Settings and Logs. Look through the file before you send it: it has the names of folders on your Mac.")]),
    ]
}

struct Guide: View {
    @State private var picked: String?
    init(_ first: String = "how") { _picked = State(initialValue: first) }
    var body: some View {
        NavigationSplitView {
            List(Topic.all, selection: $picked) { Label($0.title, systemImage: $0.symbol).tag($0.id) }.navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } detail: {
            if let t = Topic.all.first(where: { $0.id == picked }) { TopicPage(topic: t).id(t.id).navigationTitle(t.title) }
        }
        .frame(minWidth: 700, minHeight: 460)
    }
}

struct TopicPage: View {
    var topic: Topic
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(topic.title).font(.system(size: 28, weight: .black).width(.expanded)).accessibilityAddTraits(.isHeader)
                ForEach(topic.parts, id: \.self) { part in
                    switch part {
                    case .text(let s): Text(s).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    case .point(let symbol, let title, let text): Point(symbol, title, text)
                    case .step(let n, let title, let text):
                        HStack(alignment: .top, spacing: 14) {
                            Text("\(n)").font(.headline).foregroundStyle(.white).frame(width: 28, height: 28).background(.tint, in: Circle())
                            VStack(alignment: .leading, spacing: 3) { Text(title).font(.headline); Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                        }
                        .accessibilityElement(children: .combine)
                    case .note(let s): Label { Text(s).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "info.circle").foregroundStyle(.tint) }.frame(maxWidth: .infinity, alignment: .leading).card()
                    }
                }
            }
            .textSelection(.enabled).frame(maxWidth: 600, alignment: .leading).padding(32).frame(maxWidth: .infinity)
        }
    }
}
