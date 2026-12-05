import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class SettingsService extends ChangeNotifier {
  SettingsService(this._prefs);

  final SharedPreferences _prefs;

  static const accents = <Color>[
    Color(0xFFF2A0A9), // rose (default)
    Color(0xFF9FA8FF), // periwinkle
    Color(0xFF7DD3C0), // teal
    Color(0xFFFFC56E), // amber
    Color(0xFFB794F6), // violet
    Color(0xFF8BD17C), // green
  ];

  ThemeMode get themeMode => ThemeMode.values[_prefs.getInt('themeMode') ?? ThemeMode.dark.index];
  set themeMode(ThemeMode v) => _set(() => _prefs.setInt('themeMode', v.index));

  Color get accent => Color(_prefs.getInt('accent') ?? accents.first.toARGB32());
  set accent(Color v) => _set(() => _prefs.setInt('accent', v.toARGB32()));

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

  bool get downloadLiked => _prefs.getBool('downloadLiked') ?? true;
  set downloadLiked(bool v) => _set(() => _prefs.setBool('downloadLiked', v));

  bool get autoUpdate => _prefs.getBool('autoUpdate') ?? true;
  set autoUpdate(bool v) => _set(() => _prefs.setBool('autoUpdate', v));

  List<String> get recentSearches => _prefs.getStringList('recentSearches') ?? const [];
  void addRecentSearch(String q) {
    final list = [q, ...recentSearches.where((s) => s.toLowerCase() != q.toLowerCase())].take(12).toList();
    _set(() => _prefs.setStringList('recentSearches', list));
  }

  void clearRecentSearches() => _set(() => _prefs.remove('recentSearches'));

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
