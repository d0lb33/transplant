# unpack-oodle

A small program that unpacks the Oodle blocks in an Unreal Engine game's archives, so that a build can find the game's Direct3D 12 shaders. `tools/unreal_archives.py` makes it with Rust the first time a game needs it, and keeps it in `~/Library/Caches/DAISY/oodle`. It runs on the Mac that builds and never goes into an app.

`src/main.rs` is part of Transplant and has its license. The unpacking itself is done by [oozextract](https://github.com/lvlvllvlvllvlvl/oozextract), which is not in this repository: Cargo fetches the commit named in `Cargo.toml` from GitHub, and `Cargo.lock` holds the checksums of what it needs.

oozextract says it has the MIT license. It is a port of [ooz](https://github.com/powzix/ooz), which has the GNU GPL version 3, so its MIT label may not cover all of it. Look into that before you give the built program to others or put oozextract's source in a repository.
