import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class SettingsService extends ChangeNotifier {
  SettingsService(this._prefs);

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

  ThemeMode get themeMode => ThemeMode.values[_prefs.getInt('themeMode') ?? ThemeMode.dark.index];
  set themeMode(ThemeMode v) => _set(() => _prefs.setInt('themeMode', v.index));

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

  /// Base URL of the JioSaavn API (github.com/ODSkyler/jiosaavn-api). Empty = built-in default.
  String get saavnHost => _prefs.getString('saavnHost') ?? '';
  set saavnHost(String v) => _set(() => _prefs.setString('saavnHost', v.trim().replaceFirst(RegExp(r'/+$'), '')));

  /// Optional name shown on playlists you share ("Name shared a playlist").
  /// Only stored here; not an account.
  String get shareName => _prefs.getString('shareName') ?? '';
  set shareName(String v) => _set(() => _prefs.setString('shareName', v.trim()));

  bool get downloadLiked => _prefs.getBool('downloadLiked') ?? false;
  set downloadLiked(bool v) => _set(() => _prefs.setBool('downloadLiked', v));

  bool get autoEmbedCovers => _prefs.getBool('autoEmbedCovers') ?? true;
  set autoEmbedCovers(bool v) => _set(() => _prefs.setBool('autoEmbedCovers', v));

  bool get offlineMode => _prefs.getBool('offlineMode') ?? false;
  set offlineMode(bool v) => _set(() => _prefs.setBool('offlineMode', v));

  bool get autoUpdate => _prefs.getBool('autoUpdate') ?? true;
  set autoUpdate(bool v) => _set(() => _prefs.setBool('autoUpdate', v));

  /// Reopen with the last queue and position (paused), like Spotify.
  bool get resumeSession => _prefs.getBool('resumeSession') ?? true;
  set resumeSession(bool v) => _set(() => _prefs.setBool('resumeSession', v));

  /// Tab shown when Arion opens: 0 Home, 1 Discover, 2 Search, 3 Your Library.
  /// The app's pages, in navigation order.
  static const pages = ['home', 'discover', 'search', 'radio', 'library'];
  static const _phoneBar = ['home', 'discover', 'search', 'library'];

  /// The page Arion opens on. Older versions stored a tab number.
  String get startPage {
    final v = _prefs.getString('startPage');
    if (v != null && pages.contains(v)) return v;
    return const ['home', 'discover', 'search', 'library'][(_prefs.getInt('startTab') ?? 0).clamp(0, 3)];
  }

  set startPage(String v) => _set(() => _prefs.setString('startPage', v));

  /// Pages shown in the bottom bar (phone) or sidebar (desktop); the others
  /// are in the ⋯ menu. Phones leave Radio out by default to keep the bar
  /// uncrowded; the desktop sidebar has room for all.
  List<String> barPages({required bool wide}) {
    final stored = _prefs.getStringList(wide ? 'barPagesDesktop' : 'barPagesPhone');
    final shown = (stored ?? (wide ? pages : _phoneBar)).toSet();
    final list = [for (final p in pageOrder) if (shown.contains(p)) p];
    return list.isEmpty ? const ['home'] : list;
  }

  /// All pages in the order you arranged them (Settings → Appearance).
  /// Pages missing from the saved order (added by an update) go at the end.
  List<String> get pageOrder {
    final saved = [
      for (final p in _prefs.getStringList('pageOrder') ?? const <String>[])
        if (pages.contains(p)) p,
    ];
    final order = saved.toSet().toList();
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

  /// Android: download only over Wi-Fi.
  bool get wifiOnlyDownloads => _prefs.getBool('wifiOnlyDownloads') ?? false;
  set wifiOnlyDownloads(bool v) => _set(() => _prefs.setBool('wifiOnlyDownloads', v));

  /// App language: 'system' or 'en', 'de', 'es', 'fr', 'ru'.
  String get language => _prefs.getString('language') ?? 'system';
  set language(String v) => _set(() => _prefs.setString('language', v));

  /// Evens out loud and quiet songs.
  bool get normalizeVolume => _prefs.getBool('normalizeVolume') ?? false;
  set normalizeVolume(bool v) => _set(() => _prefs.setBool('normalizeVolume', v));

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

  /// Move on to the next song when one can't be played.
  bool get skipUnplayable => _prefs.getBool('skipUnplayable') ?? true;
  set skipUnplayable(bool v) => _set(() => _prefs.setBool('skipUnplayable', v));

  /// Online sources the user switched off (ids), left out of Search and Discover.
  Set<String> get disabledSources => (_prefs.getStringList('disabledSources') ?? const []).toSet();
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

  List<String> get recentSearches => _prefs.getStringList('recentSearches') ?? const [];
  void addRecentSearch(String q) {
    final list = [q, ...recentSearches.where((s) => s.toLowerCase() != q.toLowerCase())].take(12).toList();
    _set(() => _prefs.setStringList('recentSearches', list));
  }

  void clearRecentSearches() => _set(() => _prefs.remove('recentSearches'));

  // ---- backup ----
  /// Settings that make sense on another device (not folders or caches).
  static const _portable = {
    'accent', 'autoUpdate', 'language', 'wifiOnlyDownloads', 'normalizeVolume', 'fadeSeconds', 'eqOn', 'eqGains', 'defaultSource', 'disabledSources', 'downloadLiked', 'autoEmbedCovers', 'lyricsEnabled',
    'notInAllSearch', 'pureBlack', 'resumeSession', 'saavnHost', 'saavnQuality', 'shareName', 'skipUnplayable',
    'startTab', 'startPage', 'barPagesPhone', 'barPagesDesktop', 'pageOrder', 'radioCountry', 'themeMode',
  };

  Map<String, Object> exportPortable() => {
        for (final k in _portable)
          if (_prefs.get(k) case final Object v) k: v,
      };

  void importPortable(Map<String, dynamic> m) {
    for (final e in m.entries) {
      if (!_portable.contains(e.key)) continue;
      final v = e.value;
      switch (v) {
        case bool b:
          _prefs.setBool(e.key, b);
        case int i:
          _prefs.setInt(e.key, i);
        case String s:
          _prefs.setString(e.key, s);
        case List l:
          _prefs.setStringList(e.key, l.map((x) => '$x').toList());
      }
    }
    notifyListeners();
  }

  void _set(Future<bool> Function() f) {
    f();
    notifyListeners();
  }

  static String defaultMusicDir() {
    if (Platform.isAndroid) return '/storage/emulated/0/Music';
    final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.';
    return p.join(home, 'Music');
  }
}
