import 'dart:async';

import 'package:flutter/material.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../core/link_text.dart';
import '../core/game_soundtrack.dart';
import '../core/track.dart';
import '../services/game_songs.dart';
import 'source.dart';

/// Game rips listed on Zophar's Domain, with one MP3 per track.
class ZopharSource extends OnlineSource {
  ZopharSource({Future<String> Function(Uri)? fetch, bool Function()? preferFlac, this.read})
    : _fetch = fetch ?? getText,
      _preferFlac = preferFlac ?? (() => false);

  /// Asked when a game's songs are listed: the FLAC where the game has one.
  final bool Function() _preferFlac;

  /// The games Arion has read before.
  final ReadGames? read;

  static final _site = Uri.https('www.zophar.net', '/music');
  static final _variantFile = RegExp(r'^\d+([a-z]) ');
  final Future<String> Function(Uri) _fetch;

  @override
  bool get findsSongs => false;

  @override
  String get id => 'zophar';
  @override
  String get name => "Zophar's Domain";
  @override
  String get description => 'Video game soundtracks (zophar.net)';
  @override
  IconData get icon => Icons.sports_esports_rounded;

  /// Accept game pages, including links saved with a different scheme or host.
  static Uri? albumPage(String address) {
    final uri = readableLink(address);
    if (uri == null) return null;
    final parts = uri.pathSegments.where((part) => part.isNotEmpty).toList();
    if (!const {'https', 'http'}.contains(uri.scheme) ||
        !const {'www.zophar.net', 'zophar.net'}.contains(uri.host) ||
        uri.userInfo.isNotEmpty ||
        parts.length != 3 ||
        parts[0] != 'music' ||
        const {
          'search',
          'year',
          'developer',
          'publisher',
          'letter',
        }.contains(parts[1]) ||
        parts
            .skip(1)
            .any((part) => !RegExp(r'^[a-z0-9][a-z0-9-]*$').hasMatch(part))) {
      return null;
    }
    return _site.replace(pathSegments: parts);
  }

  /// A song's file, MP3 or FLAC, as its MP3 address: that one every game has
  /// and every browser plays.
  static Uri? songFile(String address) {
    final uri = readableLink(address);
    if (uri == null ||
        !const {'https', 'http'}.contains(uri.scheme) ||
        uri.host != 'fi.zophar.net' ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    final parts = uri.pathSegments;
    final slug = RegExp(r'^[a-z0-9][a-z0-9-]*$');
    if (parts.length != 4 || parts[0] != 'soundfiles' || !slug.hasMatch(parts[1]) || !slug.hasMatch(parts[2])) return null;
    final name = RegExp(r'^(.+)\.(mp3|flac)$', caseSensitive: false).firstMatch(parts[3])?.group(1);
    return name == null ? null : Uri.https('fi.zophar.net', '').replace(pathSegments: ['soundfiles', parts[1], parts[2], '$name.mp3']);
  }

  /// The link to copy for one of its songs. A game has one page for all of
  /// them, so it is the song's own file.
  static String? shareLink(Track t) =>
      t.origin == TrackOrigin.zophar && t.id.startsWith('zophar:/soundfiles/')
          ? songFile('https://fi.zophar.net${t.id.substring('zophar:'.length)}')?.toString()
          : null;

  /// The song a file address belongs to, with all its game's page says.
  Future<Track?> song(String address) async {
    final file = songFile(address);
    if (file == null) return null;
    final parts = file.pathSegments;
    final tracks = await album(_site.replace(pathSegments: ['music', parts[1], parts[2]]).toString());
    return tracks.where((t) => songFile('https://fi.zophar.net${t.id.substring('zophar:'.length)}') == file).firstOrNull;
  }

  static Uri? _media(Uri page, String? url, String folder) {
    final link = url == null ? null : Uri.tryParse(url);
    if (link == null) return null;
    final media = page.resolveUri(link);
    return media.scheme == 'https' &&
            media.host == 'fi.zophar.net' &&
            media.userInfo.isEmpty &&
            media.path.startsWith('/$folder/')
        ? media
        : null;
  }

  OnlineResult? _result(
    dom.Element? link,
    String platform,
    String year,
    String? image,
  ) {
    final title = link?.text.trim() ?? '';
    final href = link?.attributes['href'];
    if (title.isEmpty || href == null) return null;
    final uri = Uri.tryParse(href);
    final page = uri == null
        ? null
        : albumPage(_site.resolveUri(uri).toString());
    if (page == null) return null;
    return OnlineResult(
      title: title,
      subtitle: [platform, year].where((text) => text.isNotEmpty).join(' • '),
      kind: ResultKind.collection,
      artUrl: _media(
        page,
        image,
        'soundcovers',
      )?.toString().replaceFirst('/thumbs_small/', '/thumbs_large/'),
      collectionId: page.toString(),
      pageUrl: page.toString(),
      console: platform,
    );
  }

  /// Zophar's own search only knows the names of games, so songs are found in
  /// those read before.
  @override
  Future<List<OnlineResult>> search(String query) async => [
    for (final t in await read?.search(TrackOrigin.zophar, query) ?? const <Track>[])
      OnlineResult(title: t.title, subtitle: t.album, kind: ResultKind.track, artUrl: t.artUrl, duration: t.duration, track: _asPreferred(t)),
  ];

  /// [t] as a file of the kind you prefer now, not when its game was read. A
  /// FLAC may not be there, so only the way back to MP3 is certain.
  Track _asPreferred(Track t) => _preferFlac() || t.downloadExtension != 'flac' || !t.id.startsWith('zophar:/')
      ? t
      : Track.fromJson({...t.toJson(), 'uri': 'https://fi.zophar.net${t.id.substring('zophar:'.length)}', 'ext': 'mp3'});

  @override
  Future<List<OnlineResult>> searchAlbums(String query) async {
    if (query.trim().isEmpty) return const [];
    final page = _site.replace(
      path: '/music/search',
      queryParameters: {'search': query.trim()},
    );
    final document = html.parse(await _fetch(page));
    final games = document.querySelector('#gamelistpage');
    if (games == null) {
      throw const FormatException('Zophar did not return a search page');
    }
    return [
      for (final row in games.querySelectorAll('#gamelist tr').take(31))
        ?_result(
          row.querySelector('.name a'),
          row.querySelector('.console')?.text.trim() ?? '',
          row.querySelector('.year')?.text.trim() ?? '',
          row.querySelector('.image img')?.attributes['src'],
        ),
    ];
  }

  @override
  Future<List<DiscoverShelf>> discover() async {
    final document = html.parse(await _fetch(_site));
    final games = [
      for (final card in document.querySelectorAll('#indexpopular .gameIcon'))
        ?_result(
          card
              .querySelectorAll('a')
              .where((link) => link.text.trim().isNotEmpty)
              .firstOrNull,
          card.querySelector('.category_name')?.text.trim() ?? '',
          '',
          card.querySelector('img')?.attributes['src'],
        ),
    ];
    return games.isEmpty
        ? const []
        : [DiscoverShelf('Popular games', games, this)];
  }

  @override
  Future<List<Track>> expand(OnlineResult result) =>
      album(result.collectionId ?? '', artUrl: result.artUrl);

  Future<List<Track>> album(String url, {String? artUrl}) async => (await game(url, artUrl: artUrl)).songs;

  /// A game's songs, and the games its page says others liked too.
  Future<({List<Track> songs, List<OnlineResult> liked})> game(String url, {String? artUrl}) async {
    final page = albumPage(url);
    if (page == null) return (songs: const <Track>[], liked: const <OnlineResult>[]);
    final document = html.parse(await _fetch(page));
    final info = document.querySelector('#music_info');
    final title = info?.querySelector('h2')?.text.trim();
    if (info == null || title == null || title.isEmpty) {
      throw const FormatException('Zophar did not return a game page');
    }
    final metadata = {
      for (final row in info.querySelectorAll('p'))
        if (row.querySelector('.infoname') case final label?)
          label.text.trim(): row.querySelector('.infodata')?.text.trim() ?? '',
    };
    final artist =
        [
          metadata['Composer:'],
          metadata['Developer:'],
          metadata['Publisher:'],
        ].nonNulls.where((name) => name.isNotEmpty).firstOrNull ??
        'Unknown artist';
    final year = int.tryParse(
      RegExp(r'\b\d{4}\b').stringMatch(metadata['Release date:'] ?? '') ?? '',
    );
    final platform = gamePlatform(metadata['Console:'] ?? '');
    final cover =
        _media(
          page,
          document.querySelector('#music_cover img')?.attributes['src'],
          'soundcovers',
        )?.toString() ??
        artUrl;
    final albumUrl = page.toString();
    final audioPaths = <String>{};
    final tracks = <Track>[];
    for (final row in document.querySelectorAll('#tracklist tr.trackrow')) {
      final name = row.querySelector('.name')?.text.trim();
      final audio = _media(
        page,
        row.querySelector('.download a')?.attributes['href'],
        'soundfiles',
      );
      if (name == null ||
          name.isEmpty ||
          audio == null ||
          !audio.path.toLowerCase().endsWith('.mp3') ||
          !audioPaths.add(audio.path)) {
        continue;
      }
      final flac = _preferFlac()
          ? [
              for (final link in row.querySelectorAll('.download a'))
                ?_media(page, link.attributes['href'], 'soundfiles'),
            ].where((u) => u.path.toLowerCase().endsWith('.flac') && u.path.startsWith(audio.path.substring(0, audio.path.length - 4))).firstOrNull
          : null;
      // Zophar renders numbered variants as "a Track name" for "11a Track name.mp3".
      final variant = _variantFile.firstMatch(lastPart(audio))?.group(1);
      final trackTitle = variant != null && name.startsWith('$variant ')
          ? name.substring(2).trimLeft()
          : name;
      tracks.add(
        Track(
          id: 'zophar:${audio.path}',
          title: trackTitle,
          artist: artist,
          album: title,
          origin: TrackOrigin.zophar,
          artUrl: cover,
          duration: _duration(row.querySelector('.length')?.text.trim()),
          uri: (flac ?? audio).toString(),
          pageUrl: albumUrl,
          albumId: albumUrl,
          gameRipPlatform: platform,
          year: year,
          trackNumber: tracks.length + 1,
          downloadExtension: flac == null ? 'mp3' : 'flac',
        ),
      );
    }
    unawaited(read?.note(albumUrl, tracks));
    final liked = [
      for (final card in document.querySelectorAll('#game_related .gameIcon'))
        ?_result(
          card.querySelectorAll('a').where((link) => link.text.trim().isNotEmpty).firstOrNull,
          card.querySelector('.category_name')?.text.trim() ?? '',
          '',
          card.querySelector('img')?.attributes['src'],
        ),
    ];
    return (songs: tracks, liked: liked);
  }

  static Duration? _duration(String? text) {
    if (text == null || !RegExp(r'^\d+(?::[0-5]\d){1,2}$').hasMatch(text)) {
      return null;
    }
    final seconds = text
        .split(':')
        .map(int.parse)
        .fold(0, (total, part) => total * 60 + part);
    return seconds > 0 ? Duration(seconds: seconds) : null;
  }
}
