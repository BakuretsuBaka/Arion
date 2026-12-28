import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../core/game_soundtrack.dart';
import '../core/track.dart';
import '../sources/khinsider.dart';
import '../sources/source.dart';
import '../sources/zophar.dart';

/// Songs of one game, with the name that game goes by.
typedef _Game = ({String name, List<Track> songs});

/// A song radio for game soundtracks. Their songs go by names like "LOZ04" and
/// a studio, which no music service can match, so the radio comes from the
/// game sites: about a third each from the same game, from others of its
/// series, and from games that Zophar's listeners liked too. The seed comes
/// first, and one game's songs don't follow each other while there are others.
/// What KHInsider's mirror doesn't bring in time comes from Zophar. Null when
/// [seed] isn't such a song or nothing was found.
Future<List<Track>?> gameRadio(Track seed, List<OnlineSource> sources,
    {Duration wait = const Duration(seconds: 20),
    Duration seriesWait = const Duration(seconds: 10),
    Duration headStart = const Duration(seconds: 4),
    Random? random}) async {
  final zophar = sources.whereType<ZopharSource>().firstOrNull;
  final khinsider = seed.origin == TrackOrigin.khinsider ? sources.whereType<KhinsiderSource>().firstOrNull : null;
  if (khinsider == null && (zophar == null || seed.origin != TrackOrigin.zophar)) return null;
  final page = seed.pageUrl;
  // KHInsider songs have a page of their own, under their game's.
  final address = seed.albumId ?? (page == null || khinsider == null ? page : page.substring(0, max(0, page.lastIndexOf('/'))));
  if (address == null || address.isEmpty) return null;
  final chance = random ?? Random();

  // A song opened from its own page may not know its game, but its address does.
  final title = seed.album != 'Unknown album' ? seed.album : (khinsider == null ? '' : address.split('/').last.replaceAll('-', ' '));
  final name = gameName(title), family = gameSeries(title);

  // Without the jingles and sound effects rips are full of.
  List<Track> pick(List<Track> songs) => [
    for (final s in songs)
      if (s.id != seed.id && (s.duration == null || s.duration! >= const Duration(seconds: 30))) s,
  ]..shuffle(chance);

  /// [ask]'s answer, or nothing when it fails or takes longer than [time].
  Future<List<T>> tried<T>(Future<List<T>> Function() ask, Duration time) async {
    try {
      return await ask().timeout(time);
    } catch (e) {
      debugPrint('Could not read something for a game’s radio: ${e.runtimeType}');
      return <T>[];
    }
  }

  /// The games of the series on [site]: one entry for each game, however many
  /// consoles it is there for.
  Future<List<OnlineResult>> listed(OnlineSource site) async {
    if (family.length < 4) return const [];
    final found = site is KhinsiderSource ? await site.soundtracks(family, album: address) : await site.searchAlbums(family);
    final seen = <String>{};
    return [
      for (final r in found)
        if (_sameSeries(family, r.title) && seen.add(gameName(r.title))) r,
    ];
  }

  Future<List<_Game>> songsOf(OnlineSource site, List<OnlineResult> games) async {
    final read = await Future.wait([
      for (final game in games)
        tried(() => site.expand(game), seriesWait).then((songs) => (name: gameName(game.title), songs: pick(songs))),
    ]);
    return [for (final game in read) if (game.songs.isNotEmpty) game];
  }

  Future<List<_Game>> series(OnlineSource site, Future<List<OnlineResult>> listed) async {
    final others = [
      for (final r in await listed)
        if (gameName(r.title) != name && r.collectionId != address) r,
    ]..shuffle(chance);
    return songsOf(site, others.take(_mostGames).toList());
  }

  final onZophar = zophar == null ? null : tried(() => listed(zophar), seriesWait);

  /// The game's page on Zophar, which names what goes with it.
  Future<({List<Track> songs, List<OnlineResult> liked})?> twin() async {
    try {
      var url = address;
      if (khinsider != null) {
        final same = (await onZophar!).where((r) => gameName(r.title) == name).firstOrNull?.collectionId;
        if (same == null) return null;
        url = same;
      }
      return await zophar!.game(url).timeout(wait);
    } catch (e) {
      debugPrint('Could not read the game on Zophar: ${e.runtimeType}');
      return null;
    }
  }

  final there = zophar == null ? null : twin();

  /// The games others liked. For a game few have heard the page lists some at
  /// random; those don't name this one in return.
  Future<List<_Game>> liked() async {
    final own = await there;
    if (own == null) return const [];
    final read = await Future.wait([
      for (final r in own.liked)
        if (gameName(r.title) != name)
          zophar!
              .game(r.collectionId!)
              .timeout(seriesWait)
              .then<({OnlineResult game, List<Track> songs, bool back})?>((page) => (
                game: r,
                songs: pick(page.songs),
                back: page.liked.any((x) => gameName(x.title) == name),
              ))
              .catchError((Object _) => null),
    ]);
    final known = read.nonNulls.where((g) => g.back).length >= 2;
    return [
      for (final g in read.nonNulls)
        if (g.songs.isNotEmpty && (known || g.back || _sameSeries(family, g.game.title))) (name: gameName(g.game.title), songs: g.songs),
    ];
  }

  /// [first], or what comes sooner once that has had its time: the mirror can
  /// be slow or away.
  Future<List<T>> orElse<T>(Future<List<T>> first, Future<List<T>> Function() otherwise) async {
    final early = await first.timeout(headStart, onTimeout: () => <T>[]);
    if (early.isNotEmpty) return early;
    final other = otherwise();
    Future<List<T>> either(Future<List<T>> a, Future<List<T>> b) async {
      final found = await a;
      return found.isNotEmpty ? found : await b;
    }

    return Future.any([either(first, other), either(other, first)]);
  }

  Future<List<Track>> fromZophar() async => pick((await there)?.songs ?? const []);
  final own = khinsider == null
      ? fromZophar()
      : orElse(tried(() => khinsider.album(address), wait).then(pick), fromZophar);
  final others = khinsider == null
      ? series(zophar!, onZophar!)
      : orElse(series(khinsider, tried(() => listed(khinsider), seriesWait)), () async => zophar == null ? <_Game>[] : await series(zophar, onZophar!));
  final alike = liked();

  /// Nothing, once the others have songs and the game has had its time.
  Future<List<Track>> withoutIt() async {
    await Future<void>.delayed(headStart * 2);
    final (more, fans) = await (others, alike).wait;
    return more.isEmpty && fans.isEmpty ? await own : const [];
  }

  final same = await Future.any([own, withoutIt()]);
  // With the game's songs in hand the rest isn't waited out; without them it
  // is all there is.
  Future<List<_Game>> inTime(Future<List<_Game>> games) => same.isEmpty ? games : games.timeout(headStart, onTimeout: () => const []);
  final (more, fans) = await (inTime(others), inTime(alike)).wait;
  // Both can name the same game.
  final names = {for (final g in more) g.name};
  final kin = [...more, for (final g in fans) if (_sameSeries(family, g.name) && names.add(g.name)) g];
  final rest = [for (final g in fans) if (names.add(g.name)) g];
  final songs = _mix([[if (same.isNotEmpty) (name: name, songs: same)], kin, rest], name, chance);
  return songs.isEmpty ? null : [seed, ...songs];
}

const _mostGames = 4;

/// How many songs there are after the seed, and how many of one game when it
/// is all that was found.
const _length = 36;
const _alone = 30;

/// The most from another game while the seed's own has songs left.
const _guests = 6;

/// An equal share from each of [pools], evenly from the games in it, in an
/// order where a game doesn't follow itself ([last] has just played) unless
/// most of what is left is that game's. What one pool can't give, the others
/// make up.
List<Track> _mix(List<List<_Game>> pools, String last, Random chance) {
  final left = [
    for (final pool in pools)
      [for (final game in pool) (name: game.name, songs: [...game.songs], taken: <Track>[])]..shuffle(chance),
  ];
  final games = left.expand((pool) => pool).toList();
  final own = left.first.firstOrNull;
  var room = games.length == 1 ? _alone : _length;
  for (var any = true; any && room > 0;) {
    any = false;
    for (final pool in left) {
      final next = (pool.where((g) => g.songs.isNotEmpty && (g == own || own == null || own.songs.isEmpty || g.taken.length < _guests)).toList()..sort((a, b) => a.taken.length.compareTo(b.taken.length))).firstOrNull;
      if (next == null || room == 0) continue;
      next.taken.add(next.songs.removeLast());
      any = true;
      room--;
    }
  }
  final out = <Track>[];
  while (true) {
    final open = [for (final g in games) if (g.taken.isNotEmpty) g];
    if (open.isEmpty) return out;
    final total = open.fold(0, (sum, g) => sum + g.taken.length);
    // One with more songs than all others together has to go every other time.
    final must = open.where((g) => g.taken.length * 2 > total).firstOrNull;
    final can = [for (final g in open) if (g.name != last) g];
    var next = can.isEmpty ? open.first : must != null && must.name != last ? must : null;
    if (next == null) {
      var at = chance.nextInt(can.fold(0, (sum, g) => sum + g.taken.length));
      next = can.firstWhere((g) => (at -= g.taken.length) < 0);
    }
    out.add(next.taken.removeLast());
    last = next.name;
  }
}

/// A game's name without what an album adds to it: "Chrono Trigger Original
/// Soundtrack (1995)" is "chrono trigger".
String gameName(String title) {
  final text = soundtrackName(title.replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ' ').replaceFirst(RegExp(r',\s*the\b', caseSensitive: false), ''))
      .replaceFirst(RegExp(r'^the\s+'), '');
  final bare = text
      .replaceFirst(RegExp(r'\s+(the )?(complete |official |original |full |expanded |limited |special )*(game )?(soundtracks?|sound tracks?|sound version|sound collection|osts?|gamerip|game rip|music)\b.*$'), '')
      .trim();
  return bare.isEmpty ? text : bare;
}

final _ending = RegExp(r'\s+(\d+( \d+)?|[ivx]+( \d+)?'
    r'|deluxe|hd|dx|remastered|remaster|remake|(definitive|special|deluxe|complete) edition|advance'
    r'|(nintendo )?(3ds|ds|switch|wii u|wii|64|gamecube)|gba|gbc|gb|snes|nes|n64|psp|vita|ps[1-5]|gamerip)$');

/// "Legend of Zelda, The - Ocarina of Time" and "Legend of Zelda 2, The" are
/// both of the "legend of zelda", "Mario Kart DS" is of "mario kart".
String gameSeries(String title) {
  var name = gameName(title.split(RegExp(r'\s[-–~]\s|:')).first);
  while (true) {
    final shorter = name.replaceFirst(_ending, '');
    if (shorter == name) return name;
    name = shorter;
  }
}

/// Whether the game called [title] is of the series [family]: it goes by the
/// same name, or by that and more ("Mario Kart Double Dash"). One short word
/// begins too many names for that.
bool _sameSeries(String family, String title) {
  if (family.length < 4) return false;
  if (gameSeries(title) == family) return true;
  return (family.contains(' ') || family.length >= 6) && gameName(title).startsWith('$family ');
}
