<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-dark.png">
  <img src="docs/images/icon.png" width="160" alt="Transplant's icon: a D-pad that grows two leaves, in front of a rising sun">
</picture>

# Transplant

**Windows games as native apps on iPhone, iPad and Mac.**

No emulator. No virtual machine. No Wine. No JIT.

![Platforms: iOS, iPadOS and macOS](https://img.shields.io/badge/platforms-iOS%20%7C%20iPadOS%20%7C%20macOS-f0366f) ![DirectX 8, 9, 11 and 12](https://img.shields.io/badge/DirectX-8%20%7C%209%20%7C%2011%20%7C%2012-ff8a4c) ![Windows programs: 32-bit and 64-bit](https://img.shields.io/badge/Windows-32--bit%20%7C%2064--bit-2fae62) [![License: PolyForm Noncommercial 1.0.0](https://img.shields.io/badge/license-PolyForm%20Noncommercial-3b3558)](LICENSE)

[Games](#games) · [The Mac app](#transplant-for-mac) · [The iPhone and iPad app](#transplant-for-iphone-and-ipad) · [Get started](#get-started) · [How it works](#how-it-works) · [Documentation](#documentation)

<img src="docs/images/hero.jpg" alt="Transplant on a Mac, an iPad and an iPhone, with a library of Windows games">

</div>

---

Transplant takes a Windows game you own, translates its machine code to ARM64 on your Mac, and builds an app that runs directly on an iPhone, iPad or Mac. Direct3D becomes Metal, DirectSound and XAudio2 become Core Audio, and XInput becomes a touch controller or the gamepad you pair.

It also takes Mac games to iPhone and iPad. The code of a game for Apple silicon stays as it is, and a game for Intel Macs only is translated. [Drop one in](docs/MAC-GAMES.md) and build it like any other.

**The goal: everything in a game works on the first build.** You should not have to play a game, and then build it again, before all of it shows. What Transplant can prepare from the game's files, it prepares. What only the running game can tell, the app works out while you play. A later build may make that faster, but it should not be needed to make something appear.

Two apps do the work. The **Mac app** sets up, builds and sends your games. The **iPhone and iPad app** keeps them all in one library and plays them.

## Games

**Ten of these have started and run on an iPhone. Halo: Reach plays on a Mac.**

<table>
  <tr>
    <td align="center" width="33%"><a href="games/README.md"><img src="https://cdn.cloudflare.steamstatic.com/steam/apps/110800/library_600x900.jpg" height="260" alt="L.A. Noire cover"></a></td>
    <td align="center" width="33%"><a href="games/README.md#satisfactory"><img src="https://cdn.cloudflare.steamstatic.com/steam/apps/526870/library_600x900.jpg" height="260" alt="Satisfactory cover"></a></td>
    <td align="center" width="33%"><a href="games/README.md#farming-simulator-22"><img src="https://cdn.cloudflare.steamstatic.com/steam/apps/1248130/library_600x900.jpg" height="260" alt="Farming Simulator 22 cover"></a></td>
  </tr>
  <tr>
    <td align="center"><b>L.A. Noire</b><br>32-bit · DirectX 9<br><sub>28 to 30 fps in busy streets<br>(the game stops at 30)</sub></td>
    <td align="center"><b>Satisfactory</b><br>64-bit · Unreal Engine 5 · DirectX 12<br><sub>30 to 60 fps at up to 1536×1080,<br>depending on the scene and settings</sub></td>
    <td align="center"><b>Farming Simulator 22</b><br>64-bit · DirectX 12<br><sub>60 fps in its menu<br>(play not measured yet)</sub></td>
  </tr>
  <tr>
    <td align="center" width="33%"><a href="games/README.md#portal-2"><img src="https://cdn.cloudflare.steamstatic.com/steam/apps/620/library_600x900.jpg" height="260" alt="Portal 2 cover"></a></td>
    <td align="center" width="33%"><a href="games/README.md#farming-simulator-19"><img src="https://cdn.cloudflare.steamstatic.com/steam/apps/787860/library_600x900.jpg" height="260" alt="Farming Simulator 19 cover"></a></td>
    <td align="center" width="33%"><a href="games/README.md#left-4-dead"><img src="https://cdn.cloudflare.steamstatic.com/steam/apps/500/library_600x900.jpg" height="260" alt="Left 4 Dead cover"></a></td>
  </tr>
  <tr>
    <td align="center"><b>Portal 2</b><br>32-bit · Source · DirectX 9<br><sub>58 fps on average at 1024×768</sub></td>
    <td align="center"><b>Farming Simulator 19</b><br>64-bit · DirectX 11<br><sub>Frame rate not measured yet</sub></td>
    <td align="center"><b>Left 4 Dead</b><br>32-bit · Source · DirectX 9<br><sub>38 to 54 fps at 1024×768</sub></td>
  </tr>
  <tr>
    <td align="center" width="33%"><a href="games/README.md"><img src="https://cdn.cloudflare.steamstatic.com/steam/apps/1480560/library_600x900.jpg" height="260" alt="Lawn Mowing Simulator cover"></a></td>
    <td align="center" width="33%"><a href="games/README.md#dead-island"><img src="https://upload.wikimedia.org/wikipedia/en/4/43/Dead_island_PC_packshot.png" height="260" alt="Dead Island cover"></a></td>
    <td align="center" width="33%"><a href="games/README.md#the-simpsons-hit--run"><img src="https://upload.wikimedia.org/wikipedia/en/5/5f/The_Simpsons_Hit_and_Run_cover.png" height="260" alt="The Simpsons: Hit &amp; Run cover"></a></td>
  </tr>
  <tr>
    <td align="center"><b>Lawn Mowing Simulator</b><br>64-bit · Unity · DirectX 11<br><sub>53 to 60 fps at 720p<br>30 fps at 1080p</sub></td>
    <td align="center"><b>Dead Island</b><br>32-bit · Chrome Engine 5 · DirectX 9<br><sub>30 to 40 fps at 1024×768</sub></td>
    <td align="center"><b>The Simpsons: Hit &amp; Run</b><br>32-bit · DirectX 8<br><sub>59 fps on average at 800×600</sub></td>
  </tr>
  <tr>
    <td align="center" width="33%"><a href="games/README.md#left-4-dead-2"><img src="https://cdn.cloudflare.steamstatic.com/steam/apps/550/library_600x900.jpg" height="260" alt="Left 4 Dead 2 cover"></a></td>
    <td align="center" width="33%"><a href="games/README.md#halo-reach"><img src="https://cdn.cloudflare.steamstatic.com/steam/apps/976730/library_600x900.jpg" height="260" alt="Halo: The Master Chief Collection cover"></a></td>
  </tr>
  <tr>
    <td align="center"><b>Left 4 Dead 2</b><br>32-bit · Source · DirectX 9<br><sub>Frame rate not measured yet</sub></td>
    <td align="center"><b>Halo: Reach</b> (on a Mac)<br>64-bit · DirectX 11<br><sub>60 fps on an M5 Max<br>Not tried on an iPhone yet</sub></td>
  </tr>
</table>

Frame rates are from an iPhone with an A20 Pro, some of them from short sessions. The [games page](games/README.md) says what was tested, with which settings, and what doesn't work yet. Got another game running? [Add it](games/README.md#add-or-update-a-game).

### Smoother than CrossOver in Satisfactory

Same Mac, same save, same route at 1080p, both starting without a shader cache:

| | CrossOver | Transplant |
|---|---|---|
| Freezes of 90 ms or more | 14 a minute | **1 a minute** |
| Longest freeze | 0.50 s | **0.12 s** |
| Slowest 1% of frames | 14 fps | **44 fps** |
| Average frame rate | 90 fps | **96 fps** |
| Memory | 6.8 GB | **4.1 GB** |

CrossOver hitched about every four seconds. In Transplant you can just run. CrossOver used DirectX 11, because the game crashed there with DirectX 12, which Transplant used. The [full comparison](games/README.md#satisfactory-on-a-mac-transplant-and-crossover) says how it was measured, and where CrossOver is ahead.

**Mac games:** Factorio (demo), The Powder Toy, Veloren and Warzone 2100 have [started on an iPhone](games/README.md#mac-games) at 56 to 60 fps in short sessions.

<div align="center">
<img src="docs/images/in-game.jpg" width="820" alt="The main menu of Farming Simulator 22 on an iPhone at 60 fps, with Transplant's touch controller over it">
<br><sub>Farming Simulator 22, a DirectX 12 game, on an iPhone</sub>
</div>

## Transplant for Mac

Drop in the folder of a game. Transplant finds its program and libraries, tells you what is missing, and builds it.

<img src="docs/images/mac-game.jpg" alt="The page of L.A. Noire in the Mac app, ready to send to an iPhone or iPad">

<table>
  <tr>
    <td width="50%"><img src="docs/images/mac-build.jpg" alt="Lawn Mowing Simulator being built, at 62 percent"></td>
    <td width="50%"><img src="docs/images/mac-devices.jpg" alt="A paired iPad in the Mac app, with a game on its way to it"></td>
  </tr>
  <tr>
    <td valign="top"><b>Build without a terminal</b><br>Press Build to play on this Mac, or pick iPhone and iPad first. You see each step and how far it is. Shaders the game files contain are made ahead of time, so there is less to wait for in play.</td>
    <td valign="top"><b>Send over Wi-Fi</b><br>Pair a device once, then send games to it. A transfer can be paused, and picks up where it was after a lost connection or a restart.</td>
  </tr>
</table>

- **Steam:** Steam on your Mac can confirm that you own a game while it is built. The game then plays offline.
- **Mods and added files:** kept in sets on top of the game, so its own folder stays as it is.
- **Space:** move a game's files to another drive, or keep only their compressed zip.
- **When a game closes:** Transplant reads its log and says in plain words what happened. A device can show its log live on the Mac.

## Transplant for iPhone and iPad

One app holds all your games, each with its own cover, settings and saves. Every screen works with touch or a game controller.

<img src="docs/images/iphone.jpg" alt="The library, the page of Portal 2 and its saves in Transplant on an iPhone">

- **Controls for each game:** a touch gamepad, a trackpad with keys for games that want a mouse, or a paired controller. Change the layout and save it as a profile.
- **The same saves everywhere:** paired devices keep saves, launch options, names and covers the same. If you played on two of them, you choose which save to go on with, and the other becomes a backup.
- **Back up and share:** save a game's progress to a zip and restore it later, or send a game from one device to another.
- **Smooth and cool:** hold an even frame rate or go up to 120 fps and beyond, let the resolution follow the graphics chip, and see frame times, memory and heat as you play.
- **Play from the zip:** a game can stay compressed on the device or on a USB drive.
- **Mods:** install [asset mods](docs/IOS-MODS.md) and choose their order.

<sub>The library pictures show the real apps with example data. Syncing between devices is new and has been tested mostly in simulators.</sub>

## Get started

**You need**

- An Apple silicon Mac with macOS 14 or newer and Xcode, which is free in the App Store
- An iPhone or iPad with iOS 18 and an A14 or M1 chip or newer
- A Windows copy of a game you own, installed to a folder, or a [Mac game](docs/MAC-GAMES.md), for Apple silicon if you can choose
- A way to sign apps, such as SideStore or Xcode with your Apple Account

**1. Get the Mac app.** Download [**Transplant.dmg**](https://github.com/d0lb33/transplant/releases/latest/download/Transplant.dmg), open it and drag Transplant to Applications.

The first time you open it, macOS says that it could not check the app, because Transplant is not notarized by Apple yet:

1. Press **Done**.
2. Open **System Settings > Privacy & Security** and scroll down.
3. Press **Open Anyway** beside Transplant, and confirm.

You do this once. Transplant then shows you around, says what this Mac still needs, and offers new versions by itself. It needs no other app than Xcode. If a game lacks one of Microsoft's libraries, Transplant gets it from Microsoft when you build.

**2. Build a game.** Drop its folder on the window. Transplant chooses the settings. Press **Build**, then **Play**. No game at hand? Try Little Sprout, a tiny game that comes with it.

Your games and everything made from them are in one folder, `Transplant` in your home folder. **Settings > Storage** moves it to another drive.

**3. Put Transplant on your device.** Choose **File > Get Transplant for iPhone and iPad**. Sign and install the IPA it makes, open it, and add the certificate you signed it with. Transplant uses that certificate to sign games on the device ([why](docs/IOS.md#many-games-in-one-app)).

**4. Send the game.** Press **+** beside **Devices** on the Mac and open **Settings > Your Devices** on the iPhone or iPad. Pair them, then press **Send**.

The [porting guide](docs/WINDOWS-GAME-PORTING.md#use-the-transplant-app-instead) explains every setting. If a game doesn't start, try it on the Mac first, where problems are quicker to find.

<details>
<summary><b>Make the Mac app from source</b></summary>

```sh
git clone https://github.com/d0lb33/transplant.git
cd transplant
app/transplant/build.sh && app/transplant/make_dmg.sh
open build/Transplant.dmg
```

This needs Xcode. For games with DirectX 11 and 12, first add [Apple's shader converter](docs/RELEASE.md#the-shader-converter), a free download. A few parts come from a release of [DAISY](https://github.com/nullmoth/daisy), which the script downloads once. The finished app has everything inside, so you can delete the folder afterward. A copy made this way does not update itself. [More about releases](docs/RELEASE.md).

</details>

<details>
<summary><b>Build from the command line instead</b></summary>

This makes a separate app of one 32-bit game:

```sh
py=/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3

"$py" -I -B tools/build_ios.py "/path/to/game" work/Project Game.exe --auto \
  --name MyGame --device-family universal --external-data \
  --sdk iphoneos --game-zip work/MyGame-files.zip --ipa work/MyGame.ipa
```

Sign and install `MyGame.ipa`, copy the zip to the device, and choose it when the app first opens. For later builds leave out `--game-zip`; the app keeps the files it has.

- Some games have [tested settings](games/README.md#build-one) to use instead.
- 64-bit Unity games need their [shaders converted first](docs/IOS.md#direct3d-11-shaders).
- To run a game on the Mac only, you can also drop its folder on the [DAISY app](docs/DAISY.md).

</details>

## How it works

```mermaid
flowchart LR
    A["Windows game<br>.exe and .dll"] --> B["Translate on a Mac<br>x86 to ARM64"]
    B --> C["Link with Transplant's<br>Windows runtime"]
    C --> D["Native app<br>iPhone, iPad, Mac"]
    E["Game files<br>zip or folder"] -. "played from the zip,<br>or installed once" .-> D
```

1. **Translate.** Every instruction is translated ahead of time, on the Mac. Nothing is translated while you play, which is why it needs neither JIT nor a debugger on iOS.
2. **Replace Windows.** Transplant supplies its own versions of the Windows functions the game calls: windows, files, threads, graphics, sound and input.
3. **Package.** You get a small package for the Transplant app on your iPhone or iPad, a Mac app, or an app of only that game.
4. **Add the files once.** The app can leave the game's files out. Its launcher plays them straight from a zip, on the device or a USB drive, or installs them. Later builds are only the program itself: about 130 MB instead of 14 GB for L.A. Noire.

## What's supported

| DirectX | Programs | Status |
|---|---|---|
| **DirectX&nbsp;8** | 32-bit | Through a [d3d8to9](https://github.com/crosire/d3d8to9) bridge you supply ([guide](docs/WINDOWS-GAME-PORTING.md#direct3d-8-on-pe32)). Hit & Run runs on iPhone |
| **DirectX&nbsp;9** | 32-bit and 64-bit | L.A. Noire, Portal 2, Left 4 Dead, Left 4 Dead 2 and Dead Island (all 32-bit) run on iPhone |
| **DirectX&nbsp;11** | 64-bit | Lawn Mowing Simulator and Farming Simulator 19 run on iPhone, and Halo: Reach on a Mac |
| **DirectX&nbsp;12** | 64-bit | New. Satisfactory and Farming Simulator 22 run on iPhone. Its shaders have to be [prepared in the build](docs/IOS.md#direct3d-12-shaders) |

DirectX 10 is not supported yet.

**What won't work**

- Kernel anti-cheat (EasyAntiCheat, BattlEye, Vanguard)
- Encrypted or packed programs (Denuvo, SecuROM, and SteamStub games without a verified Steam account)
- Programs that write their own machine code while they run
- Desktop OpenGL in 64-bit games on iOS

## Transplant and DAISY

Transplant is a fork of [NullMoth's DAISY](https://github.com/nullmoth/daisy). DAISY is a broad project: it turns Windows, Linux, Java and old Mac software into Mac apps. Transplant goes deep on one part of that and takes it to iOS.

| | DAISY | Transplant |
|---|---|---|
| **Goal** | Software from other systems, as Mac apps | Windows games, playable on iPhone, iPad and Mac |
| **Runs on** | macOS | iOS, iPadOS and macOS |
| **You get** | A Mac app from a drag and drop | A Mac app that builds and sends games, and an iPhone and iPad app that plays them |
| **Main concern** | Covering many kinds of programs | Frame rate, heat, memory and touch on a phone |

**What Transplant adds**

- **Two apps:** one for the Mac that builds and sends games, and one for iPhone and iPad with all of them in a library.
- **An iOS and iPadOS platform:** app hosts, touch input, Metal output, sound, a launcher, playing from a compressed zip or an external drive, mods, settings and crash reports.
- **A faster ARM64 engine.** The game's registers stay in the processor's registers, and its calls become real calls. In similar scenes on an iPhone, L.A. Noire's busy streets went from 12–25 to 28–30 fps, and Lawn Mowing Simulator from about 28 to 53–60 fps at 720p. [How it works](docs/ARM64.md).
- **Repeatable ports.** One command builds a game from a short settings file, and a change to the runtime can rebuild a 64-bit game without translating it again.

The translator, the Windows runtime and the Mac app come from DAISY, up to version 1.3. Names in the code still say DAISY so changes can move between the two. For Linux, Java, .NET, audio plug-ins or old Mac apps, use [DAISY](https://github.com/nullmoth/daisy).

## Documentation

| Page | What it covers |
|---|---|
| [Games](games/README.md) | Settings and test results for each game |
| [Porting guide](docs/WINDOWS-GAME-PORTING.md) | From a Windows install to a signed app, step by step |
| [iPhone and iPad](docs/IOS.md) | Build options, signing, Steam, touch controls, settings and logs |
| [Mods](docs/IOS-MODS.md) | Installing and making asset mods |
| [ARM64 engine](docs/ARM64.md) | How the translation works and how it is tested |
| [Unity](docs/UNITY.md) | How Unity games are handled |
| [DAISY for macOS](docs/DAISY.md) | The Mac app and the other converters |
| [Making a release](docs/RELEASE.md) | The Mac app, its icon, the installer, signing and notarization |
| [Contributing](CONTRIBUTING.md) | Where to start and how to check a change |

## Credits

- [NullMoth](https://github.com/nullmoth/daisy) created DAISY, the translator and Windows runtime that make this possible.
- [orisson003](https://github.com/orisson003/daisy) wrote the first iPadOS port, which Transplant's iOS platform grew from.
- [Everyone who has contributed](https://github.com/d0lb33/transplant/graphs/contributors) to either project.

## License and legal

Transplant has the same license as DAISY, [PolyForm Noncommercial 1.0.0](LICENSE): free for any noncommercial use.

A few builds fetch small parts of other projects, which keep their own licenses: the [Direct3D 12 shader translator](docs/IOS.md#direct3d-12-shaders-made-on-the-device) and the [Oodle unpacker](tools/oodle/README.md).

No game files are included. Use games you own, and don't share the apps you build, because they contain the game's code. Transplant is an independent project, not affiliated with NullMoth, Apple, Microsoft or any game publisher. Game names and cover art belong to their owners and are shown only to identify the games.
