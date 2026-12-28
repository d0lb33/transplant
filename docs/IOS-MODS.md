# Asset mods on iPhone and iPad

Generate the project again with `tools/build_ios.py` to add Mods to an older port. This is a one-time runtime update for both PE32 and PE32+. Existing game objects can be reused if the build tool reports them up to date. Keep the same bundle identifier and signing identity to retain the app container. Keep the original game ZIP available and back up saves before replacing an app.

## Install and play

1. Import the original game as usual. Save your mod ZIP in Files.
2. In the game open the gear, then **Manage Mods → Import Mod**. Select one ZIP or `.daisymod` file. Imported mods start disabled.
3. Turn on the mods you want. Tap a name to move it up or down. The first enabled mod wins a collision. The list shows conflict counts and an example path. Removal deletes the package from every profile.
4. **Profile → New Profile** copies the current order. Select a profile to change the next launch.
5. Save progress. Close the app in the app switcher and reopen it. **Play** on the launcher applies the selected profile. **Play without mods** skips it for one launch. **Mods** lets you recover even if a mod prevents the game from starting. In the app for many games, **Mods** and **Play Once Without Mods** are on the game's page. Close the game there first: mods are locked while it is open.

On a Mac the list is in the Transplant app: **Settings > Play > Mods…** on the game's page, while the game is closed.

Changing the catalog while playing leaves the running guest untouched. iOS needs a fresh app process to reset the guest and mounted assets. The launcher shows how many mods are on and how many local packages await import.

### Import without a Files picker

1. In the game's own data container, copy a supported ZIP or `.daisymod` directly into `Documents/Mods/`. An existing lowercase `Documents/mods/` also works. In LiveContainer, use the data container for the individual game. Keep the game ZIP in `Documents/` if you need first-launch game import.
2. Open the game. The launcher reports any pending archives. Choose **Mods** and tap the filename under **Documents/Mods**. This reads the local file directly. The **Import Mod** button still opens the system picker.
3. Enable the installed mod and tap **Done → Play**. If already playing, open **Settings → Manage Mods** and pull down to refresh. The list also refreshes when the app becomes active. Changes made during gameplay take effect on the next cold launch.

DAISY creates the folder if needed. Scans only list visible, nonempty, regular archive files in that folder. Subfolders, links and unpacked files are ignored. The usual ZIP checks run on import. The original archive remains in place and can be deleted after successful installation. An unchanged archive is hidden from the pending list while its installation exists. Replacing the archive makes the new copy available for a separate import. Removing an installation makes a retained archive available again.

## Package a replacement

A ZIP and a `.daisymod` have the same layout. A single enclosing folder is fine.

```text
manifest.json
icon.png                       optional, currently ignored
files/art/example.texture
files/scripts/example.con
```

```json
{
  "name": "Example pack",
  "version": "1.0",
  "description": "Replaces a texture and a script."
}
```

Only `name` is required. Metadata fields are strings. Optional `bundleID` restricts activation to one app identifier. Paths below `files/` are relative to the installed game data root, including any subfolder containing the executable. Match the layout of the game ZIP. Use only trusted mods. Files are still parsed by the game.

Use stored or Deflate compression. The importer checks paths, case-insensitive collisions, file kinds, sizes and CRCs. It rejects links, unsafe names and encrypted entries. Limits are 10,000 entries, 16 MiB central directory, 512 MiB per file, 1 GiB expanded in total, 2 GiB summed compressed payload, 32 path components, 512 UTF-8 bytes per normalized path and 64 KiB per metadata file. The catalog is updated atomically after validation. The game importer retains its own manifest and integrity checks.

## What can work

| Content | Requirements |
|---|---|
| Textures, models, vehicles, skins, UI | Replace a whole file the game reads at runtime. A packed asset needs a compatible replacement container. |
| Game-native data scripts | The game must already read that format. |
| New files | Visible in normal guest directory searches. The game must discover them or reference them. |
| Lua, launcher settings, hooks and hacks | Unsupported. No launcher code is run. |
| Native DLLs, EXEs and plugins | Outside this importer. Changing executable code requires the regular AOT build and link process. |

The importer recognizes common code and save extensions and blocks activation of those packages. Use trusted sources even when a package passes these checks. Modified shaders may require building new Metal variants. This system adds no JIT.

## Lucas format and Hit & Run

For simple [Lucas Custom Files](https://docs.donutteam.com/docs/LucasSimpsonsHitAndRunModLauncher/Hacks/CustomFiles/Intro) packs, ZIP the extracted `Meta.ini` and `CustomFiles/` together. Use `[Miscellaneous]` with `Title`, optional `Version` and `Description`, and `RequiredHack=CustomFiles` if needed. Each path below `CustomFiles/` replaces a file at the same game-relative path. The adapter reads metadata and blocks known unsupported features. It does not implement all launcher semantics. AdditionalFiles needs additive loading. CustomFiles.ini rules, settings, scripted handlers, other required hacks and dependencies need a separate adapter. RAR and LMLM are not phone import formats.

### Controller Button Icons

[Colou’s Controller Button Icons 1.0](https://forum.donutteam.com/topic/3164) uses Lua path handlers to choose prebuilt files. The optional Mac tool recognizes only the tested RAR or its extracted LMLM by SHA-256. It selects the Xbox 360 style without running Lua and packages two Scrooby P3D files. It requires no game directory. Keep both the input and converted output private.

```sh
python3 tools/hnr_controller_icons.py --action-a "Controller Button Icons.rar" "Controller Icons.zip"
```

With the tested PC bindings, A accepts and interacts, B backs out and Y jumps. The mod's stock interaction prompt shows Y. The flag redirects that one resource reference to the mod's existing A icon. Omit the flag to preserve the original Xbox 360 prompts. Neither option changes bindings. The Duo simulator showed A at the first interaction with Marge and reached The Cola Caper. Keyboard directions embedded in tutorial text remain. Custom bindings, driving prompts and later missions require separate checks.

## Implementation and tests

The two guest path translators and Win32/CRT file searches use `runtime/ModFS.h`. After the normal import or seed, `ios/Mods.m` builds a case-insensitive index of enabled files. A package lives outside the game root. DAISY clones or copies winning files into a disposable session directory. Writes to replacements and to mod-only directories last for that session. Keep saves and persistent settings out of mod packages. Ordinary unmodified paths use the game's usual writable data. DAISY skips targets already created, modified or deleted by the user according to the installer's size and timestamp records. Directory listings combine the base and mod entries. Native host code that opens a path outside the guest translators does not see the override.

Search **DAISY Logs/Current.log** for `DAISY Mods` to see the profile, conflicts, preserved paths, mounting errors and the first 80 selected overrides. For regression checks run `python3 -B -m unittest discover -s tests/ios -p test_mods.py -v` on macOS. The fixtures generate their own small ZIPs. Run `tests/ios/ports.sh` with the DAISY Python environment to check both PE formats on both SDKs.
