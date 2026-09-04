# Sundial on the wrist

The Apple Watch app and its complications, plus the Xcode project that builds them together with
the Mac app. Read the *On your wrist* section of the top-level README first; this file is about
building.

## Layout

```
project.yml          XcodeGen spec: Mac app, watch app, widget, and the iOS stub for App Store Connect
Mac/                 entitlements for the Mac target (generated; the sources stay in ../src)
Watch/               the watch-only SwiftUI app; SunView.swift is the animated sun
Widget/              WidgetKit complications (circular, corner, rectangular, inline)
Stub/                the iOS app with no code that carries the watch app to App Store Connect
Shared/              store reader, text helpers, palette, sample figures
build.sh             generate the project, build, sign, install
```

`../src/Snapshot.swift` is compiled into the Mac app, the watch app and the widget: it is the one file that says what
crosses from the Mac to the watch.

## Building

```bash
brew install xcodegen         # once
./build.sh mac                # Mac app signed with the iCloud entitlement → ../Sundial.app
./build.sh watch              # watch app onto the paired Apple Watch
./build.sh sim                # watch app in the simulator with sample figures, and a screenshot
./build.sh testflight         # archive the iOS stub that carries the watch app; upload to App Store Connect
./build.sh project            # regenerate Sundial.xcodeproj only; then open it in Xcode
```

## TestFlight

App Store Connect has no watchOS platform: a watch-only app is uploaded as an iOS app with no code
(`SundialWatchStub`, product type `watchapp2-container`) that carries the watch app in `Watch/`.
That is how Xcode's own "Watch-only App" template is built, and an archive of the bare watch app
cannot be uploaded at all. Before the first upload, create the app record on App Store Connect:
platform iOS, bundle id `com.cams-nir.sundial.watch`. Then `./build.sh testflight`, wait for
processing, add yourself to an internal testing group, and install from TestFlight on the iPhone —
it lands on the paired watch.

The command line borrows Xcode's account session, which expires; for a session-free path, make an
App Store Connect API key (Users and Access › Integrations › Team Keys, App Manager) and export
`ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY_PATH` before running.

`build.sh` reads the version from `../VERSION`, regenerates `Sundial.xcodeproj` every time (the
project is not checked in), and passes `-allowProvisioningUpdates` so Xcode registers the App IDs
with the iCloud capability and your devices on the first run. Your Apple Developer team is not
stored in the repository: `build.sh` reads `$DEVELOPMENT_TEAM` if you set one, and otherwise takes
it off the signing certificate in your Keychain, so a fresh clone builds against whichever account
is signed in to Xcode.

The watch needs **Developer Mode** on (Settings › Privacy & Security › Developer Mode) and to be
awake and near its iPhone while installing. The watchOS platform has to be present in Xcode
(`xcodebuild -downloadPlatform watchOS`, several gigabytes).

## Seeing it without a watch

`./build.sh sim` installs the app in an Apple Watch simulator and launches it with
`SUNDIAL_SAMPLE=1`, under which `WristReader` returns made-up figures instead of reading iCloud
(a simulator that is not signed in to iCloud syncs nothing). It writes a screenshot next to the
build products.

## When the watch shows nothing

1. Is the Mac build the Xcode one? Run it from a terminal, or look in Console: it logs either
   `wrist: iCloud key-value store open` or `wrist: no iCloud entitlement in this build`.
2. Same Apple ID on the Mac and on the watch's iPhone, iCloud Drive on for both.
3. The first sync can take a minute or two; pull down in the app or tap the refresh button.
4. All three entitlements files must carry the same store identifier. `project.yml` writes the
   same string into each; if you edited one by hand, that is the first place to look.
