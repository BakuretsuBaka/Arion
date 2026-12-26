import 'dart:math';

import 'package:flutter/foundation.dart';

import '../core/track.dart';
import '../sources/khinsider.dart';
import '../sources/source.dart';
import '../sources/zophar.dart';

/// A song radio for game soundtracks. Their songs go by names like "LOZ04" and
/// a studio, which no music service can match, so the radio comes from the
/// same site: the game's own soundtrack, and others of its series. The seed
/// comes first. When KHInsider's mirror doesn't answer, Zophar's games of the
/// series stand in. Null when [seed] isn't such a song or nothing was found.
Future<List<Track>?> gameRadio(Track seed, List<OnlineSource> sources,
    {Duration wait = const Duration(seconds: 20),
    Duration seriesWait = const Duration(seconds: 10),
    Duration headStart = const Duration(seconds: 4),
    Random? random}) async {
  final OnlineSource? source = switch (seed.origin) {
    TrackOrigin.zophar => sources.whereType<ZopharSource>().firstOrNull,
    TrackOrigin.khinsider => sources.whereType<KhinsiderSource>().firstOrNull,
    _ => null,
  };
  final page = seed.pageUrl;
  // KHInsider songs have a page of their own, under their game's.
  final game = seed.albumId ??
      (page == null || seed.origin != TrackOrigin.khinsider ? page : page.substring(0, max(0, page.lastIndexOf('/'))));
  if (source == null || game == null || game.isEmpty) return null;
  final chance = random ?? Random();
  Future<List<Track>> songsOf(String url) => switch (source) {
    ZopharSource zophar => zophar.album(url),
    KhinsiderSource khinsider => khinsider.album(url),
    _ => Future.value(const []),
  };
  // Without the jingles and sound effects rips are full of.
  List<Track> pick(List<Track> songs, int most) => ([
    for (final s in songs)
      if (s.id != seed.id && (s.duration == null || s.duration! >= const Duration(seconds: 30))) s,
  ]..shuffle(chance))
      .take(most)
      .toList();

  Future<List<Track>> ownGame() async {
    try {
      return pick(await songsOf(game).timeout(wait), 30);
    } catch (e) {
      debugPrint('Could not read the game for a radio: ${e.runtimeType}');
      return const [];
    }
  }

  /// From other games of the series on [site]; [own] takes this game too.
  Future<List<Track>> series(OnlineSource site, {bool own = false}) async {
    final name = gameSeries(seed.album);
    if (name.length < 4 || seed.album == 'Unknown album') return const [];
    try {
      Future<List<Track>> read() async {
        final others = [
          for (final r in await site.searchAlbums(name))
            if (gameSeries(r.title) == name && (own || r.title.toLowerCase() != seed.album.toLowerCase() && r.collectionId != game)) r,
        ]..shuffle(chance);
        final lists = await Future.wait([
          for (final other in others.take(3)) site.expand(other).then((songs) => pick(songs, 6)).catchError((Object _) => <Track>[]),
        ]);
        return [for (final list in lists) ...list];
      }

      return await read().timeout(seriesWait);
    } catch (e) {
      debugPrint('Could not find the game’s series: ${e.runtimeType}');
      return const [];
    }
  }

  final own = ownGame();
  final others = series(source);
  final zophar = sources.whereType<ZopharSource>().firstOrNull;
  // KHInsider's mirror can be slow or away: Zophar is asked without waiting
  // out its time once the game hasn't come.
  final standIn = source is KhinsiderSource && zophar != null
      ? own.timeout(headStart, onTimeout: () => const []).then((songs) => songs.isEmpty ? series(zophar, own: true) : Future.value(<Track>[]))
      : Future.value(<Track>[]);
  // The game itself, or else whatever stands in for it, whichever comes first.
  Future<List<Track>> unlessEmpty(Future<List<Track>> first, Future<List<Track>> otherwise) async {
    final songs = await first;
    return songs.isNotEmpty ? songs : await otherwise;
  }

  final found = await Future.any([unlessEmpty(own, standIn), unlessEmpty(standIn, own)]);
  // With the game's songs in hand, a slow search for its series isn't waited
  // out; without them it is all there is.
  var rest = [...found, ...await (found.isEmpty ? others : others.timeout(headStart, onTimeout: () => const []))];
  rest.shuffle(chance);
  return rest.isEmpty ? null : [seed, ...rest];
}

/// "Legend of Zelda, The - Ocarina of Time" and "Legend of Zelda 2, The" are
/// both of the "legend of zelda".
String gameSeries(String title) => title
    .split(RegExp(r'\s[-–~]\s|:|\(|\['))
    .first
    .toLowerCase()
    .replaceFirst(RegExp(r',\s*the\b'), '')
    .replaceFirst(RegExp(r'^the\s+'), '')
    .trim()
    // A number at the end counts the games.
    .replaceFirst(RegExp(r'\s+(\d+|[ivx]+)$'), '')
    .trim();
