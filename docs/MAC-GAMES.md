# Mac games on iPhone and iPad

Transplant takes a Mac game for Apple silicon as it is, and translates one that is for Intel Macs only. Drop it in the Mac app, press **Build**, and send the package to your iPhone or iPad. Nothing is made for one title, and the game's own files are never changed.

## Add a game

Drop an app, a folder, a ZIP, a DMG or the program itself on the Transplant window. An archive is unpacked once, into the game's own folder in the Transplant folder, and stays as it was. A disk image that asks you to agree to a license is not opened: open it in the Finder and drop the app that is in it.

Transplant says at once what stands in a game's way:

| Game | What happens |
|---|---|
| Apple silicon or universal | It can be built |
| Intel only | Can be built, with a note: Transplant translates it first. A version for Apple silicon is better, if there is one |
| Unity with Mono, .NET, Java, Electron | Refused. They write code while they run, which iOS does not allow. Unity with IL2CPP has no such code |
| Draws with OpenGL only | Can be built, with a warning. iOS has no OpenGL for Mac programs, so expect a black screen |
| Steam version | Can be built, with a note. A game that insists on Steam closes when it starts |

Drop a newer copy of a game to update it: it keeps its settings, and its saves on your devices. A game without an app has to be in a folder of its own, because everything in that folder goes along. A plug-in that lacks a library is left as it is, and only the game's program has to be complete.

A game that can be built can still fail to run. The log of the Transplant app names each macOS function the game missed.

## Profiles

`games/mac/<name>.json` holds settings that a game was tested with, and what was seen. No game needs one to be tried. A profile is chosen by the game's bundle ID or program name, not by its version.

```json
{
  "title": "Example",
  "bundle": "com.example.game",
  "arguments": ["-windowed"],
  "environment": {"EXAMPLE_RENDERER": "metal"},
  "notes": ["Set the picture to 1280 x 720 for a steady frame rate."]
}
```

`title` and either `bundle` or `program` are needed. A profile can not hold paths, commands or code, and can not set `HOME` or anything that starts with `DYLD_`.

## How it works

1. **Convert** (`tools/mac_image.py`). Only the header of each program and library changes: the program becomes a library for iOS, and links to macOS frameworks go to the package's `game.dylib`. The game's code stays byte for byte.
2. **Stand in** (`macios/kit`). `game.dylib` has AppKit's windows, events, screens, cursors and dialogs (files too, through the picker of iOS) over UIKit, and the parts of Carbon, CoreGraphics, CoreVideo, CoreAudio and IOKit that games use. It passes on everything that iOS has itself. What a game imports beyond that gets a stand-in at build time, which answers zero and logs its name once.
3. **Adapt Metal** (`macios/kit/Metal.m`). Shaders that were compiled for the Mac are marked for iOS as they load (`Shaders.c`). On a GPU without BC textures they are decoded (`Blocks.c`), which takes up to eight times the memory. iPhones before the 15 Pro and iPads before M1 need that.
4. **Package** (`tools/mac_port.py`). One `.transplant` file with the game and its data. Its ABI ends in `-mac2`, which `ios/Library.m` checks.
5. **Play.** The Transplant app signs each file of code with your certificate. The game sees a home folder of its own, so its saves are kept, backed up and synced like those of a Windows game.

## Intel games

This is new. In the simulator on a Mac, Factorio's Intel version starts its tutorial, and The Powder Toy's can be played, scripts included. No Intel game has run on an iPhone or iPad yet.

iOS has no Rosetta, so `tools/build_m64.py` translates such a game before it goes to the device, together with its libraries and plug-ins. It is the translator that DAISY has for [Intel programs on a Mac](MAC64.md). Steps 1 and 4 differ:

- All the game's Intel code becomes one library for iOS. It stands where the program was. The files of the game's own libraries are there but empty.
- The package has the images of the program and its libraries in `Intel`. Each has a fixed address, in the part of memory that the Transplant app keeps free for a game. `macios/kit/System.m` takes these addresses first. There is room for 1.6 GB of images.
- A game that links the Mac's C++ library gets one with the layouts of Intel code (`tools/cxx_kit.py`). The first build of such a game downloads the sources of LLVM's libc++, 5 MB, and checks them.

The first build of a large game takes minutes. The next one uses what is kept of it. Its [known limits](MAC64.md#8-known-limits) are those of the translator on the Mac.

## Play

Mac games have the controls of Windows games: the settings button, the keyboard, the [trackpad and keys](IOS.md#trackpad-and-keys), control profiles, Frame Rate and the performance display. The resolution is set in the game. Touch moves the pointer and presses the left button. Two fingers scroll or press the right one. A hardware keyboard, a mouse and controllers reach the game as on a Mac.

The touch controller shows once a game looks for controllers, through GameController or IOKit. The game sees it from its first press on. **Back to Library** stops the game's frames and sound until you resume it.

Each game keeps its preferences in its own home folder, so backups and the sync between devices have them. `Library/Caches` is left out.

Some games save beside their program. After such a game ran, what it wrote there moves to `Game Folder` in its home and has a link in its old place (`ios/MacFiles.m`). A newer version of the game then finds it again, and backups and the sync have it too. A file that came with the game and that it changed is copied there.

What to expect:

- A game that looks for controllers through IOKit HID sees one, an Xbox 360 controller: the gamepad on the screen and a connected controller together (`macios/kit/Hid.m`). A game that lists all HID devices to talk to them itself (hidapi) sees none, and nothing vibrates this way.
- Code that a game writes while it runs can not start. A LuaJIT game goes on in LuaJIT's interpreter. An older LuaJIT (2.1.1710088188, for one) tries again at every busy loop, so its scripts are slower. A newer one that is given a `sizemcode` of its own before its first busy loop ends the game. Mono, Java and Electron have no such way out.
- Memory is what iOS allows one app. Lower the texture quality of a game that closes while it loads.

## Look into a problem

- `library.log` in the port folder lists the stand-ins of a build.
- On the device the log has lines that start with `Transplant Mac:`. `unanswered` is a message to an AppKit class that nobody answers yet.
- `symbols/<ID>` in the port folder reads crash reports. The ID is on the last line of `library.log`.

Run the tests of this part with these. The second one plays a small game of our own, `tests/ios/mac_kit/checks.m`, in a booted simulator, twice, and finds what it saved.

```sh
python3 -B -m unittest discover -s tests/ios -p 'test_mac_games.py' -v
python3 -B -m unittest discover -s tests/ios -p 'test_mac_files.py' -v
tests/ios/mac_game.sh <simulator UDID>
ARCH=x86_64 tests/ios/mac_game.sh <simulator UDID>
```
