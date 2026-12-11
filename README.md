<div align="center">

<img src="assets/icon.png" alt="Arion icon" width="140">

# Arion

**Take back control of your music.**

[**Download the latest release**](https://github.com/BakuretsuBaka/Arion/releases/latest)

</div>

A free, open-source music player for **Android, macOS, Linux and Windows**. It plays your own music files and searches YouTube Music, JioSaavn, SoundCloud, the Internet Archive and more, all in one place. It works like Spotify, but there are no accounts, ads or subscriptions.

<p align="center">
  <img src="docs/screenshots/player.png" alt="Now playing" width="900">
</p>

<p align="center">
  <img src="docs/screenshots/search.png" alt="Search across every source" width="445">
  <img src="docs/screenshots/album.png" alt="An album page" width="445">
</p>

## Features

**Listening**
- **One search for everything.** Songs, albums and artists come from every source plus your own library, with a top result first. Filter by source with the chips.
- **Full albums and playlists.** Open any album or online playlist, then play it, shuffle it, save it with ♡ or download it.
- **Your own files.** Arion scans your music folders. Online songs you save land in the same Albums and Artists, next to your local files.
- **Your devices in sync.** Pair two of them with a code and they update each other over your Wi-Fi: liked songs, playlists, albums, podcasts, where you left off and your music files. No account, no server.
- **Yearly Recap.** Your year in music, like Spotify's Wrapped: minutes listened, top artists, songs and albums, and a "Your Top Songs" playlist of your 100 most played songs, made in December. Needs listening history.
- **Discord.** Optionally shows the song you are playing on your Discord profile (desktop, off by default).
- **Synced lyrics** from [LRCLIB](https://lrclib.net). There's a lyrics card in the player and a full-screen view that follows the song; tap a line to jump to it.
- **A Spotify-style queue.** Songs you add play next, in the order you added them. Shuffle and repeat are modes, and the player shows what you're playing from.
- **Picks up where you left off.** Your queue and position come back when you reopen the app.

**Your library**
- **Liked Songs and playlists.** Give a playlist your own cover, name and description.
- **Save albums and playlists** with ♡. Saving keeps them in your library without downloading them.
- **Download for offline** with the download button on any album, playlist or Liked Songs. Turn on “Download Liked Songs” to also download every song you like.
- **Recently played** shows the albums and playlists you played from.
- **Backup.** Export your Liked Songs, playlists and settings to one file, and import it on another device.

**Sharing**
- **Share a song** as a link to its page on the source site.
- **Share a playlist** as a link that opens a small web page listing the songs, with an *Open in Arion* button. The playlist is stored inside the link itself, so nothing is uploaded. You can add your name in Settings, and the page then says who shared it.
- **Paste a link into Search** to open it: YouTube Music, SoundCloud, JioSaavn, archive.org, KHInsider or a shared Arion playlist.

**Everything else**
- Light, dark and pure black themes, plus any accent colour.
- Keyboard shortcuts and a remembered window size on desktop.
- A built-in updater on all four platforms.

## Sources

| Source | What you get |
| --- | --- |
| **JioSaavn** (via [jiosaavn-api](https://github.com/ODSkyler/jiosaavn-api)) | Songs, albums, playlists and artists, up to 320 kbps |
| **YouTube Music** (via [yt-dlp](https://github.com/yt-dlp/yt-dlp)) | Songs, albums and playlists |
| **SoundCloud** (via yt-dlp) | Tracks |
| **Bandcamp** | Songs and albums, streaming only |
| **Audius** | Songs, albums, playlists and artists |
| **Mail.ru** | Songs uploaded by its users |
| **Internet Archive** | Items as albums. Sign in under Settings → Sources to play members-only items |
| **Musify** | Songs |
| **KHInsider** (via the [khinsider.squid.wtf](https://khinsider.squid.wtf/) mirror) | Game soundtracks |

You can turn each source off, or limit it to its own filter chip, in **Settings → Sources**. On desktop, Arion downloads yt-dlp on first launch and keeps it up to date. On Android, yt-dlp is bundled.

## Install

Get the file for your platform from [Releases](https://github.com/BakuretsuBaka/Arion/releases/latest):

| Platform | File | Notes |
| --- | --- | --- |
| Android | `Arion-android-universal.apk` | Or the APK for your phone's CPU type; most phones use `arm64-v8a`. |
| macOS (Intel + Apple Silicon) | `Arion-macos-universal.dmg` | The app isn't notarized. The first time, right-click it and choose **Open**, or run `xattr -cr /Applications/Arion.app`. |
| Windows x64 | `Arion-windows-x64-setup.exe` | Doesn't need admin rights. A portable `.zip` is also available. |
| Linux x64 | `Arion-linux-x64.tar.gz` | Needs `libmpv` (`sudo apt install libmpv2`). To start it, run `./Arion/arion`. |

After that, Arion updates itself.

## Building

```bash
flutter pub get
flutter run                      # current platform
flutter build apk --release      # Android
flutter build macos --release    # macOS
flutter build windows --release  # Windows
flutter build linux --release    # Linux (needs libgtk-3-dev and libmpv-dev)
```

- Run the tests with `flutter test`.
- To also run live checks against the online sources, use `flutter test test/live --run-skipped`.
- Pushing a `vX.Y.Z` tag builds every platform and publishes a GitHub release.

## Note

Arion is only a client: it doesn't host any music. Use the online sources within their terms and the laws where you live, and support the artists you listen to.

## License

[AGPL-3.0](LICENSE)
