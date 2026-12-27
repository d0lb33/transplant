# Mac games on iPhone and iPad

Transplant takes a Mac game for Apple silicon as it is. Drop it in the Mac app, press **Build**, and send the package to your iPhone or iPad. Nothing is made for one title, and the game's own files are never changed.

## Add a game

Drop an app, a folder, a ZIP, a DMG or the program itself on the Transplant window. An archive is unpacked once, into `private/games/.unpacked`, and stays as it was. A disk image that asks you to agree to a license is not opened: open it in the Finder and drop the app that is in it.

Transplant says at once what stands in a game's way:

| Game | What happens |
|---|---|
| Apple silicon or universal | It can be built |
| Intel only | Refused. Look for a newer version |
| Unity with Mono, Java, Electron | Refused. They write code while they run, which iOS does not allow. Unity with IL2CPP has no such code |
| Draws with OpenGL only | Can be built, with a warning. iOS has no OpenGL for Mac programs, so expect a black screen |
| Steam version | Can be built, with a note. A game that insists on Steam closes when it starts |

A game that can be built can still fail to run. The log of the Transplant app names each macOS function the game missed.

## Presets

`games/mac/<name>.json` holds settings that a game was tested with. Every game works without one. A preset is chosen by the game's bundle ID or program name, not by its version.

```json
{
  "title": "Example",
  "bundle": "com.example.game",
  "arguments": ["-windowed"],
  "environment": {"EXAMPLE_RENDERER": "metal"},
  "notes": ["Set the picture to 1280 x 720 for a steady frame rate."]
}
```

`title` and either `bundle` or `program` are needed. A preset can not hold paths, commands or code, and can not set `HOME` or anything that starts with `DYLD_`.

## How it works

1. **Convert** (`tools/mac_image.py`). Only the header of each program and library changes: the program becomes a library for iOS, and links to macOS frameworks go to the package's `game.dylib`. The game's code stays byte for byte.
2. **Stand in** (`macios/kit`). `game.dylib` has AppKit's windows, events, screens, cursors and dialogs over UIKit, and the parts of Carbon, CoreGraphics, CoreVideo, CoreAudio and IOKit that games use. It passes on everything that iOS has itself. What a game imports beyond that gets a stand-in at build time, which answers zero and logs its name once.
3. **Adapt Metal** (`macios/kit/Metal.m`). Shaders that were compiled for the Mac are marked for iOS as they load (`Shaders.c`). On a GPU without BC textures they are decoded (`Blocks.c`), which takes up to eight times the memory. iPhones before the 15 Pro and iPads before M1 need that.
4. **Package** (`tools/mac_port.py`). One `.transplant` file with the game and its data. Its ABI ends in `-mac2`, which `ios/Library.m` checks.
5. **Play.** The Transplant app signs each file of code with your certificate. The game sees a home folder of its own, so its saves are kept, backed up and synced like those of a Windows game.

Touch moves the pointer and presses the left button. Two fingers scroll or press the right one. A hardware keyboard, a mouse and controllers reach the game as on a Mac.

## Look into a problem

- `library.log` in the port folder lists the stand-ins of a build.
- On the device the log has lines that start with `Transplant Mac:`. `unanswered` is a message to an AppKit class that nobody answers yet.
- `symbols/<ID>` in the port folder reads crash reports. The ID is on the last line of `library.log`.

Run the tests of this part with:

```sh
python3 -B -m unittest discover -s tests/ios -p 'test_mac_games.py' -v
```
