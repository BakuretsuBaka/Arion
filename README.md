# Arion

A lightweight, modern music player for **Android, macOS (Intel & Apple Silicon), Linux and Windows**, built with Flutter and Material 3.
Arion plays your local library and can search for music online.

UI inspired by [Symphony](https://github.com/zyrouge/symphony).

## Features

- Local library: For you, Songs, Albums and Artists tabs, sorting, library search, queue, shuffle and repeat
- Online search:
  | Source | In Arion |
  | --- | --- |
  | **Saavn** (via [saavn.odskyler.com](https://saavn.odskyler.com/)) | stream & download (96 / 160 / 320 kbps) |
  | **Internet Archive** ([archive.org/details/audio](https://archive.org/details/audio)) | browse items, stream & download MP3s |
  | **Musify** ([musify.club](https://musify.club)) | search results; tracks open on musify.club (the site needs sign-in to play/download) |
  | **Lucida** ([lucida.to](https://lucida.to)) | opens the search on lucida.to in your browser (Qobuz, Tidal, Deezer, Amazon, SoundCloud) |
- Downloads go to `Music/Arion` by default and appear in your library automatically
- Built-in updater: checks GitHub Releases on launch and installs new versions (APK installer on Android; replaces the app in place on macOS, Linux and Windows)
- Light / dark / pure-black themes with accent colours; adaptive layout for phones and desktops

## Downloads

Grab the latest build from the **Releases** page, or from the artifacts of the latest *Build Arion* workflow run:

| Platform | File |
| --- | --- |
| Android | `Arion-android-universal.apk` (or the per-ABI APK, e.g. `arm64-v8a` for most phones) |
| macOS (Intel + Apple Silicon) | `Arion-macos-universal.dmg` — the app is unsigned: right-click → **Open** the first time, or run `xattr -cr /Applications/Arion.app` |
| Linux x64 | `Arion-linux-x64.tar.gz` — needs `libmpv` (`sudo apt install libmpv2` or `libmpv1`); run `./Arion/arion` |
| Windows x64 | `Arion-windows-x64-setup.exe` (installer, no admin needed) or the portable `Arion-windows-x64.zip` |

## Building

```bash
flutter pub get
flutter run                      # current platform
flutter build apk --release      # Android
flutter build macos --release    # macOS universal
flutter build linux --release    # needs libgtk-3-dev, libmpv-dev
flutter build windows --release
```

Tests: `flutter test`; live checks against the online sources: `flutter test test/live --run-skipped`.

Pushing a tag like `v1.0.0` builds every platform and publishes a GitHub release.

## Note

Arion is a client. Use the online sources within their terms and the laws where you live, and support the artists you listen to.

## License

AGPL-3.0
