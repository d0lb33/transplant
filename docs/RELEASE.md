# Releases of the Mac app

Every push to `main` publishes a release. `.github/workflows/release.yml` builds the app on GitHub, and apps that people have offer it to them within a day.

To have it out at once, push and then release from your own Mac. This takes a minute or two and does not wait for a Mac at GitHub:

```bash
app/transplant/release.py now
```

It releases exactly what is on `main` on GitHub, from a copy of its own in `build/release/source`. Nothing that you have not pushed gets in. It needs Xcode, Python 3.11 or newer, `gh` signed in to your account, and the key in your keychain. If you forget it, GitHub makes the release. A version that is out already is not built or published again.

- **Version.** `1.0.<number of commits>`, so it always rises.
- **What is published.** `Transplant.dmg` for people, `Transplant.zip` for the app's own updates, and `update.json`, which is signed and says what is new. They go into a draft first and come out together. A run that fails publishes nothing. Every three hours the workflow looks whether `main` has something that is not out, and tries again. GitHub at times has no Mac with Xcode 27 free and gives up after 15 minutes.
- **Pushes close together.** One run at a time. GitHub keeps only the newest of those that wait, and its notes have the changes of the others too. An older version is never published after a newer one.
- **What changed** is the first line of each commit since the last release, so write it for the people who use Transplant.
- **What may not be inside.** `release.py` stops if it finds Microsoft's libraries, a game's files or signing files.

`app/transplant/release.py` does each step, so you can try the build of this checkout without publishing:

```bash
app/transplant/release.py make build/release
```

## Set it up once

The app takes only updates that are signed with the project's key. You make this key yourself:

1. Run this in your own terminal. It needs `gh`, signed in to your account.

   ```bash
   app/transplant/release_key.sh
   ```

   The private key goes into your Mac's keychain as **Transplant update key**, and into the repository's secrets as `TRANSPLANT_UPDATE_KEY`. It is never shown.
2. Commit `app/transplant/update-key.txt`, the public half. Without it, the workflow stops before it builds.
3. Keep a copy of the private key in your password manager. Open Keychain Access, find **Transplant update key** and copy its password from there.
4. Give releases [Apple's shader converter](#the-shader-converter).

If the key is lost, no app that is out there takes another update, and everyone has to download Transplant again. If someone else gets it, they can sign updates, but still need access to the repository to publish them. Make a new one then, and tell people to download the app again.

## How the app updates itself

`app/transplant/Update.swift` does the work, and `Updates.swift` shows it. Once a day the app reads `update.json` of the latest release. GitHub sees what it sees of any visitor, and no more: no version, no ID. **Settings > About** turns this off, and **Check for Updates** in the app menu asks at once.

1. The signature is checked with the key inside the app. Nothing in the file counts before that.
2. The download goes to a folder of its own on the same disk. Its size and SHA-256 have to match, and the new app has to be newer, whole, and able to start.
3. The app waits for builds, the queue, moves and transfers to finish.
4. The two apps change places in one step. The new one opens, and the old one is removed. If it does not open, the old one comes back.

Until step 4 nothing has changed, so after any problem people still have the version they had. The Transplant folder is never touched. Because the app is not signed with a certificate, macOS may ask again after an update whether it may use the local network.

Copies made with `build.sh`, also with `--dev`, have no address for updates and stay as they are.

## By hand

```bash
app/transplant/build.sh          # build/Transplant.app
app/transplant/make_dmg.sh       # build/Transplant.dmg, with the window that shows where to drag it
```

`build.sh --dev` makes **Transplant Dev**, with its own app ID, settings, paired devices and folder (`~/Transplant Dev`), so that it runs beside the one you use.

## While you work on it

```bash
app/transplant/latest.py --install     # once: makes /Applications/Transplant Dev.app
```

Opening **Transplant Dev** then always opens Transplant as the checkout has it, also with changes that are not committed. It compares what the app was made from with the files now. If nothing changed, the app opens at once. Otherwise it builds first, which takes about 15 seconds. It opens your own games and settings, unlike `build.sh --dev`.

The app is in `build/latest/now`. A build that fails leaves it as it was and offers to open it. An app that is open is closed first, and asks you itself if a build or a transfer would be lost. `latest.py` does the same in a terminal, and `latest.py --build` makes the new version without opening it. This copy has Microsoft's libraries in it (`--with-kit`), so do not give it to others.

## What is inside

`app/transplant/bundle.py` puts the parts of this checkout that a build uses in `Engine`, a small Python with Capstone in `Python`, and their terms in `Licenses`. Python, 7-Zip, UPX and Microsoft's shader compiler come from the DAISY app. If it is not installed, `bundle.py` downloads version 1.3 once to `build/parts` and checks its SHA-256. `DAISY_APP` names another one. The finished app needs neither the checkout nor DAISY.

Three things stay outside:

- **Xcode.** A build needs its compiler, the iOS SDK and the Metal compiler. The app sends the person to the App Store.
- **Microsoft's C++ and DirectX libraries.** Transplant may not give them to others. It takes them from the installer that most games bring in a `Redist` folder, else a build downloads Microsoft's own (`tools/ms_download.py`). `build.sh --with-kit` includes them, only for a copy that you do not give to others.
- **Steam**, for the games of a Steam account.

## The shader converter

Direct3D 11 and 12 games need Apple's Metal Shader Converter. Section 2B of its license (version 3.0) lets developers distribute its library for converting shaders, so the app has it, with the license beside it. The library is not in this repository, and Git ignores it. `app/transplant/converter` has the license, `conv12`, which is Transplant's own program that calls the library, and `made.json`, which names the SHA-256 that the library has to have.

**To build the app from source**, get the library from Apple once:

1. Sign in at <https://developer.apple.com/download/all/?q=metal%20shader%20converter> with any Apple Account.
2. Download **Metal Shader Converter 3.0** for macOS, the `.pkg`. Read the license of any other version first. A beta can have other terms.
3. Put it in `build/parts`, where `build.sh` finds it. For a new version, or after a change in `tools/msc12/conv12.c`, run `app/transplant/converter/update.py <package>` instead. It checks that Apple signed it and takes only what the app needs. Nothing gets installed on your Mac.

Without the library `build.sh` says so and makes an app for games with Direct3D 9 and older.

**Releases** get the library from a private repository that only the owner of the project can read. The workflow reads it with a key that can do nothing else, and `bundle.py` checks the SHA-256. A release without the library stops. Set this up once in your own terminal, after `update.py --library <package>` or a build has made the library:

```bash
app/transplant/converter/share.sh <owner>/<name of a private repository>
```

It makes the repository if there is none, and puts the library there. It adds a read-only key, whose private half goes into this repository's secrets as `TRANSPLANT_PARTS_KEY` and is never shown. The name goes into the variable `TRANSPLANT_PARTS_REPO`. Run it again for a new version of the library, or to replace the key.

Microsoft's shader compiler, which is open source, comes from DAISY. It is an Intel program, so the few games that need it also need Rosetta. The app says so on a Mac without it.

## The icon

`app/transplant/icon.py` draws the layers and writes `Transplant.icon`, Apple's format for Liquid Glass icons. macOS and iOS make the default, dark, clear and tinted looks from it. `icon.py --look <folder>` shows them all with Apple's own renderer. `icon.sh` compiles it for the Mac app, and `tools/build_library.py` uses the same file for the iPhone and iPad app.

## Signing and notarization

Without a certificate the app is signed for this Mac only. On another Mac, macOS says that it could not check the app. The person then presses **Done**, opens **System Settings > Privacy & Security**, and chooses **Open Anyway**. Never tell people to switch Gatekeeper off.

To open without that, the app has to be notarized. That needs:

1. A membership in the Apple Developer Program, 99 USD a year.
2. A **Developer ID Application** certificate, which the Account Holder makes in Xcode under **Settings > Accounts > Manage Certificates**.
3. A saved sign-in for Apple's check. Run `xcrun notarytool store-credentials` in your own terminal and give it a name. It asks for an app-specific password and keeps it in your keychain.

```bash
TRANSPLANT_SIGN="Developer ID Application: <name> (<team>)" app/transplant/build.sh
TRANSPLANT_SIGN="Developer ID Application: <name> (<team>)" TRANSPLANT_NOTARY=<name of the sign-in> app/transplant/make_dmg.sh
```

The first signs every program inside with the hardened runtime, then the app. The second signs the disk image, sends it to Apple and attaches the answer. This path has not been tried with a real certificate yet.
