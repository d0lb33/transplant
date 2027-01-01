# Making a release of the Mac app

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

`app/transplant/bundle.py` puts the parts of this checkout that a build uses in `Engine`, a small Python with Capstone in `Python`, and their terms in `Licenses`. The Python comes from an installed DAISY app (`DAISY_APP` names another one). The finished app needs neither the checkout nor DAISY.

Three things stay outside:

- **Xcode.** A build needs its compiler, the iOS SDK and the Metal compiler. The app sends the person to the App Store.
- **Microsoft's C++ libraries.** Transplant takes them from the installer that most games bring in a `Redist` folder, or from the DAISY app. `build.sh --with-kit` includes them, only for a copy that you do not give to others.
- **Steam**, for the games of a Steam account.

## The shader converter

Direct3D 11 and 12 games need Apple's Metal Shader Converter. Section 2B of its license (version 3.0) lets developers distribute its library for converting shaders, but not its command line tool. So the app has the library, and the license beside it.

1. Sign in at <https://developer.apple.com/download/all/?q=metal%20shader%20converter> with any Apple Account.
2. Download **Metal Shader Converter 3.0** for macOS, the `.pkg`. Do not take a beta, which can have other terms.
3. Put it in `build/parts`. `build.sh` checks that Apple signed it and takes what it needs. Nothing gets installed on your Mac.

Microsoft's shader compiler, which is open source, comes from the DAISY app. It is an Intel program, so the few games that need it also need Rosetta. Without Apple's package the finished app still works, and uses the converter of an installed DAISY app.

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
