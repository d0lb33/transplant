# Games

Build presets and test results for [Transplant](../README.md). The eleven Windows games in the first table have started and run on an iPhone (A20 Pro). [One more](#on-a-mac) has only run on a Mac. Each entry identifies where it ran. Bring your own installed game files and build on a Mac with Xcode.

| Game | Settings | On a device | Known limits |
|---|---|---|---|
| L.A. Noire (32-bit, Direct3D 9) | [la-noire.args](la-noire.args) | Plays on iPhone (A20 Pro) at the game's own limit of 30 fps, and 28 to 30 in busy streets at 720p. The engine before it fell to 12 to 25 fps in scenes that heavy. 1080p mostly holds 30 too, with the graphics chip nearly full. Tested for five minutes. That build used a modified copy with a hand-picked DLL list; **these settings, for an unmodified Steam copy, are untested** | Pauses of 0.1 to 0.2 seconds when some effects appear for the first time |
| Lawn Mowing Simulator (64-bit, Unity 2021.1 IL2CPP, Direct3D 11) | [lawn-mowing-simulator.args](lawn-mowing-simulator.args) | Plays on iPhone (A20 Pro) at 53 to 60 fps in a level at 720p, where the engine before it ran at about 28. At 1080p, Frame Rate Auto settles on an even 30. Tested for two minutes, without the phone getting warm | Uses about 2.8 GB of memory in a level. Loading pauses for up to 0.7 seconds. Career asks for a company name: use the keyboard button beside the gear |
| Lawn Mowing Simulator 2 (64-bit, Unity 6 IL2CPP, Direct3D 12) | Set up in the [Transplant app](../docs/WINDOWS-GAME-PORTING.md#use-the-transplant-app-instead) | Plays on iPhone (A20 Pro) at an even 30 fps at 720p and 1080p, with the limit at 30, and on iPad Pro (M5) at 49 to 55 fps at 1080p with Balanced upscaling. With a modified copy. See [Lawn Mowing Simulator 2](#lawn-mowing-simulator-2) | The iPhone does not hold 60. Short stops when new grass appears. An unmodified Steam copy is untested |
| The Simpsons: Hit & Run (32-bit, Direct3D 8) | [simpsons-hit-and-run.args](simpsons-hit-and-run.args) | Plays on iPhone (A20 Pro) at 59 fps on average and 800x600, with a limit of 60. The lowest five seconds in play were 54. About a minute before play, probably videos, runs at 30. Two runs, seven and five minutes of play, with the faster engine and the [Xbox icons](../docs/IOS-MODS.md#controller-button-icons) mod. The phone stayed cool, and memory between 180 and 235 MB | Paired controller, iPad and later missions are untested. The tutorial shows keyboard prompts |
| Portal 2 (32-bit, Source, Direct3D 9) | [portal-2.args](portal-2.args) | Plays on iPhone (A20 Pro) at 54 to 60 fps at 1024x768, in one session of under three minutes, with a modified copy. See [Portal 2](#portal-2) | A clean Steam copy is expected to stop at Single Player |
| Left 4 Dead (32-bit, Source, Direct3D 9) | [left-4-dead.args](left-4-dead.args) | Plays on iPhone (A20 Pro) at 38 to 54 fps at 1024x768 after loading, in one session of two minutes, with a modified copy. The controller works. See [Left 4 Dead](#left-4-dead) | An unmodified Steam copy is untested and expected to stop before the menu. Pauses while shaders were made, up to 1.8 seconds, in the build that was measured |
| Dead Island (32-bit, Chrome Engine 5, Direct3D 9) | [dead-island.args](dead-island.args) | Runs on iPhone (A20 Pro) at 1024x768: about 60 fps in the menu and videos, 36 to 40 in heavy scenes, then an even 30 set by Frame Rate Auto. One session of two minutes, with a modified copy. Also plays in the Mac Catalyst build. See [Dead Island](#dead-island) | The controller does nothing in play and prompts show keys until it is chosen in the game's options. That fix is untested. An unmodified Steam copy is untested |
| Left 4 Dead 2 (32-bit, Source, Direct3D 9) | Set up in the [Transplant app](../docs/WINDOWS-GAME-PORTING.md#use-the-transplant-app-instead) | Plays on iPhone (A20 Pro), from the library of the Transplant app. The Mac Catalyst build plays a level. See [Left 4 Dead 2](#left-4-dead-2) | Frame rate not measured. Later levels, saves and online play are untested |
| Farming Simulator 19 (64-bit, GIANTS Engine, Direct3D 11) | Set up in the [Transplant app](../docs/WINDOWS-GAME-PORTING.md#use-the-transplant-app-instead) | Plays on iPhone (A20 Pro) and in the Mac Catalyst build. See [Farming Simulator 19](#farming-simulator-19) | Frame rate not measured. An early iPhone build drew water in blocks; newer builds have a fix that has not been confirmed on a phone. Shadows can jump back and forth when time runs fast in the game |
| Farming Simulator 22 (64-bit, GIANTS Engine, Direct3D 12) | Set up in the [Transplant app](../docs/WINDOWS-GAME-PORTING.md#use-the-transplant-app-instead) | Starts on iPhone (A20 Pro) and shows its main menu at 60 fps, with a modified copy. The first Direct3D 12 game to run on a device. See [Farming Simulator 22](#farming-simulator-22) | An unmodified Steam copy is untested. No frame rate from a farm yet |
| Satisfactory (64-bit, Unreal Engine 5.6, Direct3D 12) | Set up in the [Transplant app](../docs/WINDOWS-GAME-PORTING.md#use-the-transplant-app-instead) | Plays on iPhone (A20 Pro), with a modified copy of version 1.2.3.1. One session held 59 fps on average for five minutes in the world, others an even 30 with more to draw, at 1152x810 to 1310x900. The newest build held 37 to 50 fps at 1536x1080. On an M5 Max Mac it averages 96 fps at 1080p, with 1 long freeze a minute where CrossOver has 14 ([comparison](#satisfactory-on-a-mac-transplant-and-crossover)). See [Satisfactory](#satisfactory) | Short stops the first time something new is drawn. A large factory is untested. An unmodified Steam copy, version 1.2.4.1 on a phone and online play are untested |

## On a Mac

| Game | Settings | On a Mac | Known limits |
|---|---|---|---|
| Halo: The Master Chief Collection, with Halo: Reach (64-bit, Unreal Engine 4 and Reach's own engine, Direct3D 11) | Set up in the [Transplant app](../docs/WINDOWS-GAME-PORTING.md#use-the-transplant-app-instead) | The Mac Catalyst build plays Reach at 60 fps on an M5 Max, measured over 25 minutes. See [Halo: Reach](#halo-reach) | Untested on an iPhone or iPad. No online play that needs Easy Anti-Cheat. The other games of the collection are untested |

## Mac games

Unmodified Mac games, converted for iPhone and iPad ([how it works](../docs/MAC-GAMES.md)). Any Mac game can be tried, for Apple silicon or Intel. A profile in [mac](mac) only says what was tested and what to set, and the Transplant app shows it when you drop the game. These four have started on an iPhone (A20 Pro) in short sessions.

| Game | Profile | On a device | Known limits |
|---|---|---|---|
| Factorio, demo 2.1.23 (Metal) | [factorio-demo.json](mac/factorio-demo.json) | Reaches its menu, 56 to 59 fps at 1280x880 | Uses about 3 GB while it loads. The full game is untested. Its Intel version starts the tutorial at 60 fps in the simulator on a Mac, and has not run on a device |
| The Powder Toy 100.1 (SDL2, LuaJIT) | [powder-toy.json](mac/powder-toy.json) | Reaches its drawing screen at about 60 fps | Scripts run without LuaJIT's compiler, and much slower than on a Mac. The Intel version plays at 60 fps in the simulator on a Mac, and has not run on a device |
| Veloren (Rust, wgpu on Metal) | [veloren.json](mac/veloren.json) | Plays, 57 fps in its menu at 1280x880 | A world was played on the iPhone with the touch controller, at 53 to 58 fps until graphics reached their limit and Frame Rate Auto held an even 30. Uses 2.3 GB of memory |
| Warzone 2100 4.7.0 (SDL3, Vulkan through MoltenVK) | [warzone-2100.json](mac/warzone-2100.json) | Reaches its menu, 60 fps at 1024x768 | A mission is untested |

## Build one

Run these from the root of the repository. `work` is any new folder outside the game's.

```sh
py=/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3
"$py" -I -B tools/build_ios.py "/path/to/game" work/Project @games/la-noire.args \
  --sdk iphoneos --game-zip work/Game.zip --ipa work/Game.ipa
```

The settings of L.A. Noire, Left 4 Dead and Dead Island check the Steam copy during the build, so have Steam open and signed in on the Mac.

Sign and install the IPA, then choose the zip when the app first opens. Later builds leave out `--game-zip`, and the app keeps the files it has.

A 64-bit Unity game needs its shaders converted first ([why](../docs/IOS.md#direct3d-11-shaders)). Then add `--d3d11-shaders work/shaders` to the command above.

```sh
"$py" -I -B tools/unity_shaders.py "/path/to/game/Lawn Mowing Simulator_Data" work/dxbc
"$py" -I -B tools/build_dx11lib.py work/dxbc work/shaders --sdk iphoneos --jobs 8
"$py" -I -B tools/convert_learned_stages.py /path/to/mac/learn work/shaders/sc --sdk iphoneos --stages work/dxbc
```

The last step needs the `learn` folder of a run on the Mac. Lawn Mowing Simulator draws its grass with those shaders.

The [porting guide](../docs/WINDOWS-GAME-PORTING.md) covers installing a game to a folder, signing and problems.

### Lawn Mowing Simulator 2

The launch option `-force-d3d12` makes the game draw with Direct3D 12. Leave **Precompiled shaders** on. These sessions are from 1 January 2027, with the game's **Handheld** quality. Its menu calls the upscaling DLSS, but the game uses FSR 3 here.

| Device | Resolution and upscaling | Limit | Frame rate while mowing | Memory |
|---|---|---|---|---|
| iPhone (A20 Pro) | 1280x720, Performance | 30 | 30 fps on average, never under 29, over 5 minutes | 2.3 GB |
| iPhone (A20 Pro) | 1572x1080, Performance | 30 | 30 fps on average, never under 28, over 6 minutes | 2.3 GB |
| iPhone (A20 Pro) | 1536x1080, Balanced, newest build | 30 | 30 fps on average, never under 28, over 5 minutes | 1.8 GB |
| iPhone (A20 Pro) | 1280x720, Performance | 60 | 37 fps on average, 34 to 38, over 2 minutes, after iOS had slowed the processor | 2.2 GB |
| iPad Pro 11-inch (M5) | 1568x1080, Native | none | 38 fps on average, 35 to 39, over 1 minute | 2.1 GB |
| iPad Pro 11-inch (M5) | 1568x1080, Balanced | none | 52 fps on average, 49 to 55, over 75 seconds | 2.2 GB |

Each number is an average over five seconds. The scenes and builds differ, so the table does not compare the devices exactly.

Use a limit of 30 on the iPhone. With a higher one, iOS slows the processor to about half its speed within a minute or two. In the longest session, after 16 minutes and with the limit raised for a while, the phone was hot and 1080p fell to 20 to 30 fps. On the iPad, 40 should hold at 1080p with Balanced or Performance, but that limit is untested there.

**Known problems:** the game builds new patches of grass in one frame, which stops the picture for 0.1 to 0.2 seconds on the iPad as you drive into them. Loading a lawn and changing the quality stopped an older build for 7 to 8 seconds on the iPad. In a newer one the longest stop while loading was 0.6 seconds. The game used 4.7 GB at the iPad's full resolution, close to what iOS allows.

These builds used a modified copy with its own Steam library, which is not part of these instructions. The game with a Steam account is untested.

### The Simpsons: Hit & Run

Start with a private copy of a working PC installation containing `Simpsons.exe`. Follow the [Direct3D 8 staging instructions](../docs/WINDOWS-GAME-PORTING.md#direct3d-8-on-pe32) to supply the x86 d3d8to9 bridge and its Visual C++ dependencies. This game also needed the x86 `d3dx9_43.dll` and `D3DCompiler_43.dll` for shaders. Verify the installation on Mac first. The initial disc executable stopped during startup in our test. Another PC executable reached gameplay.

```sh
"$py" -I -B tools/build_ios.py "/path/to/staged-game" work/HitAndRun @games/simpsons-hit-and-run.args \
  --d3d8to9 "/path/to/x86/d3d8.dll" --shader-recipes "/path/to/learn/d3d9" \
  --sdk iphoneos --game-zip work/HitAndRun-files.zip --ipa work/HitAndRun.ipa
```

Use the recipes captured during Mac play. Keep game files and recipes private. For a simulator build use `--sdk iphonesimulator --build` in a separate output directory and omit `--ipa` and `--game-zip`.

The PC tutorial still displays keyboard prompts. On the tested controller layout, use **A** to confirm, the **left stick** to move and **Y** to jump. Tap the keyboard icon for keys such as F1. See the [DirectInput settings](../docs/IOS.md#touch-controller).

The preset maps virtual Menu to Escape for pause and resume. On the Duo simulator, tapping the arrows selected New Game and Load Game, and tapping Options opened its submenu. The iOS host forwards mouse messages through subclassed window procedures. For controller prompts use the [Controller Button Icons conversion](../docs/IOS-MODS.md#controller-button-icons) with `--action-a`. A interacts and Y jumps with the tested PC bindings. The tutorial still contains keyboard text. On the Duo simulator the converted ZIP also imported directly from [Documents/mods](../docs/IOS-MODS.md#import-without-a-files-picker) with the Files picker closed.

### Portal 2

On an iPhone Duo (A20 Pro) the game reaches its menu, loads a level and plays at 1024x768. The last 45 seconds, after loading, averaged 58 fps (54 to 60), with iOS reporting its normal heat level. Before that, Frame Rate Auto held the level at 30 fps for about 20 seconds, because the long frames of loading looked like a slow scene to it. Folding the phone during play is untested.

On an M5 Max Mac, the Mac Catalyst build reaches the main menu, loads the first level and plays: looking around and walking, at 60 fps and 1024x768, for about a minute. The iPad Simulator loaded the first level from the menu too. Later levels, saves, co-op, the portal gun and a controller are untested.

Those builds used a modified copy with its own Steam libraries. **[These settings](portal-2.args), for an unmodified Steam copy, are untested.** Without those libraries the game reached its menu, then refused to join its own local server, because Transplant's Steam support does not supply the ticket it asks for.

The game's libraries sit in `bin` and `portal2/bin`, so the settings list them. `--args=-noip,-nomaster,-processheap` keeps it off the network and on one heap. The physics engine needs a build from 24 December 2026 or later: older ones corrupted its maths, and the first level crashed ([why](../docs/ARM64.md)). A build from before the same day's desktop size fix may have saved a tall, narrow picture: choose Options, Video, Use Defaults, Reset, Apply.

### Left 4 Dead

On an iPhone Duo (A20 Pro) the game reaches its menu, loads a level and plays at 1024x768. The last 20 seconds of the measured session, after loading, averaged 48 fps in stretches from 38 to 54. The phone made 148 shaders during that session, which took 6.8 seconds in all and caused its longest pauses. Newer builds have shaders ready beforehand ([how](../docs/IOS.md)). How much that helps this game has not been measured. Longer play, saves and online play are untested.

**Controller:** `+exec 360controller.cfg` loads the game's own gamepad settings: the right stick looks, the triggers shoot and shove, and the buttons and D-pad work. `+joystick 1` alone gave only the left stick. The file clears the keyboard and mouse controls, so take the option out to play with those. The screen then starts with a trackpad and keys instead of a gamepad ([control profiles](../docs/IOS.md#control-profiles)). It can be changed on the phone, under [launch options](../docs/IOS.md#launch-options). The other options are those of Portal 2.

That build used a modified copy with its own Steam files and a launcher, which are not part of these settings. **[These settings](left-4-dead.args), for an unmodified Steam copy, are untested.** Without those files the game crashed before its menu, because Transplant's Steam support does not handle an older call that this game makes.

### Dead Island

On an M5 Max Mac, the Mac Catalyst build plays its videos, reaches the menu, loads a level and plays with keyboard and mouse. The last session averaged 58 fps over 11 minutes, with one stretch of about 25 seconds at 35 to 43. The graphics chip ran at a low speed during that stretch, for a reason not known yet. The game used up to 1.6 GB of memory.

On an iPhone (A20 Pro) it ran for two minutes at 1024x768, without a crash and without the phone getting warm. It used 1.2 GB of memory, and stopped for 1.3 to 2 seconds three times while things were made for the first time. An iPad, later chapters, saves and co-op are untested.

**Controller:** the game starts with its keyboard and mouse settings, where it does not read a controller in play and its prompts name keys. In the game, open Options, then Controls, and change PC controller to Xbox controller. The game's code turns on the controller and its prompts together there. This has not been tried on a device yet. Until you choose something else, the screen has a trackpad and keys (`--controls wasd`), also untested with this game. For the gamepad on the screen, choose it under [Controls](../docs/IOS.md#control-profiles).

**Taps in the menu:** the game draws its own pointer, so these settings have a tap move it to your finger first (`--tap-pointer 2`). That number fits the game's default mouse sensitivity of 30, and taps miss at another one. This is also untested on a device.

**Before you build:** the game's videos are Windows Media files, so install ffmpeg on the Mac to have them ([why](../docs/IOS.md#windows-media-videos)). The game also needs Microsoft's Visual C++ files, which the [Transplant app](../docs/WINDOWS-GAME-PORTING.md#use-the-transplant-app-instead) finds and adds. Its first build takes 4,257 shaders out of the game's files, which adds about a minute that once. The first time a level loads, the game can stop for about four seconds. An object can also appear a moment late.

That build used a modified copy with its own Steam library, which is not part of these settings. **[These settings](dead-island.args), for an unmodified Steam copy, are untested.** The rest of the DLL list is the one that ran.

### Left 4 Dead 2

Set it up in the Transplant app with **Transplant's Steam**, with Steam open and signed in on the Mac. The launch options are those of Portal 2: `-noip -nomaster -processheap`. The screen starts with a trackpad and keys. For a gamepad add `+exec 360controller.cfg`, as for [Left 4 Dead](#left-4-dead).

### Farming Simulator 19

Set it up in the Transplant app with `x64/FarmingSimulator2019Game.exe` as its program and **Transplant's Steam**, with Steam open and signed in on the Mac. It played on an iPhone without noticeable pauses, also with **Precompiled shaders** off.

### Farming Simulator 22

Its program is `x64/FarmingSimulator2022Game.exe`. The game draws with Direct3D 12, so leave **Precompiled shaders** on: iOS cannot make those shaders while you play. The first build takes about 14,800 of them out of the game's files. On an iPhone the game reached its main menu at 60 fps, with the touch controller on the screen. How a farm runs, saves and longer play have not been recorded yet.

That build used a modified copy with its own Steam library, which is not part of these instructions. The game with Transplant's Steam support is untested.

### Satisfactory

Its program is `Engine/Binaries/Win64/FactoryGameSteam-Win64-Shipping.exe`. Transplant finds the launch option that the game's own starter gives it. The game draws with Direct3D 12, so leave **Precompiled shaders** on. It is a large game, with about 450 libraries, and its first build can take hours. Later ones reuse its code, for the Mac and the iPhone alike, until the game is updated.

On an iPhone Duo (A20 Pro) it reaches its menu at 60 fps, loads the world in 7 to 10 seconds and plays. These are the measured sessions, all with version 1.2.3.1 on 28 December 2026:

| In the world | Frame rate | Memory |
|---|---|---|
| Over 5 minutes, at 1152x810 to 1280x900 | 59 fps on average, 58 to 60 for most of it | 2.2 GB |
| Over 4 minutes, at 1310x900 | 30 fps on average, held at 30 for most of it, 20 at its lowest | 2.4 GB |
| 80 seconds, while the video quality was changed | 26 fps on average, with one stop of 5 seconds | 2.9 GB |
| Newest build, 100 seconds at 1024x720 while much was drawn for the first time | 35 fps on average, 23 to 49 | 2.5 GB |
| Newest build, 20 seconds at 1280x900 | 54 to 57 fps | 2.2 GB |
| Newest build, 50 seconds at 1536x1080 | 44 fps on average, 37 to 50 | 2.2 GB |

The game was not in the same place or at the same settings in each, so they do not compare settings. The phone got slightly warm at most.

**Known problems:** the picture can stop for a moment the first time something new is drawn, most of all in the menu and right after the world loads. Older builds turned distant objects black on the iPhone at Medium video quality and above. That is fixed. Changing the video quality in the game could end it for lack of addresses. Newer builds have a fix that kept enough free on the phone.

On an M5 Max Mac it plays too, with Direct3D 12, at 96 fps on average ([measured below](#satisfactory-on-a-mac-transplant-and-crossover)). Its Direct3D 11 mode (`-dx11`) showed only a black screen. That build used a modified copy with its own Steam library, which is not part of these instructions. The game with a Steam account, online play, saves and longer play are untested.

### Satisfactory on a Mac: Transplant and CrossOver

**Transplant is the smoother way to play it.** Running to the same building from the same save, CrossOver stopped for a tenth of a second or so every four seconds. Transplant did it four times in four minutes. An average frame rate hides that. In a game about running, building and driving, it is what you feel.

| In the world, 1920x1080, about 4 minutes each | CrossOver 26.3 | Transplant |
|---|---|---|
| Freezes of 90 ms or more | 56, or 14 a minute | **4, or 1 a minute** |
| Longest freeze | 0.50 s | **0.12 s** |
| Slowest 1% of frames, on average | 14 fps | **44 fps** |
| Average frame rate | 90 fps | **96 fps** |
| Typical (median) frame rate | 96 fps | **101 fps** |
| Memory near the end | 6.8 GB | **4.1 GB** |
| Graphics time per frame | **6.7 ms** | 9.1 ms |

Transplant makes a new effect's pipeline on another thread, and leaves the effect out for a moment instead of stopping the game for it. So something can appear a few frames late.

**How it was measured:** on 30 December 2026, with version 1.2.4.1 of the game, on an M5 Max with macOS 27.2.1, with the same upscaling and quality settings, no frame rate limit, and the shader caches of both emptied first, as on a first play. The frame times are those of Apple's Metal HUD, from just after the save loaded until just before quitting. An earlier pair of runs, whose upscaling settings may have differed, gave the same picture: 22 freezes a minute in CrossOver and 1.4 in Transplant, at 79 and 93 fps.

**What was not the same:** CrossOver ran the game with Direct3D 11, because it crashed there with Direct3D 12, which is what Transplant used. Only Transplant had the launch option `-corelimit=6`. One person played both by hand, so the routes were alike and not identical. Between its freezes CrossOver was a little faster for the first three minutes (108 fps against 102, median), and it needed less graphics time per frame, although the graphics chip's clock was not recorded. Freezes become rarer in both once the caches are full, and that was not compared.

### Halo: Reach

Set up the Steam copy of the collection in the Transplant app with `MCC/Binaries/Win64/MCC-Win64-Shipping.exe` as its program and **Transplant's Steam**, with Steam open and signed in on the Mac. That program is the game's own start without Easy Anti-Cheat, so matchmaking is not available. Only Halo: Reach was installed for the test.

The game asks for a Microsoft account. Sign in yourself on Microsoft's page, which opens in the app. The sign-in is kept for the next start.

On an M5 Max Mac it plays its videos, reaches the menu, loads the first campaign mission and plays with keyboard and mouse. In a session of 25 minutes it averaged 59.7 fps, with a limit of 60 and at up to 1200x900. Only two readings of five seconds, both in the first two minutes, were below 50, and the game used up to 2 GB of memory. While a mission loads, the picture stops twice for about a second. Rocks and other objects flashed in earlier builds. That has not been seen in newer builds so far.

**Memory:** the first mission stayed under 1.9 GB, also while it loaded, with `W64_PARK_TEXTURES=1` set. That keeps textures that nothing uses in files. It is off on a Mac unless you set it, and the game then takes about 3 GB. On a device it turns on by itself when memory gets short ([how](../docs/IOS.md)), which has not been tried with this game.

Later missions, saves, a controller and longer play are untested.

## Add or update a game

1. Copy an `.args` file: one argument per line, starting with the EXE and then its DLLs or `--auto`. No comments, no blank lines and no paths from your own computer.
2. Add a row above. Say what ran, on what, and what does not work yet. Keep simulator results in their own section until a physical device has been tested. Identify any settings that differ from the tested build.
3. Run `python3 -B -m unittest discover -s tests/ios -p test_games.py`.

Never add game files, IPAs, shaders, recipes, logs or saves, and list only DLLs that come with the unmodified game.
