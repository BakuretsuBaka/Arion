# Arion

A lightweight, modern music player for **Android, macOS (Intel & Apple Silicon), Linux and Windows**, built with Flutter and Material 3.
Arion plays your local library and can search for music online.

UI inspired by [Symphony](https://github.com/zyrouge/symphony).

## Features

- **One search, every source** — songs, albums, artists and matches from your own library in one place, with a top result and recent searches. Results appear as each source answers; pick which sources the normal search asks, and reach the rest from their chip
- **Your library, Spotify-style** — tap ♡ to save any song (local or online) to **Liked Songs**, build **playlists**. ♡ on an album or someone else's playlist saves it to your library; the download button next to it downloads it
- **Playlists like Spotify** — a "⋯" menu with *Edit details* (your own cover photo, name, description), *Download* and *Delete*; without a photo the cover is a 2×2 grid of the first four albums
- **Synced lyrics** — fetched in the background from [LRCLIB](https://lrclib.net) (free, no account) while a song plays: a lyrics card under the player and a full-screen view that follows the song; tap a line to jump there. Cached for offline use; can be turned off
- **Albums that merge** — songs you save from online sources join your local files in Albums and Artists; songs from the same album land in the same album. Download-site watermarks in tags (e.g. `[mp3xa.cc]`) are removed
- **Full albums in-app** — open any Saavn or YouTube Music album or Internet Archive item and play, save or download the whole thing
- **Liked Songs work offline** — liking a song downloads it to `Music/Arion`; unliking deletes that download (your own files are never touched). Turn it off with the download button on Liked Songs or in Settings
- **Opens music links** — paste a YouTube Music, SoundCloud, JioSaavn, archive.org or KHInsider link into Search; on Android Arion can open these links directly (App info → Open by default → Add link)
- **Queue like Spotify** — songs you add play next, in the order you added them, before the rest of the album or playlist
- **Share** — songs as a link to their site; playlists as a link that opens a small page listing the songs (the playlist is inside the link, nothing is uploaded) and that Arion can add in one tap
- **Share with your name** — optionally set a name in Settings → Sharing; shared playlist pages then say who shared them
- **Backup** — export Liked Songs, playlists and settings to a file and import them on another device
- **Swipe a song to queue it**, swipe the mini player to skip, "Playing from" in the player
- **Picks up where you left off** — the queue and position are restored on launch; on desktop the window reopens at its last size and position
- **Settings for what matters** — theme, pure black, any accent colour (colour wheel or hex; used sparingly like Spotify's green), start tab, sources on/off, lyrics, skipping unplayable songs, cache clearing, keyboard shortcuts (desktop)
- **Built-in updater** — checks GitHub Releases on launch and installs new versions on all four platforms
- **Recently played** shows the albums and playlists you played from, not every song
- Queue, shuffle (a mode, like Spotify), repeat, compact layouts for phones and desktops

### Sources

| Source | In Arion |
| --- | --- |
| **JioSaavn** (via [ODSkyler/jiosaavn-api](https://github.com/ODSkyler/jiosaavn-api)) | songs, albums, playlists, artists — stream, save, download (96 / 160 / 320 kbps). The API server can be changed in Settings |
| **YouTube Music** (via [yt-dlp](https://github.com/yt-dlp/yt-dlp)) | songs, albums & playlists — stream, save, download (m4a) |
| **SoundCloud** (via [yt-dlp](https://github.com/yt-dlp/yt-dlp)) | tracks — stream, save, download |
| **Internet Archive** ([archive.org/details/audio](https://archive.org/details/audio)) | items as albums — stream, save, download. Sign in (Settings → Sources) for items only members can play |
| **Musify** ([musify.club](https://musify.club)) | songs — stream, save, download (in the main search) |
| **KHInsider** (via the [khinsider.squid.wtf](https://khinsider.squid.wtf/) mirror) | game soundtrack albums — stream, save, download (MP3) |
| **Lucida** ([lucida.to](https://lucida.to)) | *Lucida* filter in search; opens on the site (it sits behind a browser check) |

Every source can be switched off in Settings → Sources, or left out of the normal search and searched only from its chip.

On desktop, Arion downloads the official yt-dlp build on first launch and keeps it up to date (Settings → yt-dlp). On Android it is bundled via [youtubedl-android](https://github.com/JunkFood02/youtubedl-android).

Playlists can be made **available offline**: every song in them is downloaded and kept while it stays in the playlist.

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
