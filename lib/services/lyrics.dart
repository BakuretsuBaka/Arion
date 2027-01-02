import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:yaml/yaml.dart';

import 'snapshot_writer.dart';
import '../core/fold.dart';

import '../core/featured.dart';
import '../core/remix.dart' show Remix;
import '../core/track.dart';
import 'folder_size.dart';

class LyricLine {
  const LyricLine(this.time, this.text, [this.words = const []]);
  final Duration time;
  final String text;

  /// Each word with the time it starts, when known; together they are [text].
  final List<LyricWord> words;

  /// Index of the word being sung at [position] (-1 before the first one).
  int wordAt(Duration position) {
    final t = position + const Duration(milliseconds: 100);
    var found = -1;
    while (found + 1 < words.length && words[found + 1].time <= t) {
      found++;
    }
    return found;
  }
}

class LyricWord {
  const LyricWord(this.time, this.text);
  final Duration time;
  final String text;
}

class Lyrics {
  const Lyrics({this.synced, this.plain, this.instrumental = false});

  /// An episode's transcript, its captions joined to lines worth reading.
  /// Null when it is empty.
  static Lyrics? transcript(List<({Duration? at, String text})> parts) {
    if (parts.isEmpty) return null;
    if (parts.any((part) => part.at == null)) return Lyrics(plain: [for (final part in parts) part.text].join('\n\n'));
    final lines = <LyricLine>[];
    for (final (:at, :text) in parts) {
      final last = lines.lastOrNull;
      final ended = last != null && last.text.length >= 60 && RegExp(r'[.?!…]["”’»)]*$').hasMatch(last.text);
      if (last == null || ended || last.text.length + text.length > 200 || at! - last.time > const Duration(seconds: 20)) {
        lines.add(LyricLine(at!, text));
      } else {
        lines.last = LyricLine(last.time, '${last.text} $text');
      }
    }
    return Lyrics(synced: lines);
  }
  final List<LyricLine>? synced;
  final String? plain;
  final bool instrumental;

  bool get isEmpty => (synced == null || synced!.isEmpty) && (plain == null || plain!.trim().isEmpty) && !instrumental;

  /// Index of the line being sung at [position] (-1 before the first one).
  int lineAt(Duration position) {
    final lines = synced;
    if (lines == null || lines.isEmpty) return -1;
    // Highlight a touch early, like Spotify, so the line lights up as it starts.
    final t = position + const Duration(milliseconds: 250);
    var lo = 0, hi = lines.length - 1, found = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (lines[mid].time <= t) {
        found = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return found;
  }

  /// Parses LRC text ("[01:23.45] line"). Lines may carry several timestamps;
  /// tags like [ar:…] are ignored.
  static List<LyricLine> parseLrc(String lrc) {
    final out = <LyricLine>[];
    final stamp = RegExp(r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');
    // Some files also time each word: "[00:12.00] <00:12.00> word …".
    final wordStamp = RegExp(r'<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>');
    for (final raw in const LineSplitter().convert(lrc)) {
      final stamps = stamp.allMatches(raw).toList();
      if (stamps.isEmpty) continue;
      final text = raw.substring(stamps.last.end).replaceAll(wordStamp, '').replaceAll(RegExp(r'\s+'), ' ').trim();
      for (final m in stamps) {
        final frac = m.group(3) ?? '0';
        final ms = int.parse(frac.padRight(3, '0').substring(0, 3));
        out.add(LyricLine(
          Duration(minutes: int.parse(m.group(1)!), seconds: int.parse(m.group(2)!), milliseconds: ms),
          text,
        ));
      }
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    return out;
  }

  /// Reads LRCLIB's "lyricsfile", which times each word. Empty when it times
  /// none or can't be read.
  static List<LyricLine> parseWords(String file) {
    try {
      if (file.length > 512 * 1024) return const [];
      final doc = loadYaml(file);
      final lines = doc is Map ? doc['lines'] : null;
      if (lines is! List) return const [];
      Duration? at(Object? ms) => ms is num && ms >= 0 ? Duration(milliseconds: ms.round()) : null;
      var timed = false;
      final out = <LyricLine>[];
      for (final line in lines.whereType<Map>()) {
        final start = at(line['start_ms']);
        if (start == null) continue;
        final words = <LyricWord>[
          for (final w in (line['words'] as List? ?? const []).whereType<Map>())
            if (at(w['start_ms']) case final time?)
              if (w['text'] case final Object text) LyricWord(time, '$text'),
        ];
        timed = timed || words.length > 1;
        final text = '${line['text'] ?? words.map((w) => w.text).join()}'.trim();
        // Words that don't spell the line would show something else than it.
        String plain(String s) => s.replaceAll(RegExp(r'\s+'), '');
        out.add(LyricLine(start, text, plain(words.map((w) => w.text).join()) == plain(text) ? words : const []));
      }
      out.sort((a, b) => a.time.compareTo(b.time));
      return timed ? out : const [];
    } catch (_) {
      return const [];
    }
  }
}

/// One of LRCLIB's entries.
class LyricsEntry {
  const LyricsEntry(this.json);
  final Map<String, dynamic> json;

  String get title => '${json['trackName'] ?? ''}';
  String get artist => '${json['artistName'] ?? ''}';
  String get album => '${json['albumName'] ?? ''}';
  Duration? get duration => switch (json['duration']) {
    final num s when s > 0 => Duration(seconds: s.round()),
    _ => null,
  };
  bool get synced => '${json['syncedLyrics'] ?? ''}'.trim().isNotEmpty;

  /// How they begin, without times.
  String get start {
    final plain = '${json['plainLyrics'] ?? ''}'.trim();
    final text = plain.isNotEmpty ? plain : Lyrics.parseLrc('${json['syncedLyrics']}').map((l) => l.text).join('\n');
    return text.split('\n').where((l) => l.trim().isNotEmpty).take(2).join('\n');
  }
}

typedef _LyricsKey = (String, String?);

/// Text as a search compares it: words with one space between and around them.
String searchableWords(String s) => ' ${foldText(s).replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim()} ';

/// The words of lyrics as they are saved or chosen, without their times.
String _wordsOf(Object? lrc, Object? plain) => [
  if (plain is String) plain,
  if (lrc is String) for (final line in Lyrics.parseLrc(lrc)) line.text,
].join('\n');

typedef _WordsWanted = ({Map<String, Object?>? chosen, String? path, List<String> saved});

// Apart from the service, like [_readLocal]: many songs in one isolate.
Future<List<String>> _readWords(List<_WordsWanted> songs) => Isolate.run(() => [for (final song in songs) _words(song)]);

String _words(_WordsWanted song) {
  if (song.chosen case final chosen?) return searchableWords(_wordsOf(chosen['lrc'], chosen['plain']));
  final found = <String>[];
  try {
    if (song.path case final path?) {
      final local = _localLyrics(path);
      if (local != null) found.addAll([?local.plain, for (final line in local.synced ?? const <LyricLine>[]) line.text]);
    }
    for (final name in song.saved) {
      final file = File(name);
      if (!file.existsSync()) continue;
      final j = jsonDecode(file.readAsStringSync()) as Map;
      found.add(_wordsOf(j['lrc'], j['plain']));
      break;
    }
  } catch (_) {
    // A damaged file has no words to find.
  }
  return searchableWords(found.join('\n'));
}

// Apart from the service: an isolate takes along what is in reach of its code.
Future<Lyrics?> _readLocal(String path) => Isolate.run(() => _localLyrics(path));

Lyrics? _localLyrics(String path) {
  final audio = File(path);
  if (!audio.existsSync()) return null;
  final sidecar = File(p.setExtension(path, '.lrc'));
  if (sidecar.path != path) {
    try {
      if (sidecar.existsSync() && sidecar.lengthSync() <= 1024 * 1024) {
        final lines = Lyrics.parseLrc(sidecar.readAsStringSync());
        if (lines.isNotEmpty) return Lyrics(synced: lines);
      }
    } on Exception {
      // A missing or malformed sidecar can still have embedded lyrics.
    }
  }
  try {
    final tags = readAllMetadata(audio, getImage: false);
    final text = switch (tags) {
      Mp3Metadata(:final lyric) => lyric,
      Mp4Metadata(:final lyrics) => lyrics,
      VorbisMetadata(:final lyric) => lyric,
      ApeMetadata(:final lyric) => lyric,
      _ => null,
    };
    if (text == null || text.trim().isEmpty) return null;
    final synced = Lyrics.parseLrc(text);
    return synced.isEmpty ? Lyrics(plain: text) : Lyrics(synced: synced);
  } catch (_) {
    return null;
  }
}

/// Lyrics from LRCLIB (lrclib.net): free, no account, synced lyrics for a
/// large catalogue. Fetched when a song starts and kept on disk, so they also
/// show for downloaded songs offline.
class LyricsService extends ChangeNotifier {
  LyricsService({http.Client? client, Future<Directory> Function()? dir, this.fileFor})
      : _client = client ?? http.Client(),
        _dir = dir ?? getApplicationSupportDirectory;

  final http.Client _client;
  final Future<Directory> Function() _dir;
  final String? Function(Track)? fileFor;

  /// What an episode's feed has as its transcript; null when it has none.
  Future<Lyrics?> Function(Track)? transcriptOf;
  static const _api = 'https://lrclib.net/api';
  // LRCLIB asks apps to say who they are.
  static const _headers = {'User-Agent': 'Arion (https://github.com/BakuretsuBaka/Arion)'};
  static const _retryMissingAfter = Duration(days: 7);

  bool enabled = true;

  /// Asked for the words when LRCLIB has none or can't be reached (plain
  /// text only); null in tests. [otherSources] is its setting.
  Future<String?> Function(String artist, String title, Duration? duration)? otherSource;
  bool otherSources = true;

  /// The setting for word-by-word lyrics: an entry that times each word is
  /// preferred, and what was saved without them is asked once more.
  set wordByWord(bool value) {
    if (_wordByWord == value) return;
    _wordByWord = value;
    _memory.clear();
    _missingSince.clear();
    _failed.clear();
    notifyListeners();
  }

  bool _wordByWord = false;
  final Map<_LyricsKey, Lyrics?> _memory = {};
  final Map<_LyricsKey, DateTime> _missingSince = {};
  final Map<_LyricsKey, Future<Lyrics?>> _inFlight = {};

  bool _offline = false;
  final _offlineMissing = <_LyricsKey>{};

  set offline(bool value) {
    if (_offline == value) return;
    _offline = value;
    if (!value) _offlineMissing.clear();
    _failed.clear();
    notifyListeners();
  }

  bool get offline => _offline;

  /// Songs whose lyrics couldn't be asked for just now. What is on screen
  /// asks again after a while, not at once and forever.
  final _failed = <_LyricsKey>{};
  Timer? _failedTimer;
  static const _askAgainAfter = Duration(seconds: 30);
  bool justFailed(Track t) => _failed.contains(_key(t));

  void _rememberFailure(_LyricsKey key) {
    _failed.add(key);
    _failedTimer ??= Timer(_askAgainAfter, () {
      _failedTimer = null;
      _failed.clear();
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _failedTimer?.cancel();
    _disposed = true;
    super.dispose();
  }

  bool _disposed = false;

  _LyricsKey _key(Track t) =>
      (t.id, fileFor == null ? t.openedFile ?? t.path ?? (t.isLocal ? t.uri : null) : fileFor!(t));

  /// The setting to find songs by their lyrics.
  set searchLyrics(bool value) {
    if (_searchLyrics == value) return;
    _searchLyrics = value;
    _forgetSearchWords();
  }

  bool _searchLyrics = false;

  /// The words of the songs a search has asked about.
  final Map<_LyricsKey, String> _searchWords = {};
  final Map<_LyricsKey, Track> _unread = {};
  bool _reading = false;
  int _searchGeneration = 0;

  /// Moves on when a search may find more, or less, than before.
  int searchRevision = 0;

  /// Whether [phrase], from [searchableWords], is sung in [t], going by the
  /// lyrics already on this device: nothing is asked online. A song not read
  /// yet is read soon, and [searchRevision] then moves on. [asked] for the
  /// lyrics themselves, the setting and the length don't matter.
  bool sings(Track t, String phrase, {bool asked = false}) {
    // A letter or two are in nearly every song.
    if (!enabled || t.isRadio || t.isPodcast || !asked && (!_searchLyrics || phrase.trim().length < 3)) return false;
    final key = _key(t);
    // The start of a word, so the search also works while typing.
    final start = phrase.trimRight();
    if (_searchWords[key] case final words?) return words.contains(start);
    _unread[key] = t;
    if (!_reading) {
      _reading = true;
      // Once the search has asked about all its songs.
      scheduleMicrotask(_readUnread);
    }
    return false;
  }

  Future<void> _readUnread() async {
    try {
      await _readChoices();
      final folder = await _folder();
      while (_unread.isNotEmpty && !_disposed) {
        final generation = _searchGeneration;
        final batch = _unread.entries.take(200).toList();
        final words = await _readWords([
          for (final MapEntry(:key, value: t) in batch)
            (
              chosen: (_choiceOf(t)?['lyrics'] as Map?)?.cast<String, Object?>(),
              path: key.$2,
              saved: [p.join(folder.path, _fileName(t.id)), p.join(folder.path, _legacyFileName(t.id))],
            ),
        ]);
        // Changed while they were read: read again.
        if (generation != _searchGeneration) continue;
        for (final (i, MapEntry(:key)) in batch.indexed) {
          _searchWords[key] = words[i];
          _unread.remove(key);
        }
        searchRevision++;
        if (!_disposed) notifyListeners();
      }
    } catch (e) {
      debugPrint('Could not search the lyrics: ${e.runtimeType}');
      _unread.clear();
    } finally {
      _reading = false;
    }
  }

  void _forgetSearchWords() {
    _searchGeneration++;
    _searchWords.clear();
    searchRevision++;
    if (!_disposed) notifyListeners();
  }

  /// Already-known lyrics for [t] (null = unknown or none).
  Lyrics? cached(Track t) => shifted(t, _memory[_key(t)]);

  /// What you chose for a song: other lyrics than the ones found, and how much
  /// later than they say they are sung. Not part of the cache, which can be
  /// cleared.
  Map<String, Map<String, dynamic>>? _choices;
  Future<void>? _readingChoices;
  final _writer = SnapshotWriter();
  Future<File> _choicesFile() async => File(p.join((await _dir()).path, 'lyrics-choices.json'));

  Future<void> _readChoices() => _readingChoices ??= () async {
    final choices = <String, Map<String, dynamic>>{};
    File? file;
    try {
      file = await _choicesFile();
      if (await file.exists()) {
        for (final MapEntry(:key, :value) in (await readJsonMap(file)).entries) {
          if (value is Map) choices[key] = value.cast();
        }
      }
    } catch (e) {
      debugPrint('Could not read the chosen lyrics: ${e.runtimeType}');
      if (file != null) await setAsideDamaged(file);
    }
    _choices = choices;
    _fromBackup = choices.keys.any((id) => id.startsWith('local#'));
  }();

  Future<void> _setChoice(Track t, String what, Object? value, {bool resetShift = false}) async {
    await _readChoices();
    final had = _choiceOf(t);
    final choice = {...?had, what: value}..removeWhere((_, v) => v == null);
    if (resetShift) choice.remove('shift');
    if (t.isLocal) _choices!.remove(Remix.fingerprint(t.id));
    // Taken back, it stays as an empty one: your other devices take it back too.
    if (had != null || choice.isNotEmpty) _choices![t.id] = choice;
    await _choicesChanged();
  }

  Map<String, dynamic>? _choiceOf(Track t) {
    final choices = _choices;
    if (choices == null || choices.isEmpty) return null;
    return choices[t.id] ?? (t.isLocal && _fromBackup ? choices[Remix.fingerprint(t.id)] : null);
  }

  /// Whether choices for files came out of a backup, which names no path.
  bool _fromBackup = false;

  /// Moves on with every choice made, here or on another device.
  int choicesRevision = 0;

  Future<void> _choicesChanged() async {
    choicesRevision++;
    _forgetSearchWords();
    _fromBackup = _choices!.keys.any((id) => id.startsWith('local#'));
    _shifted = null;
    if (!_disposed) notifyListeners();
    await _writer.saveLatestJson(await _choicesFile(), {..._choices!});
  }

  Future<void> loadChoices() => _readChoices();

  /// The choices by song, as [out] names it elsewhere (null: not known there).
  /// Call [loadChoices] first.
  Map<String, Map<String, dynamic>> choices(String? Function(String id) out) => {
    for (final MapEntry(:key, :value) in (_choices ?? const <String, Map<String, dynamic>>{}).entries)
      if (!key.startsWith(Track.jamHostPrefix)) ?out(key): value,
  };

  /// What a backup holds: your files go by a fingerprint, not their place.
  Future<Map<String, dynamic>> backupChoices() async {
    await _readChoices();
    return choices((id) => id.startsWith('local:') ? Remix.fingerprint(id) : id)..removeWhere((_, choice) => choice.isEmpty);
  }

  /// Takes over choices made elsewhere. [fill]: only for songs without one.
  Future<void> takeChoices(Map<dynamic, dynamic> from, {bool fill = false}) async {
    await _readChoices();
    final changed = <String>{};
    for (final MapEntry(key: id, value: raw) in from.entries) {
      if (id is! String || raw is! Map || fill && (_choices![id]?.isNotEmpty ?? false)) continue;
      final lyrics = raw['lyrics'], shift = raw['shift'];
      String? text(String key) => switch (lyrics) {
        {'lrc': final String s} when key == 'lrc' && s.length < 500000 => s,
        {'plain': final String s} when key == 'plain' && s.length < 500000 => s,
        {'words': final String s} when key == 'words' && s.length < 2000000 => s,
        _ => null,
      };
      final words = <String, dynamic>{
        'lrc': ?text('lrc'), 'plain': ?text('plain'), 'words': ?text('words'),
        if (lyrics is Map && lyrics['instrumental'] == true) 'instrumental': true,
      };
      final choice = <String, dynamic>{
        if (words.isNotEmpty) 'lyrics': words,
        if (shift is int && shift != 0) 'shift': shift.clamp(-maxShift.inMilliseconds, maxShift.inMilliseconds),
      };
      if (jsonEncode(_choices![id]) == jsonEncode(choice)) continue;
      _choices![id] = choice;
      changed.add(id);
    }
    if (changed.isEmpty) return;
    bool of(_LyricsKey key) => changed.contains(key.$1) || key.$1.startsWith('local:') && changed.contains(Remix.fingerprint(key.$1));
    _memory.removeWhere((key, _) => of(key));
    // Nor does an earlier "none" hide what was just brought.
    _missingSince.removeWhere((key, _) => of(key));
    _offlineMissing.removeWhere(of);
    _failed.removeWhere(of);
    await _choicesChanged();
  }

  /// The file [id] is another one now, such as its copy in Arion's folder.
  /// With [alias], [id] only stood for [next], such as an online song for a
  /// file that has come: its choice, also a taken back one, moves over.
  Future<void> moveChoice(String id, String next, {bool alias = false}) async {
    await _readChoices();
    final choice = _choices![id];
    if (choice == null || !alias && (choice.isEmpty || _choices!.containsKey(next))) return;
    _choices![next] = choice;
    if (alias) _choices!.remove(id);
    _memory.removeWhere((key, _) => key.$1 == next);
    await _choicesChanged();
  }

  /// How much later than their times [t]'s lyrics are shown.
  Duration shiftOf(Track t) => switch (_choiceOf(t)?['shift']) {
    final int ms => Duration(milliseconds: ms),
    _ => Duration.zero,
  };

  static const maxShift = Duration(seconds: 60);

  Future<void> setShift(Track t, Duration by) {
    final ms = by.inMilliseconds.clamp(-maxShift.inMilliseconds, maxShift.inMilliseconds);
    return _setChoice(t, 'shift', ms == 0 ? null : ms);
  }

  (Lyrics, Duration, Lyrics)? _shifted;

  /// [lyrics] of [t] at the times you set. The same object each time: what
  /// shows them looks for a change.
  Lyrics? shifted(Track t, Lyrics? lyrics) {
    final by = shiftOf(t), lines = lyrics?.synced;
    if (lyrics == null || lines == null || by == Duration.zero) return lyrics;
    if (_shifted case (final of, final was, final done) when identical(of, lyrics) && was == by) return done;
    Duration at(Duration time) => time + by < Duration.zero ? Duration.zero : time + by;
    final done = Lyrics(
      plain: lyrics.plain,
      instrumental: lyrics.instrumental,
      synced: [
        for (final l in lines) LyricLine(at(l.time), l.text, [for (final w in l.words) LyricWord(at(w.time), w.text)]),
      ],
    );
    _shifted = (lyrics, by, done);
    return done;
  }

  bool isChosen(Track t) => _choiceOf(t)?['lyrics'] != null;

  /// Shows [found], an entry of [search], for [t] from now on.
  Future<void> choose(Track t, LyricsEntry found) async {
    _failed.remove(_key(t));
    _offlineMissing.remove(_key(t));
    _keep(_key(t), _fromJson(found.json));
    await _setChoice(t, 'lyrics', {
      'lrc': found.json['syncedLyrics'],
      'plain': found.json['plainLyrics'],
      if (found.json['hasWordSync'] == true) 'words': found.json['lyricsfile'],
      if (found.json['instrumental'] == true) 'instrumental': true,
    });
  }

  /// The editor works in the recording's own time, not the user's display shift.
  /// Also return the stored word-timing file even if its display setting is off.
  Future<({Lyrics? lyrics, String? words})> forEditing(Track t) async {
    await _readChoices();
    final loaded = await get(t);
    final chosen = _choiceOf(t)?['lyrics'];
    if (chosen is Map) {
      final j = chosen.cast<String, dynamic>();
      return (lyrics: _fromJson(j), words: j['words'] is String ? j['words'] as String : null);
    }
    String? words;
    try {
      final folder = await _folder();
      final file = File(p.join(folder.path, _fileName(t.id)));
      if (await file.exists()) {
        final j = jsonDecode(await file.readAsString()) as Map;
        // A file's own lyrics can take priority over a different cached entry.
        if (loaded?.synced != null && j['words'] is String) {
          final current = loaded!.synced!;
          bool same(List<LyricLine> lines) => lines.length == current.length &&
              List.generate(lines.length, (i) => lines[i].time == current[i].time &&
                lines[i].text == current[i].text).every((v) => v);
          if ((j['lrc'] is String && same(Lyrics.parseLrc(j['lrc'] as String))) ||
              (current.any((l) => l.words.isNotEmpty) && same(Lyrics.parseWords(j['words'] as String)))) {
            words = j['words'] as String;
          }
        }
      }
    } catch (_) {
      // The visible lyrics are still editable.
    }
    return (lyrics: loaded, words: words);
  }

  /// A deliberate local override, in the same store as manually chosen lyrics.
  /// Timing edits are absolute, so a previous global shift must not be added again.
  Future<void> saveCustom(Track t, {required String plain, String? lrc, String? words,
      bool instrumental = false, bool resetShift = false}) async {
    if (t.isRadio || t.isPodcast || t.remix != null) throw ArgumentError('Not a song recording');
    if (plain.length >= 500000 || (lrc?.length ?? 0) >= 500000 || (words?.length ?? 0) >= 2000000) {
      throw ArgumentError('Lyrics are too long');
    }
    if (!instrumental && plain.trim().isEmpty && (lrc == null || Lyrics.parseLrc(lrc).isEmpty)) {
      throw ArgumentError('No lyrics');
    }
    await _readChoices();
    final record = <String, dynamic>{
      if (instrumental) 'instrumental': true else ...{
        if (plain.trim().isNotEmpty) 'plain': plain,
        if (lrc != null && lrc.isNotEmpty) 'lrc': lrc,
        if (words != null && words.isNotEmpty) 'words': words,
      },
    };
    bool of(_LyricsKey key) => key.$1 == t.id;
    _memory.removeWhere((key, _) => of(key));
    _missingSince.removeWhere((key, _) => of(key));
    _offlineMissing.removeWhere(of);
    _failed.removeWhere(of);
    _keep(_key(t), _fromJson(record));
    await _setChoice(t, 'lyrics', record, resetShift: resetShift);
  }

  /// Back to what Arion finds by itself.
  Future<void> unchoose(Track t) async {
    await _setChoice(t, 'lyrics', null);
    bool of(_LyricsKey key) => key.$1 == t.id;
    _memory.removeWhere((key, _) => of(key));
    _missingSince.removeWhere((key, _) => of(key));
    _offlineMissing.removeWhere(of);
    _failed.removeWhere(of);
    notifyListeners();
  }

  /// The entries LRCLIB has for a title and an artist, to choose from.
  Future<List<LyricsEntry>> search(String title, String artist) async {
    final r = await _client
        .get(Uri.parse('$_api/search').replace(queryParameters: artist.trim().isEmpty
            ? {'q': title.trim()}
            : {'track_name': title.trim(), 'artist_name': artist.trim()}), headers: _headers)
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw HttpException('LRCLIB returned HTTP ${r.statusCode}');
    return [
      for (final h in jsonDecode(utf8.decode(r.bodyBytes)) as List)
        if (h is Map && _hasWords(h.cast())) LyricsEntry(h.cast()),
    ];
  }

  /// Remembers [lyrics] for [id]; only the most recent songs stay in memory
  /// (the rest are on disk).
  Lyrics? _keep(_LyricsKey id, Lyrics? lyrics) {
    _memory.remove(id);
    _memory[id] = lyrics;
    if (lyrics != null && _searchWords.containsKey(id)) {
      final words = searchableWords([?lyrics.plain, for (final line in lyrics.synced ?? const <LyricLine>[]) line.text].join('\n'));
      if (words != _searchWords[id]) {
        _searchWords[id] = words;
        searchRevision++;
      }
    }
    if (lyrics == null) {
      _missingSince[id] = DateTime.now();
    } else {
      _missingSince.remove(id);
    }
    if (_memory.length > 200) _missingSince.remove(_memory.keys.first);
    if (_memory.length > 200) _memory.remove(_memory.keys.first);
    return lyrics;
  }
  bool isLoading(Track t) => _inFlight.containsKey(_key(t));
  bool knownMissing(Track t) {
    final key = _key(t);
    return (_memory.containsKey(key) && _memory[key] == null) || _offlineMissing.contains(key);
  }

  Future<Directory> _folder() async {
    final d = Directory(p.join((await _dir()).path, 'lyrics'));
    await d.create(recursive: true);
    return d;
  }

  static String _fileName(String id) => '${sha256.convert(utf8.encode(id))}.json';
  static String _legacyFileName(String id) => '${id.hashCode.toUnsigned(32).toRadixString(16)}-${id.length}.json';

  /// Asks again for a song that had no lyrics. Lyrics already found are
  /// kept, so reloading offline can't lose them.
  Future<void> retry(Track t) async {
    final key = _key(t);
    if (_memory[key] != null) return;
    _memory.remove(key);
    _offlineMissing.remove(key);
    _failed.remove(key);
    final folder = await _folder();
    for (final name in [_fileName(t.id), _legacyFileName(t.id)]) {
      final file = File(p.join(folder.path, name));
      try {
        // Only a remembered "none": saved lyrics may just not be loaded yet.
        if (await file.exists() && (jsonDecode(await file.readAsString()) as Map)['none'] == true) await file.delete();
      } catch (e) {
        debugPrint('Could not read saved lyrics: $e');
      }
    }
    notifyListeners();
  }

  /// Fetches the lyrics of a downloaded song to keep, unless an answer is
  /// already saved.
  Future<void> save(Track t) async {
    if (!enabled || offline || t.isRadio || t.isPodcast) return;
    try {
      final folder = await _folder();
      if (await File(p.join(folder.path, _fileName(t.id))).exists()) return;
      await get(t);
    } catch (e) {
      debugPrint('Could not save lyrics: $e');
    }
  }

  Future<Lyrics?> get(Track t) {
    if (!enabled) return Future.value(null);
    final key = _key(t);
    if (_offlineMissing.contains(key)) return Future.value(null);
    // A "none" is asked again after a week, also in an app that stays open.
    final since = _missingSince[key];
    if (since != null && DateTime.now().difference(since) >= _retryMissingAfter) {
      _memory.remove(key);
      _missingSince.remove(key);
    }
    if (_memory.containsKey(key)) return Future.value(_memory[key]);
    final revision = choicesRevision;
    return _inFlight[key] ??= _load(t, key).whenComplete(() {
      _inFlight.remove(key);
      if (_disposed) return;
      if (choicesRevision != revision && _choiceOf(t)?['lyrics'] != null) {
        // Chosen while it was looked for: what came back isn't it.
        _memory.remove(key);
        _offlineMissing.remove(key);
      } else if (!_memory.containsKey(key) && !_offlineMissing.contains(key)) {
        _rememberFailure(key);
      }
      notifyListeners();
    });
  }

  Future<Lyrics?> _load(Track t, _LyricsKey key) async {
    final (found, untimed) = await _find(t, key);
    if (!t.isPodcast && _choiceOf(t)?['lyrics'] is Map) {
      final chosen = (_choiceOf(t)!['lyrics'] as Map).cast<String, dynamic>();
      _offlineMissing.remove(key);
      return _keep(key, _fromJson(chosen));
    }
    if (untimed != null && found?.synced == null) return _keep(key, untimed);
    return found;
  }

  /// What was found, and the file's plain lyrics if it was looked past.
  Future<(Lyrics?, Lyrics?)> _find(Track t, _LyricsKey key) async {
    if (t.isPodcast) {
      // No song's words, but the show's own.
      final find = transcriptOf;
      if (find == null) return (_keep(key, null), null);
      if (offline) {
        _offlineMissing.add(key);
        return (null, null);
      }
      try {
        return (_keep(key, await find(t)), null);
      } catch (e) {
        debugPrint('Could not read the transcript: ${e.runtimeType}');
        return (null, null);
      }
    }
    await _readChoices();
    if (_choiceOf(t)?['lyrics'] case final Map<dynamic, dynamic> chosen) return (_keep(key, _fromJson(chosen.cast())), null);
    final path = key.$2;
    Lyrics? untimed;
    if (path != null) {
      final local = await _readLocal(path);
      // A download may carry plain words Arion wrote itself: timed ones,
      // when there are any, still come first.
      if (local != null) {
        if (local.synced != null || t.isLocal) return (_keep(key, local), null);
        untimed = local;
      }
    }
    final folder = await _folder();
    // After the first await: get() is often called while a screen is being built.
    notifyListeners();
    final file = File(p.join(folder.path, _fileName(t.id)));
    // What is saved, while it is asked once more for word-by-word timing.
    Map<String, dynamic>? old;
    // An "instrumental" saved before other entries were looked at: asked once
    // more, and kept if that can't be done.
    Lyrics? unchecked;
    // Its item's own lyrics, once they were asked for, and whether they were.
    Map<String, dynamic>? own;
    var besideChecked = false;
    Future<void> lookBeside() async {
      if (besideChecked || own != null) return;
      try {
        own = await _fetchBeside(t);
        besideChecked = true;
      } catch (_) {
        // Asked again the next time; until then looked up like any song.
      }
    }

    // Disk first.
    try {
      final saved = await file.exists() ? file : File(p.join(folder.path, _legacyFileName(t.id)));
      if (await saved.exists()) {
        final contents = await saved.readAsString();
        final j = jsonDecode(contents) as Map<String, dynamic>;
        if (saved.path != file.path) {
          await file.writeAsString(contents);
          await saved.delete();
        }
        final none = j['none'] == true;
        // Saved before an item's own lyrics were looked for: once more.
        besideChecked = j['besideChecked'] == true;
        if (!besideChecked && !offline && _beside(t) != null) {
          await lookBeside();
          if (besideChecked && own == null) await file.writeAsString(jsonEncode(j..['besideChecked'] = true));
        }
        final at = DateTime.tryParse('${j['at']}') ?? DateTime(2000);
        if (own != null) {
          // Those are for this very file.
        } else if (!none) {
          // Saved before words were asked for: once more, keeping it if that fails.
          final wordsMissing = _wordByWord && j['wordsChecked'] != true && j['lrc'] != null;
          if (!wordsMissing && (j['instrumental'] != true || j['checked'] == true)) return (_keep(key, _fromJson(j)), untimed);
          unchecked = _fromJson(j);
          if (wordsMissing) old = j;
        } else if (DateTime.now().difference(at) < _retryMissingAfter) {
          return (_keep(key, null), untimed);
        } else {
          // Looked for anew, there too.
          besideChecked = false;
        }
      }
    } catch (e) {
      debugPrint('Could not read saved lyrics: $e');
    }

    if (offline) {
      if (unchecked != null) return (_keep(key, unchecked), untimed);
      if (untimed == null) _offlineMissing.add(key);
      return (null, untimed);
    }
    try {
      // The song's own page first, before looking elsewhere.
      await lookBeside();
      final hit = own ?? await _fetch(t);
      final lyrics = hit == null ? null : _fromJson(hit);
      final result = (lyrics == null || lyrics.isEmpty) ? null : lyrics;
      // Asking for something better never costs what is saved: timed lines
      // aren't given up for none, or for plain text.
      if (old != null && unchecked?.synced != null && result?.synced == null) {
        _keep(key, unchecked);
        await file.writeAsString(jsonEncode({...old, 'checked': true, 'wordsChecked': true}));
        return (unchecked, untimed);
      }
      _keep(key, result);
      await file.writeAsString(jsonEncode(result == null
          ? {'none': true, 'at': DateTime.now().toIso8601String(), if (besideChecked) 'besideChecked': true}
          : {
              'lrc': hit!['syncedLyrics'], 'plain': hit['plainLyrics'], 'instrumental': hit['instrumental'] == true, 'checked': true,
              if (besideChecked) 'besideChecked': true,
              if (_wordByWord) 'wordsChecked': true,
              if (_wordByWord && hit['hasWordSync'] == true) 'words': hit['lyricsfile'],
            }));
      return (result, untimed);
    } catch (_) {
      // Offline or LRCLIB down: try again next time, don't remember "none".
      return (unchecked, untimed);
    }
  }

  Lyrics _fromJson(Map<String, dynamic> j) {
    final lrc = (j['lrc'] ?? j['syncedLyrics']) as String?;
    var synced = lrc == null || lrc.trim().isEmpty ? null : Lyrics.parseLrc(lrc);
    final file = j['words'] ?? (j['hasWordSync'] == true ? j['lyricsfile'] : null);
    if (_wordByWord && file is String) {
      final words = Lyrics.parseWords(file);
      // A half-timed file would drop lines that the line-by-line one has.
      int sung(List<LyricLine> lines) => lines.where((l) => l.text.trim().isNotEmpty).length;
      if (words.isNotEmpty && sung(words) * 10 >= sung(synced ?? const []) * 9) synced = words;
    }
    return Lyrics(
      synced: synced == null || synced.isEmpty ? null : synced,
      plain: (j['plain'] ?? j['plainLyrics']) as String?,
      instrumental: j['instrumental'] == true,
    );
  }

  /// Title without "(feat. …)", "- 2011 Remaster" and similar, for matching.
  static String cleanTitle(String s) => bareTitle(s)
      .replaceAll(RegExp(r'\s*[\(\[](feat(uring)?|ft|with|prod(uced)?)\b\.?[^\)\]]*[\)\]]', caseSensitive: false), '')
      .replaceAll(RegExp(r'\s+-\s+.*(remaster|mix|\b(version|edit(ed)?|live|mono|stereo)\b).*$', caseSensitive: false), '')
      .replaceAll(RegExp(r'\s*[\(\[][^\)\]]*(remaster|\b(version|edit(ed)?|live|mono|stereo)\b)[^\)\]]*[\)\]]', caseSensitive: false), '')
      .trim();

  /// The artist to look for: the first one credited, but "Simon & Garfunkel" or
  /// "Earth, Wind & Fire" are one.
  static String _firstArtist(String s) => Track.primaryArtist(s);

  /// The address of a file in an archive.org item, in parts; null elsewhere.
  static List<String>? _beside(Track t) {
    final url = Uri.tryParse(t.uri ?? '');
    if (url == null || url.scheme != 'https' || url.host != 'archive.org') return null;
    final path = url.pathSegments;
    return path.length < 3 || path.first != 'download' ? null : path;
  }

  /// The lyrics file an archive.org item has beside [t]'s audio file, as
  /// Arion's own uploads do. Null when there is none, or [t] is elsewhere;
  /// throws when that can't be told now.
  Future<Map<String, dynamic>?> _fetchBeside(Track t) async {
    final path = _beside(t);
    if (path == null) return null;
    Object? failure;
    for (final (extension, key) in const [('.lrc', 'syncedLyrics'), ('.txt', 'plainLyrics')]) {
      final beside = Uri(scheme: 'https', host: 'archive.org', pathSegments: [
        ...path.take(path.length - 1),
        p.url.setExtension(path.last, extension),
      ]);
      try {
        final r = await _client.get(beside, headers: _headers).timeout(const Duration(seconds: 10));
        if (r.statusCode >= 500 || r.statusCode == 429) failure = http.ClientException('${r.statusCode}', beside);
        if (r.statusCode != 200 || r.bodyBytes.length > 1024 * 1024) continue;
        final text = utf8.decode(r.bodyBytes, allowMalformed: true);
        if (extension == '.lrc' ? Lyrics.parseLrc(text).isNotEmpty : text.trim().isNotEmpty) return {key: text};
      } catch (e) {
        failure = e;
      }
    }
    if (failure != null) throw failure;
    return null;
  }

  Future<Map<String, dynamic>?> _fetch(Track t) async {
    Object? failure;
    Map<String, dynamic>? hit;
    try {
      hit = await _fetchFromLrclib(t);
    } catch (error) {
      failure = error;
    }
    if (hit != null || !otherSources || otherSource == null) {
      if (failure != null) throw failure;
      return hit;
    }
    final title = cleanTitle(t.rawTitle);
    final artist = _firstArtist(t.rawArtist);
    if (title.isNotEmpty && artist.isNotEmpty && artist != 'Unknown artist') {
      try {
        final text = await otherSource!(artist, title, t.duration).timeout(const Duration(seconds: 20));
        if (text != null && text.trim().isNotEmpty) return {'plainLyrics': text};
      } catch (_) {
        // Nothing from there either.
      }
    }
    if (failure != null) throw failure;
    return null;
  }

  Future<Map<String, dynamic>?> _fetchFromLrclib(Track t) async {
    final title = cleanTitle(t.rawTitle);
    final artist = _firstArtist(t.rawArtist);
    if (title.isEmpty || artist.isEmpty || artist == 'Unknown artist') return null;
    final secs = t.duration?.inSeconds;

    // 1. Exact lookup (needs the length within ~2 s of LRCLIB's entry).
    Map<String, dynamic>? wordless;
    if (secs != null && secs > 0) {
      final r = await _client
          .get(Uri.parse('$_api/get').replace(queryParameters: {
            'track_name': title,
            'artist_name': artist,
            if (t.album.isNotEmpty && t.album != 'Unknown album') 'album_name': t.album,
            'duration': '$secs',
          }), headers: _headers)
          .timeout(const Duration(seconds: 10));
      if (r.statusCode == 200) {
        final exact = jsonDecode(r.body) as Map<String, dynamic>;
        if (_hasWords(exact)) return await _withWords(exact, title, artist, secs);
        // Some uploads wrongly say "instrumental": see what else there is.
        wordless = exact;
      } else if (r.statusCode != 404) {
        throw HttpException('LRCLIB returned HTTP ${r.statusCode}');
      }
    }

    // 2. Search, preferring synced lyrics of about the same length.
    final r = await _client
        .get(Uri.parse('$_api/search').replace(queryParameters: {'track_name': title, 'artist_name': artist}),
            headers: _headers)
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) throw HttpException('LRCLIB returned HTTP ${r.statusCode}');
    final hits = (jsonDecode(r.body) as List).cast<Map<String, dynamic>>();
    if (wordless == null) {
      final best = pickBest(hits, title: title, seconds: secs);
      return best == null || !_wordByWord ? best : _timedWords(hits, title, secs ?? (best['duration'] as num?)?.round()) ?? best;
    }
    // Only entries of this very song: same name, about the same length. One
    // alone doesn't outweigh "instrumental".
    final same = [
      for (final h in hits)
        if (_hasWords(h) && _norm(cleanTitle('${h['trackName'] ?? ''}')) == _norm(title) && ((h['duration'] as num? ?? -99) - secs!).abs() <= 3) h,
    ];
    return same.length >= (wordless['instrumental'] == true ? 2 : 1) ? pickBest(same, title: title, seconds: secs) : wordless;
  }

  /// [found], or another entry of the very same song that times each word.
  Future<Map<String, dynamic>> _withWords(Map<String, dynamic> found, String title, String artist, int seconds) async {
    if (!_wordByWord || found['hasWordSync'] == true) return found;
    try {
      final r = await _client
          .get(Uri.parse('$_api/search').replace(queryParameters: {'track_name': title, 'artist_name': artist}), headers: _headers)
          .timeout(const Duration(seconds: 10));
      if (r.statusCode != 200) return found;
      return _timedWords((jsonDecode(r.body) as List).cast<Map<String, dynamic>>(), title, seconds) ?? found;
    } catch (_) {
      return found;
    }
  }

  /// A word-timed entry with the same name and length: another cut's times
  /// would be wrong.
  static Map<String, dynamic>? _timedWords(List<Map<String, dynamic>> hits, String title, int? seconds) => seconds == null
      ? null
      : hits.where((h) => h['hasWordSync'] == true && _norm(cleanTitle('${h['trackName'] ?? ''}')) == _norm(title) && ((h['duration'] as num? ?? -99) - seconds).abs() <= 2).firstOrNull;

  static bool _hasWords(Map<String, dynamic> h) =>
      '${h['syncedLyrics'] ?? ''}'.trim().isNotEmpty || '${h['plainLyrics'] ?? ''}'.trim().isNotEmpty;

  static String _norm(String s) => foldText(s).replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

  /// Whether an entry named [found] can be the song [wanted]. Another song by
  /// the same artist is often as long; a title in another script may well be
  /// this one's.
  static bool _mayBe(String wanted, String found) {
    if (found.isEmpty || wanted == found) return true;
    final latin = RegExp('[a-z]');
    if (latin.hasMatch(wanted) != latin.hasMatch(found)) return true;
    final (short, long) = wanted.length < found.length ? (wanted, found) : (found, wanted);
    return short.length >= 3 && long.contains(short);
  }

  @visibleForTesting
  static Map<String, dynamic>? pickBest(List<Map<String, dynamic>> hits, {required String title, int? seconds}) {
    final want = _norm(title);
    int score(Map<String, dynamic> h) {
      var s = 0;
      if (_norm(cleanTitle('${h['trackName'] ?? ''}')) == want) s += 4;
      if ((h['syncedLyrics'] as String?)?.isNotEmpty ?? false) s += 2;
      if (_hasWords(h)) s += 1;
      final d = (h['duration'] as num?)?.toDouble();
      if (seconds != null && d != null) {
        final off = (d - seconds).abs();
        if (off <= 3) {
          s += 3;
        } else if (off > 15) {
          s -= 5; // different version of the song: its timings would be wrong
        }
      }
      return s;
    }

    Map<String, dynamic>? best;
    var bestScore = 3; // needs at least a title match or a close length + lyrics
    for (final h in hits) {
      if (!_mayBe(want, _norm(cleanTitle('${h['trackName'] ?? ''}')))) continue;
      final sc = score(h);
      if (sc > bestScore) {
        best = h;
        bestScore = sc;
      }
    }
    return best;
  }

  /// Removes cached lyrics; returns the bytes freed.
  Future<int> clearCache() async {
    _memory.clear();
    _offlineMissing.clear();
    final freed = await clearFolder(await _folder());
    _forgetSearchWords();
    notifyListeners();
    return freed;
  }

  Future<int> cacheSize() async {
    return folderSize(await _folder());
  }
}
