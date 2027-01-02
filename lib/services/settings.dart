import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'arion_server.dart';
import '../core/song_menu.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/genres.dart';
import 'genre_lookup.dart';
import 'local_upload.dart';
import 'recent_item.dart';
import 'profile_picture.dart';

class SettingsService extends ChangeNotifier {
  SettingsService(this._prefs) {
    ArionServer.useFelikode = arionServer == 'felikode';
  }

  final SharedPreferences _prefs;

  static const accents = <Color>[
    Color(0xFFD10200), // red (default)
    Color(0xFFFF6A13), // orange
    Color(0xFFF5C400), // yellow
    Color(0xFF1ED760), // Spotify green
    Color(0xFF2E8BFF), // blue
    Color(0xFF8B5CF6), // purple
    Color(0xFFFF3E8A), // pink
  ];

  /// Saved by name ('light', 'dark', 'system'); older versions saved the
  /// enum's position under 'themeMode', still read when 'theme' is missing.
  ThemeMode get themeMode {
    final named = _prefs.get('theme');
    if (named is String) return ThemeMode.values.asNameMap()[named] ?? ThemeMode.dark;
    final i = _prefs.get('themeMode');
    return i is int && i >= 0 && i < ThemeMode.values.length ? ThemeMode.values[i] : ThemeMode.dark;
  }

  set themeMode(ThemeMode v) => _set(() async {
        await _prefs.setString('theme', v.name);
        return _prefs.remove('themeMode');
      });

  /// A fresh install still has its setup questions to ask. Stays on this
  /// device, so it is in no backup.
  bool get setupPending => _prefs.getBool('setupPending') ?? false;
  set setupPending(bool v) => _set(() => _prefs.setBool('setupPending', v));

  Color get accent => Color(_prefs.getInt('accent') ?? accents.first.toARGB32());
  set accent(Color v) => _set(() => _prefs.setInt('accent', v.toARGB32()));

  /// Country for "Popular in …" on the Radio page (ISO code, e.g. "DE").
  /// Defaults to the region of the system language.
  String get radioCountry => _prefs.getString('radioCountry') ?? localeCountry();
  set radioCountry(String v) => _set(() => _prefs.setString('radioCountry', v.toUpperCase()));

  /// "DE" from "de_DE" / "de-DE.UTF-8"; "US" when the system doesn't say.
  static String localeCountry([String? locale]) {
    final m = RegExp(r'^[a-zA-Z]{2,3}[_-]([a-zA-Z]{2})(?![a-zA-Z])').firstMatch(locale ?? Platform.localeName);
    return m?.group(1)?.toUpperCase() ?? 'US';
  }

  bool get pureBlack => _prefs.getBool('pureBlack') ?? false;
  set pureBlack(bool v) => _set(() => _prefs.setBool('pureBlack', v));

  int get saavnQuality => _prefs.getInt('saavnQuality') ?? 320;
  set saavnQuality(int v) => _set(() => _prefs.setInt('saavnQuality', v));

  String get defaultSource => _prefs.getString('defaultSource') ?? 'saavn';
  set defaultSource(String v) => _set(() => _prefs.setString('defaultSource', v));

  List<String> get libraryFolders => _prefs.getStringList('libraryFolders') ?? [defaultMusicDir()];
  set libraryFolders(List<String> v) => _set(() => _prefs.setStringList('libraryFolders', v));

  String get downloadFolder => _prefs.getString('downloadFolder') ?? p.join(defaultMusicDir(), 'Arion');
  set downloadFolder(String v) => _set(() => _prefs.setString('downloadFolder', v));

  /// Base URL of a HiFi API server. Empty = built-in default.
  String get hifiHost => _prefs.getString('hifiHost') ?? '';
  set hifiHost(String v) => _set(() => _prefs.setString('hifiHost', v.trim()));

  /// Reads a list of working public HiFi servers once a day, to use new ones.
  bool get findHifiServers => _prefs.getBool('findHifiServers') ?? true;
  set findHifiServers(bool v) => _set(() => _prefs.setBool('findHifiServers', v));

  /// Base URL of the JioSaavn API (github.com/ODSkyler/jiosaavn-api). Empty = built-in default.
  String get saavnHost => _prefs.getString('saavnHost') ?? '';
  set saavnHost(String v) => _set(() => _prefs.setString('saavnHost', v.trim().replaceFirst(RegExp(r'/+$'), '')));

  /// Optional name shown on playlists you share ("Name shared a playlist").
  /// Only stored here; not an account.
  String get shareName => _prefs.getString('shareName') ?? '';
  set shareName(String v) => _set(() => _prefs.setString('shareName', v.trim()));

  /// Your picture for a Jam, a small JPEG as text; empty when there is none.
  /// Only stored here, and given to the others in a Jam.
  String get profilePicture => _prefs.getString('profilePicture') ?? '';
  set profilePicture(String v) => _set(() => _prefs.setString('profilePicture', v));

  /// Whether liking a file from outside your music folders copies it into
  /// Arion's folder.
  /// See [Track.featured].
  String get featuredArtists => const ['list', 'move'].contains(_prefs.getString('featuredArtists')) ? _prefs.getString('featuredArtists')! : 'off';
  set featuredArtists(String v) => _set(() => _prefs.setString('featuredArtists', v));

  /// See [Track.producers].
  String get producerCredits => const ['list', 'move'].contains(_prefs.getString('producerCredits')) ? _prefs.getString('producerCredits')! : 'off';
  set producerCredits(String v) => _set(() => _prefs.setString('producerCredits', v));

  bool get copyLikedFiles => _prefs.getBool('copyLikedFiles') ?? false;
  set copyLikedFiles(bool v) => _set(() => _prefs.setBool('copyLikedFiles', v));

  bool get downloadLiked => _prefs.getBool('downloadLiked') ?? false;
  set downloadLiked(bool v) => _set(() => _prefs.setBool('downloadLiked', v));

  /// Your Library › Albums: only albums you added, not every album your songs belong to.
  /// The Artists list shows only the artists you follow.
  bool get artistsFollowedOnly => _prefs.getBool('artistsFollowedOnly') ?? false;
  set artistsFollowedOnly(bool v) => _set(() => _prefs.setBool('artistsFollowedOnly', v));

  bool get albumsAddedOnly => _prefs.getBool('albumsAddedOnly') ?? false;
  set albumsAddedOnly(bool v) => _set(() => _prefs.setBool('albumsAddedOnly', v));

  /// Search, follow and listen to podcasts; on until you switch them off.
  bool get podcasts => _prefs.getBool('podcasts') ?? true;
  set podcasts(bool v) => _set(() => _prefs.setBool('podcasts', v));

  bool get autoEmbedCovers => _prefs.getBool('autoEmbedCovers') ?? true;
  set autoEmbedCovers(bool v) => _set(() => _prefs.setBool('autoEmbedCovers', v));

  /// Writes titles, artists and albums as the cleanup settings show them into
  /// your files. Off until asked for, and not carried to another device.
  bool get cleanNamesInFiles => _prefs.getBool('cleanNamesInFiles') ?? false;
  set cleanNamesInFiles(bool v) => _set(() => _prefs.setBool('cleanNamesInFiles', v));

  bool get offlineMode => _prefs.getBool('offlineMode') ?? false;
  set offlineMode(bool v) => _set(() => _prefs.setBool('offlineMode', v));

  bool get autoUpdate => _prefs.getBool('autoUpdate') ?? true;
  set autoUpdate(bool v) => _set(() => _prefs.setBool('autoUpdate', v));

  /// Reopen with the last queue and position (paused), like Spotify.
  bool get resumeSession => _prefs.getBool('resumeSession') ?? true;
  set resumeSession(bool v) => _set(() => _prefs.setBool('resumeSession', v));

  /// The app's pages, in navigation order.
  static const pages = ['home', 'search', 'radio', 'library'];
  static const _phoneBar = ['home', 'search', 'radio', 'library'];

  static String _currentPage(String page) => page == 'discover' ? 'home' : page;

  /// The page Arion opens on. Older versions stored a tab number.
  String get startPage {
    final saved = _prefs.getString('startPage');
    final page = saved == null ? null : _currentPage(saved);
    if (page != null && pages.contains(page)) return page;
    return const ['home', 'home', 'search', 'library'][(_prefs.getInt('startTab') ?? 0).clamp(0, 3)];
  }

  set startPage(String v) => _set(() => _prefs.setString('startPage', v));

  /// Whether pages left out of the bar can still be opened from the ⋯ menu.
  /// When off they are hidden altogether.
  bool get pagesInMenu => _prefs.getBool('pagesInMenu') ?? true;
  set pagesInMenu(bool v) => _set(() => _prefs.setBool('pagesInMenu', v));

  /// Pages shown in the bottom bar (phone) or sidebar (desktop).
  List<String> barPages({required bool wide}) {
    final stored = _prefs.getStringList(wide ? 'barPagesDesktop' : 'barPagesPhone');
    final shown = (stored ?? (wide ? pages : _phoneBar)).map(_currentPage).toSet();
    final list = [for (final p in pageOrder) if (shown.contains(p)) p];
    return list.isEmpty ? const ['home'] : list;
  }

  /// All pages in the order you arranged them (Settings → Appearance).
  /// Pages missing from the saved order (added by an update) go at the end.
  List<String> get pageOrder {
    final saved = _prefs.getStringList('pageOrder') ?? const <String>[];
    final order = saved
        .where((p) => p != 'discover' || !saved.contains('home'))
        .map(_currentPage)
        .where(pages.contains)
        .toSet();
    return [...order, for (final p in pages) if (!order.contains(p)) p];
  }

  /// Moves a page from [from] to [to] (indexes as in [pageOrder], and [to]
  /// as ReorderableListView gives it).
  void movePage(int from, int to) {
    final list = pageOrder;
    if (from < 0 || from >= list.length) return;
    if (to > from) to--;
    list.insert(to.clamp(0, list.length - 1), list.removeAt(from));
    _set(() => _prefs.setStringList('pageOrder', list));
  }

  /// Shows or hides a page in the bar; at least one page stays.
  void setInBar(String page, bool shown, {required bool wide}) {
    final set = barPages(wide: wide).toSet();
    shown ? set.add(page) : set.remove(page);
    if (set.isEmpty) return;
    _set(() => _prefs.setStringList(wide ? 'barPagesDesktop' : 'barPagesPhone', [for (final p in pageOrder) if (set.contains(p)) p]));
  }

  /// Fetch and show lyrics (LRCLIB).
  bool get lyricsEnabled => _prefs.getBool('lyricsEnabled') ?? true;
  set lyricsEnabled(bool v) => _set(() => _prefs.setBool('lyricsEnabled', v));

  /// Experimental editing and publishing, explicitly enabled on this device.
  /// Lyrics you haven't finished editing, per song. No one else needs to hear
  /// of each change.
  String? lyricsDraft(String id) => _prefs.getString('lyricsDraft:$id');
  void keepLyricsDraft(String id, String? draft) {
    final key = 'lyricsDraft:$id';
    if (draft == _prefs.getString(key)) return;
    unawaited(draft == null ? _prefs.remove(key) : _prefs.setString(key, draft));
  }

  bool get lyricsEditor => _prefs.getBool('lyricsEditor') ?? false;
  set lyricsEditor(bool v) => _set(() => _prefs.setBool('lyricsEditor', v));

  /// Desktop: the full player keeps its place when lyrics appear.
  bool get steadyPlayer => _prefs.getBool('steadyPlayer') ?? true;
  set steadyPlayer(bool v) => _set(() => _prefs.setBool('steadyPlayer', v));

  /// Covers with sharp corners instead of rounded ones.
  bool get squareCovers => _prefs.getBool('squareCovers') ?? false;
  set squareCovers(bool v) => _set(() => _prefs.setBool('squareCovers', v));

  /// The album's name by the artist's in the large player.
  bool get albumInPlayer => _prefs.getBool('albumInPlayer') ?? true;
  set albumInPlayer(bool v) => _set(() => _prefs.setBool('albumInPlayer', v));

  /// Whether the next songs are only loaded ahead on Wi-Fi; [wifiOnlyDownloads]
  /// covers them too.
  bool get wifiOnlyAhead => _prefs.getBool('wifiOnlyAhead') ?? false;
  set wifiOnlyAhead(bool v) => _set(() => _prefs.setBool('wifiOnlyAhead', v));

  /// Phones: download only over Wi-Fi.
  bool get wifiOnlyDownloads => _prefs.getBool('wifiOnlyDownloads') ?? false;
  set wifiOnlyDownloads(bool v) => _set(() => _prefs.setBool('wifiOnlyDownloads', v));

  /// App language: 'system' or 'en', 'de', 'es', 'fr', 'ru'.
  String get language => _prefs.getString('language') ?? 'system';
  set language(String v) => _set(() => _prefs.setString('language', v));

  /// Evens out loud and quiet songs.
  bool get normalizeVolume => _prefs.getBool('normalizeVolume') ?? false;
  set normalizeVolume(bool v) => _set(() => _prefs.setBool('normalizeVolume', v));

  /// Names you said are one artist, or are not (lowercase).
  List<String> get artistsTogether => _prefs.getStringList('artistsTogether') ?? const [];
  List<String> get artistsApart => _prefs.getStringList('artistsApart') ?? const [];
  void setArtistNames(List<String> together, List<String> apart) {
    _prefs.setStringList('artistsApart', apart);
    _set(() => _prefs.setStringList('artistsTogether', together));
  }

  /// The same for sync between devices: each name, and whether it is one artist.
  Map<String, Object?> get artistNamesForSync => {
    for (final name in artistsTogether) 'artist:$name': true,
    for (final name in artistsApart) 'artist:$name': false,
  };

  /// Takes what another device says about names. A name it doesn't mention
  /// stays: an older Arion leaves them all out, and taking a choice back is a
  /// choice too, never a name gone.
  void syncArtistNames(Map<String, Object?> before, Map<String, Object?> after) {
    final together = artistsTogether.toSet(), apart = artistsApart.toSet();
    var changed = false;
    for (final MapEntry(:key, value: one) in after.entries) {
      if (!key.startsWith('artist:') || one is! bool || one == before[key]) continue;
      final name = key.substring('artist:'.length);
      final (to, from) = one ? (together, apart) : (apart, together);
      if (name.isEmpty || name.length > 200 || to.length >= 2000 && !to.contains(name)) continue;
      changed = to.add(name) | from.remove(name) || changed;
    }
    if (changed) setArtistNames(together.toList(), apart.toList());
  }

  /// The seek bar drawn as the song's loudness.
  bool get waveformSeekBar => _prefs.getBool('waveformSeekBar') ?? false;
  set waveformSeekBar(bool v) => _set(() => _prefs.setBool('waveformSeekBar', v));

  /// With the waveform on, whether the bar at the bottom keeps the plain one.
  bool get waveformPlayerOnly => _prefs.getBool('waveformPlayerOnly') ?? false;
  set waveformPlayerOnly(bool v) => _set(() => _prefs.setBool('waveformPlayerOnly', v));

  /// Links for your own files by uploading them. Someone who had picked a
  /// duration before there was a switch keeps it on.
  bool get localLinks => _prefs.getBool('localLinks') ?? (_prefs.getInt('localLinkHours') ?? 0) != 0;
  set localLinks(bool v) => _set(() => _prefs.setBool('localLinks', v));

  /// How many hours an upload link lasts, -1 for good: the slider, for your
  /// own files and your playlists alike.
  int get linkHours {
    final v = _prefs.getInt('localLinkHours');
    return LocalUpload.choices.contains(v) ? v! : -1;
  }

  /// What the slider sets. A saved duration without a saved switch counts as
  /// "on" (see [localLinks]), so the switch is saved as it is first: moving the
  /// slider for playlists mustn't turn links for your own files on.
  set linkHours(int v) {
    if (_prefs.getBool('localLinks') == null) _prefs.setBool('localLinks', localLinks).ignore();
    localLinkHours = v;
  }

  /// [linkHours] for your own files, and 0 while links for them are off.
  /// Setting it doesn't turn the feature on.
  int get localLinkHours => ownLinks ? linkHours : 0;

  /// Whether files of your own get links, through either upload service.
  bool get ownLinks => localLinks || archiveUploads;

  set localLinkHours(int v) => _set(() => _prefs.setInt('localLinkHours', v));

  /// How loud Arion itself played last, on computers.
  double get volume => (_prefs.getDouble('volume') ?? 100).clamp(1, 100).toDouble();
  set volume(double v) => _prefs.setDouble('volume', v).ignore();

  /// Whether songs and albums of your own can be uploaded to archive.org, while
  /// you are signed in there. With [localLinks] too, each upload asks which.
  /// Playlist files stay on catbox.
  bool get archiveUploads => _prefs.getBool('archiveUploads') ?? false;
  set archiveUploads(bool v) => _set(() => _prefs.setBool('archiveUploads', v));

  /// Whether such a file is searched for online first, which sends its title
  /// and artist to your search sources.
  bool get localLinkSearch => _prefs.getBool('localLinkSearch') ?? false;
  set localLinkSearch(bool v) => _set(() => _prefs.setBool('localLinkSearch', v));


  /// Seconds a song fades out at its end and the next fades in (0 = off).
  int get fadeSeconds => _prefs.getInt('fadeSeconds') ?? 0;
  set fadeSeconds(int v) => _set(() => _prefs.setInt('fadeSeconds', v));

  /// Equalizer: gain in dB (-12…12) for 60 Hz, 230 Hz, 910 Hz, 3.6 kHz, 14 kHz.
  bool get eqOn => _prefs.getBool('eqOn') ?? false;
  set eqOn(bool v) => _set(() => _prefs.setBool('eqOn', v));
  List<int> get eqGains {
    final l = _prefs.getStringList('eqGains');
    return l != null && l.length == 5 ? [for (final x in l) int.tryParse(x) ?? 0] : List.filled(5, 0);
  }

  set eqGains(List<int> v) => _set(() => _prefs.setStringList('eqGains', [for (final x in v) '$x']));

  /// Mac: hand downloads to Apple's Music app. Both are about this computer,
  /// so backups leave them out.
  bool get addToMusicApp => _prefs.getBool('addToMusicApp') ?? false;
  set addToMusicApp(bool v) => _set(() => _prefs.setBool('addToMusicApp', v));
  Set<String> get addedToMusic => (_prefs.getStringList('addedToMusic') ?? const []).toSet();
  set addedToMusic(Set<String> v) => _set(() => _prefs.setStringList('addedToMusic', v.toList()));

  /// Where automatic backups go; empty = off. About this device, so backups
  /// leave these out.
  String get autoBackupFolder => _prefs.getString('autoBackupFolder') ?? '';
  set autoBackupFolder(String v) => _set(() => _prefs.setString('autoBackupFolder', v));
  int get autoBackupAt => _prefs.getInt('autoBackupAt') ?? 0;
  set autoBackupAt(int v) => _prefs.setInt('autoBackupAt', v);

  /// Tells this device's automatic backups from another's in the same folder.
  String get backupTag {
    var tag = _prefs.getString('backupTag');
    if (tag == null) {
      final random = Random.secure();
      tag = [for (var i = 0; i < 6; i++) random.nextInt(16).toRadixString(16)].join();
      _prefs.setString('backupTag', tag);
    }
    return tag;
  }

  String get autoBackupHash => _prefs.getString('autoBackupHash') ?? '';
  set autoBackupHash(String v) => _prefs.setString('autoBackupHash', v);

  /// One song runs into the next without a pause, like Spotify.
  bool get gapless => _prefs.getBool('gapless') ?? true;
  set gapless(bool v) => _set(() => _prefs.setBool('gapless', v));

  /// Song count and total time over each part of the queue. On by default.
  bool get queueTotals => _prefs.getBool('queueTotals') ?? true;
  set queueTotals(bool v) => _set(() => _prefs.setBool('queueTotals', v));

  /// How many genres a song is listed under in Genres and `genre:` searches.
  int get genreLimit => (_prefs.getInt('genreLimit') ?? GenreLookup.defaultLimit).clamp(1, storedGenres);
  set genreLimit(int v) => _set(() => _prefs.setInt('genreLimit', v.clamp(1, storedGenres)));

  /// When LRCLIB has no lyrics, YouTube Music's (plain text, no timing).
  bool get lyricsOtherSources => _prefs.getBool('lyricsOtherSources') ?? true;
  set lyricsOtherSources(bool v) => _set(() => _prefs.setBool('lyricsOtherSources', v));

  /// Lyrics light up word by word where LRCLIB has each word's time.
  bool get wordLyrics => _prefs.getBool('wordLyrics') ?? false;
  set wordLyrics(bool v) => _set(() => _prefs.setBool('wordLyrics', v));

  /// Moods and genres on the Search page, before the search bar is clicked.
  bool get searchCategories => _prefs.getBool('searchCategories') ?? true;
  set searchCategories(bool v) => _set(() => _prefs.setBool('searchCategories', v));

  /// The chips above search results: 'groups' (Catalog, Independent, …) or
  /// 'sources' (each on its own, with Songs, Albums and Playlists).
  String get searchChips => _prefs.getString('searchChips') == 'sources' ? 'sources' : 'groups';
  set searchChips(String v) => _set(() => _prefs.setString('searchChips', v));

  /// How often a song was played, beside it, where its source says.
  bool get playCounts => _prefs.getBool('playCounts') ?? false;
  set playCounts(bool v) => _set(() => _prefs.setBool('playCounts', v));

  /// Release date, label and copyright under an album's songs.
  bool get albumDetails => _prefs.getBool('albumDetails') ?? true;
  set albumDetails(bool v) => _set(() => _prefs.setBool('albumDetails', v));

  /// Deezer and JioSaavn are asked for similar artists when nobody else named any.
  bool get moreSimilarArtists => _prefs.getBool('moreSimilarArtists') ?? true;
  set moreSimilarArtists(bool v) => _set(() => _prefs.setBool('moreSimilarArtists', v));


  /// Entries left out of song menus ([songMenuEntries]).
  Set<String> get songMenuHidden => {
    ...?_prefs.getStringList('songMenuHidden'),
    // The switch this setting grew out of.
    if (!_prefs.containsKey('songMenuHidden') && _prefs.getBool('musicVideoButton') == false) 'musicVideo',
  };
  void setInSongMenu(String id, bool shown) {
    final hidden = songMenuHidden;
    shown ? hidden.remove(id) : hidden.add(id);
    _set(() => _prefs.setStringList('songMenuHidden', [...hidden]));
  }

  /// Artist pages ask every source that counts followers and add them up.
  /// Off: one count, as the page finds it.
  bool get combineFollowers => _prefs.getBool('combineFollowers') ?? true;
  set combineFollowers(bool v) => _set(() => _prefs.setBool('combineFollowers', v));

  /// What one source's artist page told also shows on the others, see
  /// ArtistMemory.
  bool get rememberArtists => _prefs.getBool('rememberArtists') ?? true;
  set rememberArtists(bool v) => _set(() => _prefs.setBool('rememberArtists', v));

  /// Tags under albums and in About.
  bool get tagChips => _prefs.getBool('tagChips') ?? true;
  set tagChips(bool v) => _set(() => _prefs.setBool('tagChips', v));

  /// Chapters, transcripts, episode numbers and people, where a feed has them.
  bool get podcastExtras => _prefs.getBool('podcastExtras') ?? true;
  set podcastExtras(bool v) => _set(() => _prefs.setBool('podcastExtras', v));

  /// When Apple's directory finds no podcast (or is down), fyyd's.
  bool get podcastsOtherDirectories => _prefs.getBool('podcastsOtherDirectories') ?? true;
  set podcastsOtherDirectories(bool v) => _set(() => _prefs.setBool('podcastsOtherDirectories', v));

  /// Skip the parts of YouTube music videos that aren't the song (SponsorBlock).
  bool get skipNonMusic => _prefs.getBool('skipNonMusic') ?? false;
  set skipNonMusic(bool v) => _set(() => _prefs.setBool('skipNonMusic', v));

  /// Also those nobody has voted on yet.
  bool get skipNonMusicUnrated => _prefs.getBool('skipNonMusicUnrated') ?? false;
  set skipNonMusicUnrated(bool v) => _set(() => _prefs.setBool('skipNonMusicUnrated', v));

  /// Songs are looked up online (Deezer, Apple) for their genre.
  bool get lookupGenres => _prefs.getBool('lookupGenres') ?? true;
  set lookupGenres(bool v) => _set(() => _prefs.setBool('lookupGenres', v));

  /// Artists are looked up online for a photo.
  bool get lookupArtistPhotos => _prefs.getBool('lookupArtistPhotos') ?? true;
  set lookupArtistPhotos(bool v) => _set(() => _prefs.setBool('lookupArtistPhotos', v));

  /// Credits like "A & B" are looked up online: one artist or two?
  bool get lookupArtistNames => _prefs.getBool('lookupArtistNames') ?? true;
  set lookupArtistNames(bool v) => _set(() => _prefs.setBool('lookupArtistNames', v));

  /// Shuffle has a third state on playlists and Liked Songs.
  bool get smartShuffle => _prefs.getBool('smartShuffle') ?? true;
  set smartShuffle(bool v) => _set(() => _prefs.setBool('smartShuffle', v));

  /// Songs of the list between two suggestions.
  int get smartShuffleEvery => (_prefs.getInt('smartShuffleEvery') ?? 3).clamp(1, smartShuffleMost);
  set smartShuffleEvery(int v) => _set(() => _prefs.setInt('smartShuffleEvery', v));

  /// How many of the next songs are fetched ahead, so they start at once.
  static const preloadMost = 10;
  int get preloadSongs => (_prefs.getInt('preloadSongs') ?? 1).clamp(0, preloadMost);
  set preloadSongs(int v) => _set(() => _prefs.setInt('preloadSongs', v));
  static const smartShuffleMost = 10;

  /// Suggestions turned down for a list.
  Set<String> turnedDown(String list) => {...?_prefs.getStringList('smartNo:$list')};
  void turnDown(String list, String song) => turnDownAll({list: [song]});

  /// Every list's, for backups and your other devices.
  Map<String, List<String>> get allTurnedDown => {
    for (final key in _prefs.getKeys())
      if (key.startsWith('smartNo:')) key.substring(8): _prefs.getStringList(key) ?? const [],
  };

  /// Adds to them; none is taken back.
  void turnDownAll(Map<dynamic, dynamic> lists) {
    var changed = false;
    for (final MapEntry(key: list, value: songs) in lists.entries) {
      if (list is! String || list.length > 200 || songs is! List) continue;
      final known = turnedDown(list);
      final before = known.length;
      known.addAll(songs.whereType<String>().where((song) => song.length <= 1000));
      if (known.length == before || known.length > 5000) continue;
      _prefs.setStringList('smartNo:$list', [...known]);
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// A pasted upload named from its title, with only a video frame for a
  /// picture, gets the song's cover looked up.
  bool get uploadCovers => _prefs.getBool('uploadCovers') ?? true;
  set uploadCovers(bool v) => _set(() => _prefs.setBool('uploadCovers', v));

  /// Songs with no cover of their own, including your files, are looked up
  /// online. On until you switch it off.
  bool get lookupCovers => _prefs.getBool('lookupCovers') ?? true;
  set lookupCovers(bool v) => _set(() => _prefs.setBool('lookupCovers', v));

  /// Where a Musify song's large cover comes from: Apple's of the same release
  /// ('release'), Apple's of any release ('any'), or Musify's own ('own').
  String get musifyCovers => _prefs.getString('musifyCovers') ?? 'release';
  set musifyCovers(String v) => _set(() => _prefs.setString('musifyCovers', v));

  /// FLAC instead of MP3 from every source that offers both (HiFi, NetEase,
  /// KHInsider and Zophar's Domain).
  bool get preferFlac => _prefs.getBool('preferFlac') ?? false;
  set preferFlac(bool v) => _set(() => _prefs.setBool('preferFlac', v));

  /// Play and download the explicit version of a song where one is found.
  bool get preferExplicit => _prefs.getBool('preferExplicit') ?? false;
  set preferExplicit(bool v) => _set(() => _prefs.setBool('preferExplicit', v));

  /// A changed playback speed keeps the song's pitch.
  bool get preservePitch => _prefs.getBool('preservePitch') ?? true;
  set preservePitch(bool v) => _set(() => _prefs.setBool('preservePitch', v));

  /// The playback speed of songs, and that of podcasts.
  double get musicSpeed => _prefs.getDouble('musicSpeed') ?? 1;
  set musicSpeed(double v) => _set(() => _prefs.setDouble('musicSpeed', v));
  double get podcastSpeed => _prefs.getDouble('podcastSpeed') ?? 1;
  set podcastSpeed(double v) => _set(() => _prefs.setDouble('podcastSpeed', v));

  /// "Copy playlist link" puts your playlist on catbox.moe, after asking.
  bool get playlistUploads => _prefs.getBool('playlistUploads') ?? false;
  set playlistUploads(bool v) => _set(() => _prefs.setBool('playlistUploads', v));

  /// The link a playlist with this [hash] was uploaded to, while it works and
  /// lasts as long as asked for: [lifetime] in hours, below 0 for good.
  String? playlistLink(String hash, {required int lifetime, DateTime? now}) {
    for (final line in _prefs.getStringList('playlistLinks') ?? const <String>[]) {
      // "hash link", then when the link ends and for how long it was made, if
      // it does end.
      final parts = line.split(' ');
      if (parts.length < 2 || parts[0] != hash) continue;
      final expires = parts.length > 2 ? int.tryParse(parts[2]) : null;
      if (expires == null) {
        if (lifetime < 0) return parts[1];
        continue;
      }
      final left = expires - (now ?? DateTime.now()).millisecondsSinceEpoch;
      final hours = parts.length > 3 ? int.tryParse(parts[3]) : null;
      if (hours == lifetime && left >= const Duration(minutes: 2).inMilliseconds) return parts[1];
    }
    return null;
  }

  void notePlaylistLink(String hash, String link, {DateTime? expires, int? hours}) => _prefs.setStringList('playlistLinks', [
        [hash, link, if (expires != null) '${expires.millisecondsSinceEpoch}', if (expires != null && hours != null) '$hours'].join(' '),
        ...(_prefs.getStringList('playlistLinks') ?? const <String>[]).where((line) => !line.startsWith('$hash ')).take(99),
      ]).ignore();

  /// Links from Amazon Music, Napster, Pandora, Yandex Music and song.link are
  /// looked up through song.link, which is sent the link.
  bool get songLinkLookup => _prefs.getBool('songLinkLookup') ?? true;
  set songLinkLookup(bool v) => _set(() => _prefs.setBool('songLinkLookup', v));

  /// "Copy link" gives song.link pages for the sources song.link knows.
  /// "Copy song link" and Discord give the link of the song's Arion code
  /// instead. It and [shareSongLinks] are one or the other.
  bool get shareArionLinks => _prefs.getBool('shareArionLinks') ?? false;
  set shareArionLinks(bool v) => _set(() {
        if (v) _prefs.setBool('shareSongLinks', false);
        return _prefs.setBool('shareArionLinks', v);
      });

  /// Where Arion codes and playlist links lead: "github" or "felikode" (see
  /// [ArionServer]).
  String get arionServer => _prefs.getString('arionServer') == 'felikode' ? 'felikode' : 'github';
  set arionServer(String v) => _set(() {
        ArionServer.useFelikode = v == 'felikode';
        return _prefs.setString('arionServer', v);
      });

  bool get shareSongLinks => _prefs.getBool('shareSongLinks') ?? false;
  set shareSongLinks(bool v) => _set(() {
        if (v) _prefs.setBool('shareArionLinks', false);
        return _prefs.setBool('shareSongLinks', v);
      });

  /// "Listen to this song" and "Get Arion" under the Discord status.
  bool get discordButtons => _prefs.getBool('discordButtons') ?? true;
  set discordButtons(bool v) => _set(() => _prefs.setBool('discordButtons', v));

  /// The ListenBrainz user token, and whose it is; empty = no scrobbling.
  /// A secret, so neither is part of backups.
  String get listenBrainzToken => _prefs.getString('listenBrainzToken') ?? '';
  String get listenBrainzUser => _prefs.getString('listenBrainzUser') ?? '';

  /// When that account was connected or taken off: 0 for one from before this
  /// was kept, -1 when there never was one.
  int get listenBrainzAt => _prefs.getInt('listenBrainzAt') ?? (listenBrainzToken.isEmpty ? -1 : 0);
  void connectListenBrainz(String token, String user, {int? at}) => _set(() {
        // Always later than the last time, whatever the other device's clock said.
        _prefs.setInt('listenBrainzAt', at ?? max(DateTime.now().millisecondsSinceEpoch, listenBrainzAt + 1));
        _prefs.setString('listenBrainzUser', user);
        if (token.isEmpty) _prefs.remove('listenBrainzPending');
        _prefs.remove('listenBrainzRejected');
        return _prefs.setString('listenBrainzToken', token);
      });

  /// ListenBrainz no longer takes the token: it was made anew or taken back.
  bool get listenBrainzRejected => _prefs.getBool('listenBrainzRejected') ?? false;
  set listenBrainzRejected(bool v) {
    if (v != listenBrainzRejected) _set(() => _prefs.setBool('listenBrainzRejected', v));
  }

  /// The version an update was last offered for without being asked.
  String get updateOffered => _prefs.getString('updateOffered') ?? '';
  set updateOffered(String v) => _prefs.setString('updateOffered', v).ignore();

  /// Listens not sent yet.
  List<String> get listenBrainzPending => _prefs.getStringList('listenBrainzPending') ?? const [];
  set listenBrainzPending(List<String> v) => _prefs.setStringList('listenBrainzPending', v).ignore();

  /// Try pasted links from sites yt-dlp has no extractor for. Off by default.
  /// This and [genericPages] stay on this device: they're no part of backups.
  bool get genericLinks => _prefs.getBool('genericLinks') ?? false;
  set genericLinks(bool v) => _set(() => _prefs.setBool('genericLinks', v));

  /// Pages the user pasted that only opened that way. Songs from other people
  /// never get here, so their addresses stay limited to known sites.
  List<String> get genericPages => _prefs.getStringList('genericPages') ?? const [];
  void trustPage(String page) {
    if (genericPages.contains(page)) return;
    _set(() => _prefs.setStringList('genericPages', [...genericPages, page]));
  }

  bool mayOpenAnyPage(String page) => genericLinks && genericPages.contains(page);

  /// Shows what is playing on your Discord profile. On unless you turn it off.
  bool get discordPresence => _prefs.getBool('discordPresence') ?? true;
  set discordPresence(bool v) => _set(() => _prefs.setBool('discordPresence', v));

  /// Both on until you switch them off; the history can be cleared in Settings.
  bool get recordHistory => _prefs.getBool('recordHistory') ?? true;
  set recordHistory(bool v) => _set(() => _prefs.setBool('recordHistory', v));
  bool get smartPlaylists => _prefs.getBool('smartPlaylists') ?? true;
  set smartPlaylists(bool v) => _set(() => _prefs.setBool('smartPlaylists', v));

  /// Whether clicking a song in Search also queues the other results.
  bool get queueSearchResults => _prefs.getBool('queueSearchResults') ?? false;
  set queueSearchResults(bool v) => _set(() => _prefs.setBool('queueSearchResults', v));

  /// When the last song ends, carry on with a radio made from it.
  bool get radioWhenDone => _prefs.getBool('radioWhenDone') ?? false;
  set radioWhenDone(bool v) => _set(() => _prefs.setBool('radioWhenDone', v));

  /// Desktop: closing the window leaves Arion playing, in the tray or Dock.
  bool get keepPlayingWhenClosed => _prefs.getBool('keepPlayingWhenClosed') ?? false;
  set keepPlayingWhenClosed(bool v) => _set(() => _prefs.setBool('keepPlayingWhenClosed', v));

  /// Downloads also save the song's lyrics, for offline.
  /// Searching your songs also looks in their lyrics.
  /// Silence at the start and end of your files is skipped.
  bool get skipSilence => _prefs.getBool('skipSilence') ?? false;
  set skipSilence(bool v) => _set(() => _prefs.setBool('skipSilence', v));

  bool get searchLyrics => _prefs.getBool('searchLyrics') ?? false;
  set searchLyrics(bool v) => _set(() => _prefs.setBool('searchLyrics', v));

  bool get lyricsWithDownloads => _prefs.getBool('lyricsWithDownloads') ?? true;
  set lyricsWithDownloads(bool v) => _set(() => _prefs.setBool('lyricsWithDownloads', v));

  /// Lyrics written into downloaded files' tags: 'off', 'plain' or 'timed'.
  String get lyricsInTags {
    final v = _prefs.getString('lyricsInTags');
    return v == 'plain' || v == 'timed' ? v! : 'off';
  }

  set lyricsInTags(String v) => _set(() => _prefs.setString('lyricsInTags', v));

  /// Timed lyrics as a .lrc file next to each download.
  bool get lyricsLrcFiles => _prefs.getBool('lyricsLrcFiles') ?? false;
  set lyricsLrcFiles(bool v) => _set(() => _prefs.setBool('lyricsLrcFiles', v));

  /// Artist and song taken from the titles of YouTube and SoundCloud uploads.
  bool get namesFromTitles => _prefs.getBool('namesFromTitles') ?? true;
  set namesFromTitles(bool v) => _set(() => _prefs.setBool('namesFromTitles', v));

  /// Look the artist up before splitting an upload's title.
  bool get checkTitleArtists => _prefs.getBool('checkTitleArtists') ?? false;
  set checkTitleArtists(bool v) => _set(() => _prefs.setBool('checkTitleArtists', v));

  /// The seahorse's colour on the phone's home screen; this device's own.
  String get appIcon => _prefs.getString('appIcon') ?? 'red';
  set appIcon(String v) => _set(() => _prefs.setString('appIcon', v));

  /// Move on to the next song when one can't be played.
  bool get skipUnplayable => _prefs.getBool('skipUnplayable') ?? true;
  set skipUnplayable(bool v) => _set(() => _prefs.setBool('skipUnplayable', v));

  /// Online sources the user switched off (ids), left out of Search and Discover.
  Set<String> get disabledSources => (_prefs.getStringList('disabledSources') ?? const []).toSet();
  /// Every source is on until you switch it off.
  bool sourceEnabled(String id) => !disabledSources.contains(id);
  void setSourceEnabled(String id, bool on) {
    final s = disabledSources;
    on ? s.remove(id) : s.add(id);
    _set(() => _prefs.setStringList('disabledSources', s.toList()));
  }

  /// Sources the normal ("All") search skips; they're still searched when
  /// their chip is tapped.
  Set<String> get notInAllSearch => (_prefs.getStringList('notInAllSearch') ?? const []).toSet();
  bool inAllSearch(String id) => !notInAllSearch.contains(id);
  void setInAllSearch(String id, bool on) {
    final s = notInAllSearch;
    on ? s.remove(id) : s.add(id);
    _set(() => _prefs.setStringList('notInAllSearch', s.toList()));
  }

  /// [all] in the order you arranged the sources (Settings → Search & sources).
  /// Sources you haven't moved (added by an update) go at the end.
  List<T> inSourceOrder<T>(Iterable<T> all, String Function(T) id) {
    final saved = _prefs.getStringList('sourceOrder') ?? const <String>[];
    final list = all.toList();
    final place = {
      for (final (i, x) in list.indexed) id(x): saved.contains(id(x)) ? saved.indexOf(id(x)) : saved.length + i,
    };
    return list..sort((a, b) => place[id(a)]!.compareTo(place[id(b)]!));
  }

  /// Changes when the order does, for widgets that only need to know that.
  String get sourceOrderKey => (_prefs.getStringList('sourceOrder') ?? const []).join(',');

  void setSourceOrder(List<String> ids) => _set(() => _prefs.setStringList('sourceOrder', ids));

  List<String> get recentSearches => _prefs.getStringList('recentSearches') ?? const [];
  void addRecentSearch(String q) {
    final list = [q, ...recentSearches.where((s) => s.toLowerCase() != q.toLowerCase())].take(12).toList();
    _set(() => _prefs.setStringList('recentSearches', list));
  }

  void removeRecentSearch(String q) =>
      _set(() => _prefs.setStringList('recentSearches', [...recentSearches.where((s) => s != q)]));

  /// What you opened or played from search results, newest first.
  List<RecentItem> get recentItems => [for (final s in _prefs.getStringList('recentItems') ?? const []) ?RecentItem.decode(s)];
  void addRecentItem(RecentItem item) => _setRecentItems([item, ...recentItems.where((i) => i.key != item.key)].take(20));
  void removeRecentItem(RecentItem item) => _setRecentItems(recentItems.where((i) => i.key != item.key));
  void _setRecentItems(Iterable<RecentItem> items) =>
      _set(() => _prefs.setStringList('recentItems', [for (final i in items) i.encode()]));

  void clearRecentSearches() {
    _set(() => _prefs.remove('recentSearches'));
    _set(() => _prefs.remove('recentItems'));
  }

  // ---- backup ----
  /// Settings that make sense on another device (not folders or caches).
  static const _portable = {
    'artistsTogether', 'artistsApart',
    'accent', 'genreLimit', 'lyricsOtherSources', 'podcastsOtherDirectories', 'findHifiServers', 'lookupGenres', 'lookupArtistPhotos', 'lookupArtistNames', 'lookupCovers', 'uploadCovers', 'smartShuffle', 'smartShuffleEvery', 'preloadSongs', 'musifyCovers', 'songLinkLookup', 'shareArionLinks', 'shareSongLinks', 'discordPresence', 'discordButtons', 'steadyPlayer', 'skipNonMusic', 'skipNonMusicUnrated', 'skipSilence', 'preferFlac', 'preferExplicit', 'preservePitch', 'musicSpeed', 'podcastSpeed', 'playlistUploads', 'archiveUploads', 'wordLyrics', 'playCounts', 'albumDetails', 'moreSimilarArtists', 'rememberArtists', 'combineFollowers', 'musicVideoButton', 'songMenuHidden', 'podcastExtras', 'tagChips', 'autoUpdate', 'language', 'squareCovers', 'albumInPlayer', 'wifiOnlyDownloads', 'wifiOnlyAhead', 'normalizeVolume', 'fadeSeconds', 'eqOn', 'eqGains', 'gapless', 'queueTotals', 'waveformSeekBar', 'waveformPlayerOnly', 'defaultSource', 'disabledSources', 'downloadLiked', 'copyLikedFiles', 'featuredArtists', 'producerCredits', 'autoEmbedCovers', 'lyricsEnabled', 'podcasts', 'lyricsInTags', 'lyricsLrcFiles', 'namesFromTitles', 'checkTitleArtists', 'radioWhenDone', 'lyricsWithDownloads', 'searchLyrics', 'keepPlayingWhenClosed',
    'notInAllSearch', 'pureBlack', 'queueSearchResults', 'searchChips', 'recordHistory', 'resumeSession', 'saavnHost', 'saavnQuality', 'shareName', 'profilePicture', 'skipUnplayable', 'smartPlaylists',
    'arionServer', 'startTab', 'startPage', 'barPagesPhone', 'barPagesDesktop', 'pagesInMenu', 'pageOrder', 'sourceOrder', 'radioCountry', 'theme', 'themeMode',
  };

  Map<String, Object> exportPortable() => {
        for (final k in _portable)
          if (_prefs.get(k) case final Object v) k: v,
      };

  /// Copies settings from a backup file. Each value is checked against what
  /// this setting can hold; anything of the wrong type or out of range is
  /// skipped, so a damaged or hand-edited backup can't stop Arion starting.
  void importPortable(Map<String, dynamic> m) {
    for (final e in m.entries) {
      final check = _checks[e.key];
      if (check == null || !_portable.contains(e.key)) continue;
      // A backup from an older version names the theme by number.
      if (e.key == 'themeMode' && check(e.value) != null) _prefs.remove('theme');
      _store(e.key, check(e.value));
    }
    // A backup can't turn on both kinds of link.
    if (shareArionLinks && shareSongLinks) _prefs.setBool('shareSongLinks', false);
    ArionServer.useFelikode = arionServer == 'felikode';
    notifyListeners();
  }

  void _store(String key, Object? value) {
    switch (value) {
      case final bool b:
        _prefs.setBool(key, b);
      case final int i:
        _prefs.setInt(key, i);
      case final double d:
        _prefs.setDouble(key, d);
      case final String s:
        _prefs.setString(key, s);
      case final List<String> l:
        _prefs.setStringList(key, l);
    }
  }

  // ---- sync ----
  /// Whether paired devices share the settings in [_synced]. One switch for all
  /// of them: flipped on one, it is on the others too.
  bool get syncSettings => _prefs.getBool('syncSettings') ?? true;
  set syncSettings(bool v) => _set(() => _prefs.setBool('syncSettings', v));

  /// The settings that are about you, not the device: not its look, its sound
  /// or what it downloads.
  static const _synced = {
    // Your sources.
    'defaultSource', 'disabledSources', 'sourceOrder', 'notInAllSearch', 'podcasts',
    // What you like to hear.
    'preferFlac', 'preferExplicit', 'skipNonMusic', 'skipNonMusicUnrated', 'smartShuffle', 'smartShuffleEvery', 'preloadSongs',
    // How songs, albums and artists are shown. Not cleanNamesInFiles, which
    // rewrites files.
    'featuredArtists', 'producerCredits', 'namesFromTitles', 'checkTitleArtists', 'genreLimit', 'lookupGenres', 'lookupArtistPhotos', 'lookupArtistNames', 'lookupCovers', 'uploadCovers', 'musifyCovers', 'playCounts', 'albumDetails', 'tagChips', 'combineFollowers', 'rememberArtists', 'moreSimilarArtists',
    // Who you are in a Jam.
    'shareName', 'profilePicture',
  };

  /// What paired devices get: the names you corrected, and these settings.
  Map<String, Object?> get forSync => {
    ...artistNamesForSync,
    for (final MapEntry(key: list, value: songs) in allTurnedDown.entries)
      for (final song in songs) 'smartno:${jsonEncode([list, song])}': true,
    'setting:syncSettings': ?_prefs.getBool('syncSettings'),
    if (syncSettings)
      for (final key in _synced)
        if (_prefs.get(key) case final Object value) 'setting:$key': value,
  };

  /// Takes over what another device changed. One it doesn't mention stays: it
  /// was never set there, isn't shared, or that Arion is an older one.
  void applySync(Map<String, Object?> before, Map<String, Object?> after) {
    syncArtistNames(before, after);
    final no = <String, List<String>>{};
    for (final key in after.keys) {
      if (!key.startsWith('smartno:') || before.containsKey(key)) continue;
      if (jsonDecode(key.substring(8)) case [final String list, final String song]) (no[list] ??= []).add(song);
    }
    turnDownAll(no);
    var changed = false;
    if (after['setting:syncSettings'] case final bool on when on != before['setting:syncSettings'] && on != syncSettings) {
      _prefs.setBool('syncSettings', on);
      changed = true;
    }
    for (final key in syncSettings ? _synced : const <String>{}) {
      final value = after['setting:$key'];
      if (value == null || jsonEncode(value) == jsonEncode(before['setting:$key'])) continue;
      final checked = _checks[key]!(value);
      if (checked == null) continue;
      _store(key, checked);
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// What each portable setting accepts; null means "skip this value".
  /// Settings a backup holds but restoring would skip, for want of a check.
  @visibleForTesting
  static Set<String> get unchecked => _portable.difference(_checks.keys.toSet());

  static final Map<String, Object? Function(Object?)> _checks = {
    for (final k in const [
      'autoUpdate', 'squareCovers', 'albumInPlayer', 'wifiOnlyDownloads', 'wifiOnlyAhead', 'normalizeVolume', 'eqOn', 'gapless', 'queueTotals', 'waveformSeekBar', 'waveformPlayerOnly', 'downloadLiked', 'copyLikedFiles', 'autoEmbedCovers',
      'searchLyrics', 'lyricsEnabled', 'pagesInMenu', 'podcasts', 'pureBlack', 'queueSearchResults', 'recordHistory', 'resumeSession', 'skipUnplayable', 'smartPlaylists', 'lyricsLrcFiles', 'namesFromTitles', 'checkTitleArtists', 'radioWhenDone', 'lyricsWithDownloads', 'keepPlayingWhenClosed',
      'lyricsOtherSources', 'podcastsOtherDirectories', 'findHifiServers', 'lookupGenres', 'lookupArtistPhotos', 'lookupArtistNames', 'lookupCovers', 'uploadCovers', 'smartShuffle', 'songLinkLookup',
      'shareArionLinks', 'shareSongLinks', 'discordPresence', 'discordButtons', 'steadyPlayer', 'skipNonMusic', 'skipNonMusicUnrated', 'skipSilence', 'preferFlac', 'preferExplicit', 'preservePitch', 'playlistUploads', 'archiveUploads',
      'wordLyrics', 'playCounts', 'albumDetails', 'moreSimilarArtists', 'rememberArtists', 'combineFollowers', 'musicVideoButton', 'podcastExtras', 'tagChips',
    ])
      k: (v) => v is bool ? v : null,
    for (final k in const ['musicSpeed', 'podcastSpeed']) k: (v) => v is num && v >= .5 && v <= 2 ? v.toDouble() : null,
    'genreLimit': (v) => v is int && v >= 1 && v <= storedGenres ? v : null,
      'smartShuffleEvery': (v) => v is int && v >= 1 && v <= smartShuffleMost ? v : null,
      'preloadSongs': (v) => v is int && v >= 0 && v <= preloadMost ? v : null,
    'accent': (v) => v is int && v >= 0 && v <= 0xFFFFFFFF ? v : null,
    'fadeSeconds': (v) => v is int && v >= 0 && v <= 12 ? v : null,
    'saavnQuality': (v) => const [96, 160, 320].contains(v) ? v : null,
    'startTab': (v) => v is int && v >= 0 && v <= 3 ? v : null,
    'themeMode': (v) => v is int && v >= 0 && v < ThemeMode.values.length ? v : null,
    'musifyCovers': (v) => const ['release', 'any', 'own'].contains(v) ? v : null,
    'searchChips': (v) => const ['groups', 'sources'].contains(v) ? v : null,
    'lyricsInTags': (v) => const ['off', 'plain', 'timed'].contains(v) ? v : null,
    'producerCredits': (v) => const ['off', 'list', 'move'].contains(v) ? v : null,
    'featuredArtists': (v) => const ['off', 'list', 'move'].contains(v) ? v : null,
    'arionServer': (v) => const ['github', 'felikode'].contains(v) ? v : null,
    'theme': (v) => v is String && ThemeMode.values.asNameMap().containsKey(v) ? v : null,
    'language': (v) => const ['system', 'en', 'de', 'es', 'fr', 'ru'].contains(v) ? v : null,
    'startPage': (v) => v is String && pages.contains(v) ? v : null,
    'radioCountry': (v) => v is String && RegExp(r'^[A-Za-z]{2}$').hasMatch(v) ? v.toUpperCase() : null,
    'defaultSource': (v) => v is String && v.length <= 40 ? v : null,
    'shareName': (v) => v is String && v.length <= 100 ? v.trim() : null,
    'profilePicture': (v) => v == '' || readProfilePicture(v) != null ? v : null,
    // Arion sends searches to this server, so only a web address is taken.
    'saavnHost': (v) => v is String && (v.isEmpty || _isWebAddress(v)) ? v : null,
    'songMenuHidden': (v) => _strings(v, songMenuEntries.contains),
    'eqGains': (v) => _strings(v, (x) => (int.tryParse(x)?.abs() ?? 99) <= 12, length: 5),
    'disabledSources': (v) => _strings(v, (x) => x.length <= 40),
    'sourceOrder': (v) => _strings(v, (x) => x.length <= 40),
    'notInAllSearch': (v) => _strings(v, (x) => x.length <= 40),
    'barPagesPhone': (v) => _strings(v, pages.contains),
    'barPagesDesktop': (v) => _strings(v, pages.contains),
    'pageOrder': (v) => _strings(v, pages.contains),
    'artistsTogether': _artistList,
    'artistsApart': _artistList,
  };

  static List<String>? _artistList(Object? v) =>
      v is List && v.length <= 2000 && v.every((x) => x is String && x.length <= 200) ? v.cast<String>().toList() : null;

  static List<String>? _strings(Object? v, bool Function(String) ok, {int? length}) {
    if (v is! List || v.length > 50 || (length != null && v.length != length)) return null;
    if (!v.every((x) => x is String && ok(x))) return null;
    return v.cast<String>().toList();
  }

  static bool _isWebAddress(String v) {
    final u = Uri.tryParse(v);
    return u != null && (u.scheme == 'https' || u.scheme == 'http') && u.host.isNotEmpty;
  }

  void _set(Future<bool> Function() f) {
    f();
    notifyListeners();
  }

  /// The app's own folder on iOS, set at startup: Dart is given no environment
  /// variables there, so HOME can't be asked.
  static String? iosHome;

  static String defaultMusicDir() {
    if (Platform.isAndroid) return '/storage/emulated/0/Music';
    // Only Documents shows in the Files app.
    if (Platform.isIOS) return p.join(iosHome ?? '.', 'Documents', 'Music');
    final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.';
    return p.join(home, 'Music');
  }
}
