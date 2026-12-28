# Making a release of the Mac app

```bash
app/transplant/build.sh          # build/Transplant.app
app/transplant/make_dmg.sh       # build/Transplant.dmg, with the window that shows where to drag it
```

`build.sh --dev` makes **Transplant Dev**, with its own app ID, settings, paired devices and folder (`~/Transplant Dev`), so that it runs beside the one you use.

## What is inside

`app/transplant/bundle.py` puts the parts of this checkout that a build uses in `Engine`, a small Python with Capstone in `Python`, and their terms in `Licenses`. The Python comes from an installed DAISY app (`DAISY_APP` names another one). The finished app needs neither the checkout nor DAISY.

Three things stay outside:

- **Xcode.** A build needs its compiler, the iOS SDK and the Metal compiler. The app sends the person to the App Store.
- **Shader tools.** Apple's shader converter and Microsoft's libraries have terms of their own, so the app does not include them. It uses those of the DAISY app if that is installed. `build.sh --with-kit` includes them, only for a copy that you do not give to others.
- **Steam**, for the games of a Steam account.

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
