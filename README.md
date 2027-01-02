[![Buy Me a Coffee](https://img.shields.io/badge/Buy%20Me%20a%20Coffee-bakubaka-FFDD00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/bakubaka)

<div align="center">

<img src="assets/icon.png" alt="Arion icon" width="140">

# Arion

**Take back control of your music.**

[**Download the latest release**](https://github.com/BakuretsuBaka/Arion/releases/latest)

</div>

A free, open-source music player for **Android, iPhone, macOS, Linux and Windows**. It plays your own music files and searches YouTube Music, JioSaavn, SoundCloud, the Internet Archive and more, all in one place. It also has podcasts and internet radio. You can take your playlists with you, keep your devices in sync and listen together with friends. There are no accounts, ads or subscriptions.

<p align="center">
  <img src="docs/screenshots/player.png" alt="Now playing" width="900">
</p>

<p align="center">
  <img src="docs/screenshots/search.png" alt="Search across every source" width="445">
  <img src="docs/screenshots/album.png" alt="An album page" width="445">
</p>

**Contents:** [Features](#features) · [Sources](#sources) · [Install](#install) · [Using Arion](#using-arion) · [Privacy](#privacy) · [Building](#building)

## Features

**Finding music**
- **One search for everything.** Songs, albums, artists and playlists come from every source plus your own library, with a top result first. The chips narrow it to **Catalog**, **Independent**, **Game OSTs**, **Archive** or **Podcasts**, and then only those sources are asked. Settings can show a chip for every source instead.
- **Albums, artists and playlists.** Open one, then play it, shuffle it, save it with ♡ or download it. Albums show their release year. Shuffling an artist also mixes in their other songs, not only the popular ones.
- **Links.** Paste a link into Search to open or play it, including links from most video and audio sites.
- **Song mix.** *Start song mix* on any song plays similar songs that start from it, and an artist page’s ⋯ menu starts an artist mix. SoundCloud songs get SoundCloud’s own station, which is also used where YouTube Music has nothing similar. Artist pages end with *Fans also like*, and their ⋯ menu has *About* (and *Band members* on Musify pages). Album pages show the release date, label and copyright, tags and other versions.
- **Discover.** Home shows new releases, charts, playlists and trending songs from your sources. Moods and genres are on the Search page.
- **Music videos.** *Watch music video* in a song’s menu opens it on YouTube.
- **Don’t play this artist.** The same menu skips every song an artist is on, features included, until you allow them again.
- **Artist pages** show monthly listeners and followers, added up across sources. What one source’s page showed, such as shop links, band members or similar artists, also appears on that artist’s page elsewhere (both can be turned off).
- **Podcasts and radio.** Follow shows straight from their feeds, and browse internet radio stations by country. Where a feed has them, episodes come with chapters, transcripts, numbers and people, and the show with a support link.

**Listening**
- **If a song can't be played**, Arion looks for the same recording on your other sources and plays that. The song stays the same in your likes and playlists.
- **A queue that behaves.** Songs you add play next, in the order you added them. Shuffle and repeat are modes, and the player shows what you're playing from. If you turn it on, similar songs carry on after the last one.
- **Lossless.** With **Prefer FLAC when available** on, Arion looks for songs as FLAC on HiFi and NetEase.
- **Sound.** Gapless playback, crossfade of up to 12 seconds, volume normalization and an equalizer.
- **Audio Lab.** Make your own versions of songs: speed, pitch, reverb, bass and treble, trimming and fades, with presets such as Nightcore and Slowed + Reverb. A remix is saved as a song of its own, with no audio rewritten; its link or Arion code carries the effects, and **Save file as…** renders it into a FLAC file if you want one.
- **Synced lyrics** from [LRCLIB](https://lrclib.net): a lyrics card in the player and a full-screen view that follows the song, word by word if you switch that on and LRCLIB has the timing. Tap a line to jump to it. If the lyrics are wrong or off, choose others or move their timing. Downloads save them for offline. If you want other players to have them too, Arion can write them into downloaded files or put `.lrc` files beside them. Turn on **Search in lyrics** and searching your songs also finds words sung in them, in the lyrics Arion has on your device.
- **Lyrics editor.** **Edit lyrics** in the ⋮ menu of the song playing: type or import lyrics, tap along to time each line, slow the song down for fast parts, undo a mistimed tap, and preview the result before saving. You can export them as `.lrc` or `.txt`, or publish them to LRCLIB for others. It can be switched off in Settings.
- **Sleep timer**, and a **mini player** that stays on top on desktop, where Arion can also keep playing with its window closed.
- **Playback speed**, with or without the pitch changing along, kept separately for songs and podcasts.
- **Extras you can switch on:** a waveform seek bar for downloaded and local songs, play counts where a source gives them, and skipping the talking in music videos with SponsorBlock. A song's menu also shows its credits.
- **Picks up where you left off.** Your queue and position come back when you reopen the app.
- **The next song is ready early.** Arion fetches the next song in the queue while the current one plays, so it starts without loading; the host of a Jam gets the next five. With **Download on Wi-Fi only** on, this waits for Wi-Fi too; **Load ahead on Wi-Fi only** limits just this.
- **Explicit versions.** Turn on **Prefer explicit versions** and, when a song isn’t marked explicit, Arion looks for the explicit one in your sources. It can only find versions a source marks, and a song may take a moment longer to start.

**Your library**
- **Your own files.** Arion scans your music folders. Online songs you save land in the same Albums and Artists, next to your local files.
- **Bring your playlists.** Import them from Spotify, Deezer or Apple Music links, or from CSV, JSON and M3U files.
- **Liked Songs and playlists**, with your own cover, name and description.
- **Downloads** for offline listening, with an offline mode.
- **Tag and cover editing**, and optional adding of missing album covers.
- **On Repeat and Repeat Rewind**, made from your listening history.
- **Genres.** Your songs grouped by genre in the library. The genre comes from the song's source or the file's tags; for the rest Arion asks Deezer and Apple in the background and remembers the answer. In your library or Search, type `genre:pop` (or `genre:"hip hop"`) to keep one genre, like `source:musify` keeps one source.
- **Skip silent intros and outros** (turn it on in Settings). Downloaded songs and your own files start at the first sound and move on after the last one.
- **Smart shuffle.** Press shuffle twice on a playlist or Liked Songs to mix in similar songs, and keep the ones you like. In a playlist, the plus beside the heart adds such a song to it, and the minus takes it out again. It can be turned off in Settings.
- **Yearly Recap.** Minutes listened, top genres, top artists, songs and albums, your year month by month, your first song, your habits, how old your music is, a comparison with the year before, and a "Your Top Songs" playlist of your 100 most played songs, with its own cover. It is there from December 15 to January 15. Arion tells you once when it is ready, and it has a box on Home until the season ends.

**Together and across devices**
- **Sync** your devices over Wi-Fi, without an account or a server. If you want them to sync from anywhere, you can [run a small server yourself](server/sync/README.md).
- **Control the other one.** From the **Devices** button, play, pause, skip, shuffle, repeat, like the song and set the volume on a synced device, or move the music to it and back.
- **Jam.** People nearby join with a code and add songs to the queue.
- **Sharing** of songs, albums, artists, playlists and podcasts as links, files or Arion codes (QR codes).
- **Backups.** Export your library and settings to one file, or have Arion do it by itself.
- **ListenBrainz.** Arion can send it what you play, if you connect it.
- **Discord.** Shows the song you are playing on your profile (desktop, on by default; turn it off in Settings).

**The app**
- Light, dark and pure black themes, plus any accent colour. On Android and iPhone the app icon comes in twelve colours.
- English, German, French, Spanish and Russian.
- On Android, a home screen widget with the current song, previous, play and next.
- On Android and iPhone, Arion is in the share menu of other apps: share a music link to open it in Arion.
- A built-in updater on Android, macOS, Linux and Windows.

## Sources

| Source | What you get |
| --- | --- |
| **JioSaavn** (via [jiosaavn-api](https://github.com/ODSkyler/jiosaavn-api)) | Songs, albums, playlists and artists, up to 320 kbps |
| **ListenFree** (via the servers behind [listenfree.in](https://listenfree.in)) | The JioSaavn catalog, reached another way |
| **NetEase/Kugou** | NetEase and Kugou songs, some of them lossless, NetEase albums, artists and playlists |
| **HiFi** | TIDAL music through third-party servers, also lossless. Arion looks for new public servers once a day |
| **YouTube Music** (with [yt-dlp](https://github.com/yt-dlp/yt-dlp) as a fallback) | Songs, albums and playlists |
| **SoundCloud** (with yt-dlp for search and as a fallback) | Tracks, sets and artists. Some are only offered as 30-second previews |
| **Bandcamp** | Songs, albums and artists |
| **Audius** | Songs, albums, playlists and artists |
| **Mail.ru** | Songs uploaded by its users |
| **Internet Archive** | Items as albums, and its podcast collection as podcasts. Sign in under Settings → Search & sources to play members-only items |
| **Musify** | Songs. Its pictures are small, so Arion fetches larger ones from Apple; **Settings → Musify covers** picks which |
| **KHInsider** (via the [khinsider.squid.wtf](https://khinsider.squid.wtf/) mirror) | Game soundtracks. Single songs can be found too, with a [list of all titles](https://github.com/nmt3325/khinsider-index) you download once in Settings |
| **[Zophar's Domain](https://www.zophar.net/music)** | Search by game and stream or download individual tracks as MP3s |

In **Settings → Search & sources** you can turn each source off, leave it out of the main search, so only its chip asks it, and change their order. You can also set the JioSaavn quality and point Arion at your own copy of the API. The default JioSaavn server has public mirrors, followed by ListenFree when that source is enabled, and by more public servers either way. JioSaavn filters its catalog by country.

The online sources are unofficial ways in, so any of them can stop working when the site changes. For YouTube and SoundCloud, Arion asks the site for a song’s sound itself and leaves it to yt-dlp when that fails; downloads always go through yt-dlp. On desktop, Arion downloads yt-dlp on first launch and keeps it up to date. On Android and iPhone, yt-dlp is bundled.

With both enabled, Zophar's Domain and KHInsider can recover failed playback or downloads for matching game rips. Arion checks the game, platform, track name and duration before using the other source.

## Install

Get the file for your platform from [Releases](https://github.com/BakuretsuBaka/Arion/releases/latest):

| Platform | File | Notes |
| --- | --- | --- |
| Android | `Arion-android-universal.apk` | Or the APK for your phone's CPU type; most phones use `arm64-v8a`. |
| macOS (Intel + Apple Silicon) | `Arion-macos-universal.dmg` | The app isn't notarized. The first time, right-click it and choose **Open**, or run `xattr -cr /Applications/Arion.app`. |
| Windows x64 | `Arion-windows-x64-setup.exe` | Doesn't need admin rights. A portable `.zip` is also available. |
| Linux x64 | `Arion-linux-x64.tar.gz` | Needs `libmpv` (`sudo apt install libmpv2`). To start it, run `./Arion/arion`. |

After that, Arion updates itself, except on iPhone.

### iPhone

From version 1.23.0 (1 January 2027), for iOS 15 or newer. `Arion-ios-unsigned.ipa` isn't signed, so it is installed with a sideloading tool and your own Apple ID, for example [iloader](https://github.com/nab138/iloader):

1. Install the IPA with the tool while the iPhone is connected to your computer.
2. Turn on **Settings → Privacy & Security → Developer Mode**, and if iOS asks, trust your Apple ID under **Settings → General → VPN & Device Management**.

With a free Apple ID the app stops opening after 7 days: install it again over the old one, with the same Apple ID. Don't delete it first, or your library and downloads go with it. New versions are installed the same way.

To open a music link in Arion, share it from Safari or another app and choose **Arion**. iOS doesn't let other sites' links open in Arion by themselves.

Compared with the other platforms, iPhone has no home screen widget, Discord status or built-in updater. Downloads can pause when Arion is in the background and nothing is playing. Synced devices are paired with a code as usual, but the iPhone can't search the network for them: if an address changes, pair them again.

## Using Arion

### Search and links
Type in Search and pick a result, or narrow it with the chips. You can also paste a link:

| Link | What happens |
| --- | --- |
| YouTube and YouTube Music (also `@name` channel links), SoundCloud, Bandcamp, Audius, JioSaavn, ListenFree, Musify, Mail.ru, NetEase, TIDAL, archive.org, KHInsider | Opens the song, album, playlist or artist |
| An Apple Podcasts or fyyd link, or an archive.org podcast | Opens the show, or plays the episode |
| A Spotify podcast show or episode | Finds the show by name and opens it. Shows that exist only on Spotify can’t be played |
| An Arion code’s link | Plays the song or episode, or opens the album, playlist, artist or show |
| A catbox.moe link to an Arion playlist | Offers to add the playlist |
| A Zophar's Domain game page | Opens the game's soundtrack |
| A shared Arion playlist | Opens the playlist |
| Spotify, Deezer or Apple Music playlist | Imports it (see below) |
| A Spotify, Deezer or Apple Music album | Opens the same album from your sources |
| A Spotify, Deezer, Apple Music or JioSaavn artist | Opens that artist from your sources |
| A `spotify.link` or `link.deezer.com` share link | Follows it, then as above |
| A page on a site yt-dlp doesn't support | Only with Settings → Try links from unsupported sites |
| A Spotify, Deezer or Apple Music song | Looks for it in your sources and plays it |
| An Amazon Music, Napster, Pandora or Yandex Music song or album, or a song.link / album.link page | Asks song.link which one it is, then looks for it in your sources like the three above (Settings → Open links from more services; only the link is sent) |
| A web page with its own MP3 player (jPlayer) | Lists its songs and plays them one after another |
| A direct audio file (`.mp3`, `.m4a`, `.ogg`, `.opus`, `.flac`, `.wav`, `.aac`) | Plays it, with the tags and cover inside the file |
| A page on another site yt-dlp knows (Vimeo, Streamable, …) | Plays its sound |

On Android, Arion can also open these links when you tap them elsewhere: turn them on under **App info → Open by default → Add link**. archive.org isn't offered there, since its pages can also be books or films: paste those links into Arion.

Age-restricted and members-only videos can't be played from their own source.

### Arion codes
An Arion code is a QR code with the Arion seahorse. Choose **Arion code** in a song’s or episode’s menu, in the ⋯ menu of an album, playlist or artist page, or with the QR button on a podcast page. Scan it with the camera button in Search (Android, iPhone and macOS), or send its link.

- A song’s code names the song, so it plays from the other person’s own sources.
- A page’s code holds the page’s link. It is only offered when Arion can open that link. An artist is looked for by name if need be.
- Your own playlists get a code only with **Upload your playlists for links** on (see below).

### Bring your playlists with you
**Library → Import a playlist** takes a public Spotify, Deezer or Apple Music link, a CSV or JSON export (for example from [Exportify](https://exportify.net)), an M3U playlist, or an Arion playlist file. Arion looks up every song in your switched-on sources, in your order. Internet Archive, KHInsider and Zophar’s Domain are left out, since their own searches only find whole albums. Some songs may not be found, or a different version may match. A file named like "liked songs" goes to your Liked Songs.

### Your own files
Add your music folders in Settings, then **Rescan library** when files change. You can edit a song's tags and give songs, albums, playlists and artists your own pictures. **Edit album** in the ⋯ menu of an album from Your Library changes its name or cover for all its songs at once. Audio files can also be opened with Arion from your file manager.

**Copy liked files into Arion’s folder** (off by default) keeps a copy of a file you like from outside your music folders, so deleting the original doesn't lose it.

**Featured artists in titles** and **Producers in titles** (both off by default) read “feat.”, “ft.”, “(with …)” or “(prod. …)” in a title, and either list the song under those names too or move them to the artists. Files are not changed, unless you turn on **Write the cleaned names into my files**.

Type **artist:**, **album:** or **title:** in a search to look in that field only, such as `artist:zillakami` or `album:17`. **lyrics:** (`lyrics:"stop me now"`) finds your songs by words sung in them, also with **Search in lyrics** off. **year:** (`year:2018`, `year:2010-2019`), **length:** (`length:>5:00`), **explicit:yes/no** and **format:flac** filter by those, and **console:** (`console:snes`, `console:"game boy"`) by a game soundtrack's console.

When a search turns up a song you already have as a file, Arion uses your file, and remembers the song's online link for it.

### Offline
- Use the download button on an album, a playlist or Liked Songs.
- The download button on **Liked Songs** downloads every song you like, and removes the download when you unlike it.
- If a download fails for good, Arion takes the same song from another source.
- A download a synced device already has is taken from it over Wi-Fi, and stays a download of the song from its own source. When one device can't get a song, the other fetches it for it.
- When a song won't stream from any source, Arion can borrow the copy a synced device has downloaded.
- **Download on Wi-Fi only** waits for Wi-Fi.
- **Offline mode** shows and plays only what is on the device. A phone without a network says so above the player and offers it.
- **Settings → Storage** shows what takes up space and clears the cache.
- On a Mac, downloads can also be added to Apple's Music app.

### Sync and backup
- **Keep my devices in sync:** show a code on one device and enter or scan it on the other. While Arion is open on both and they're on the same Wi-Fi, they update each other: liked songs, playlists, albums, podcasts, recently played, listening history, where you left off, artist names you corrected, song details you edited, lyrics you chose, suggestions you turned down, your music files and the links known for them. **Sync settings too** adds your sources, listening preferences, how song details are shown, your Jam name and picture, and your ListenBrainz and archive.org logins.
- **Sync through a server** (optional): your devices then also sync when they aren't on the same Wi-Fi or not on at the same time. It is a small PHP file for ordinary web space that [you or a friend runs](server/sync/README.md). One server can serve several people, each with their own invite code and library. It only holds encrypted copies it can't read. Music files and the remote control stay on Wi-Fi; a song of yours whose file isn't on a device plays there from its link, if it has one. A file you uploaded yourself is also fetched from its link and saved to the download folder, following “Download on Wi-Fi only”.
- **Export library and settings** puts them in one file that you can import elsewhere. Importing adds and never removes.
- **Automatic backups** write that file to a folder you pick.

### Listening together and sharing
- **Jam:** the music plays on the host's device, and guests can also listen on their own devices, in step with the host. Guests on the same Wi-Fi or the host's hotspot join with a code, search and add songs, and tapping a song or Add to queue anywhere in Arion goes to the Jam. On Android, iPhone and macOS, guests can also scan the host's QR code in Arion to fill in the join code. The host decides whether guests can change what's playing. Guests can add their own files too; if one can't be sent, the host looks up the matching online song.
- **Share a song, album, artist or podcast** as a link to its page on the source site. With **Copy Arion links** on, Arion copies the Arion code’s link instead. Private podcast feed addresses that look like they hold your key aren’t copied.
- **Your own files** have a link once Arion has come across the same song online.
- **Links for your own files** (off by default, Settings → Sharing & Jam): for a file with no link, **Copy song link** can upload it to [catbox.moe](https://catbox.moe) to stay, or to its litterbox for 1 hour to 3 days. It asks before every upload, and can search online first so that nothing is uploaded when the song is found. Anyone with the link can get the file, and you can't delete it yourself, so upload only what you may share. In a Jam, such a link stands in for a file that can't be sent.
- **Upload to archive.org** (off by default, Settings → Sharing & Jam, shown while you are signed in there): **Copy song link** can upload a file with no link, and **Copy link** on an album’s page the whole album, to archive.org’s Community audio with the title, artists, tags and cover filled in; you can change them before it goes. Lyrics Arion has for a song go along as an `.lrc` or `.txt` file unless you untick them, and Arion shows them when the song is played from that page. The page is public and shows your archive.org email address, and Arion can’t delete it, so upload only what you may share. With links for your own files on as well, you choose catbox.moe or archive.org each time. Playlist files stay on catbox.moe.
- **Share a playlist** as a link to a small web page listing the songs, with an *Open in Arion* button. The playlist is stored inside the link itself, so sharing it uploads nothing. Files of yours are included when Arion knows their online song or you have uploaded them. Long playlists can be shared as a file instead.
- **Upload your playlists for links** (off by default, Settings → Sharing & Jam): **Copy playlist link** then uploads the playlist file to [catbox.moe](https://catbox.moe), after asking, and gives that short link, however long the playlist is. It also gives the playlist an Arion code. The file holds the songs, description, cover and your sharing name; anyone with the link can get it and you can’t delete it yourself.

### History and statistics
With **Listening history** on, you get On Repeat, Repeat Rewind and the Yearly Recap. A song counts as played after 30 seconds, or half of a short one. The same recording from different sources counts as one song. Synced devices share their history. It goes nowhere but to them (encrypted, if you sync through a server) and into your backups, and you can clear it at any time.

You can also scrobble to **ListenBrainz** by pasting your user token in Settings. It is off until you do.

### Keyboard shortcuts (desktop)

| Keys | Action |
| --- | --- |
| Space | Play / pause |
| Ctrl/⌘ + → / ← | Next / previous song |
| Ctrl/⌘ + ↑ / ↓ | Volume up / down |
| Ctrl/⌘ + F | Search |
| Ctrl/⌘ + C | Copy the page's or the playing song's link |
| Ctrl/⌘ + R | Reload the page |
| Ctrl/⌘ + Z | Undo removing songs from a playlist |
| Ctrl/⌘ + click, Shift + click | Pick several songs |
| Ctrl/⌘ + A, Esc | Pick all, or none, once some are picked |

Right-click picked songs to act on all of them, or drag songs with the mouse onto a playlist in the list that appears.

## Privacy

Arion has no account, ads or tracking of its own. It does talk to outside services to do its job, and they can see what you ask them for:

- **The sources** you have turned on see your searches and what you play or download.
- **LRCLIB** gets the artist and title of a song to find lyrics. If you publish lyrics from the editor, which asks you first, it also gets the lyrics, their timing, the album and the song’s length, and they become public.
- **Deezer** and **Apple's iTunes catalog** get artist, title or album names to find missing covers, album years, release details, larger Musify covers and similar artists. **JioSaavn**, when on, is also asked about artists other sources say little about.
- **Radio Browser** and each podcast's own server serve radio and podcasts.
- **GitHub** is asked for updates to Arion and yt-dlp. If it can’t be reached, **GitLab** is asked for updates to Arion. When HiFi is used, a [list of working HiFi servers](https://github.com/kipavy/spotube-plugin-lossless-sources) is read from GitHub at most once a day, unless you turn off **Find new HiFi servers** in Settings.
- **Discord**, if it is open on your computer, is told about your song unless you turn that off.
- **ListenBrainz**, if you connect it, receives the artist, title and album of what you play.
- **SponsorBlock**, if you turn on skipping non-music parts, is sent a short code made from the video's id.
- **archive.org** receives songs or albums of yours only if you switch that upload on and confirm it.
- **catbox.moe** or its litterbox receives a file or a playlist of yours only if you turn on the setting for it and confirm the upload.

## Building

```bash
flutter pub get
flutter run                      # current platform
flutter build apk --release      # Android
flutter build macos --release    # macOS
flutter build windows --release  # Windows
flutter build linux --release    # Linux (needs libgtk-3-dev and libmpv-dev)
```

iPhone needs two steps first, which fetch the Python that yt-dlp runs on and add it to the Xcode project:

```bash
python3 tool/ios_python.py       # with Python 3.13, so it is compiled ahead
ruby tool/ios_project.rb
flutter build ios --release --no-codesign
```

- Run the tests with `flutter test`.
- To also run live checks against the online sources, use `flutter test test/live --run-skipped`.
- Pushing a `vX.Y.Z` tag builds every platform and publishes a GitHub release.

## Note

Arion is only a client: it doesn't host any music. Use the online sources within their terms and the laws where you live, and support the artists you listen to.

## License

[AGPL-3.0](LICENSE)
