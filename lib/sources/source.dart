import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../core/track.dart';
import '../core/request_cancellation.dart';
import '../services/snapshot_writer.dart' show decodeJsonMap;
import 'api_host_pool.dart';
import 'archive.dart';
import 'audius.dart';
import 'bandcamp.dart';
import 'hifi.dart';
import 'khinsider.dart';
import 'listenfree.dart';
import 'mailru.dart';
import 'musify.dart';
import 'netease.dart';
import 'saavn.dart';
import 'youtube_music.dart';
import 'zophar.dart';

enum ResultKind { track, collection, artist }

class OnlineResult {
  OnlineResult({
    required this.title,
    required this.subtitle,
    required this.kind,
    this.artUrl,
    this.duration,
    this.track,
    this.collectionId,
    this.catalogId,
    this.pageUrl,
    this.collectionType = 'album',
    this.podcast = false,
    this.author = '',
    this.console,
  });

  /// The console of a game soundtrack, as its source writes it.
  final String? console;

  /// A collection that is a podcast: it opens as a show, which can be followed.
  final bool podcast;
  final String author;

  /// For collections: 'album' or 'playlist'.
  final String collectionType;
  final String title;
  final String subtitle;
  final ResultKind kind;
  final String? artUrl;
  final Duration? duration;
  final Track? track;
  final String? collectionId;
  /// A provider's underlying catalog ID when its usual request uses a token.
  final String? catalogId;
  final String? pageUrl;
}

abstract class OnlineSource {
  String get id;
  String get name;
  String get description;
  IconData get icon;

  Future<List<OnlineResult>> search(String query);

  /// Whether [search] finds single songs; false for a source that only has
  /// whole albums.
  bool get findsSongs => true;

  /// Whether this source can supply audio itself, rather than catalog lookup.
  /// Catalog-only results may be opened but never offered as playback fallbacks.
  bool get suppliesAudio => true;

  /// The settings its results depend on: results kept from before a change
  /// are asked for again.
  Object? get configKey => null;

  /// Drops results it remembers itself, so a reload asks again.
  void forget() {}

  /// Album / collection search. Defaults to none.
  Future<List<OnlineResult>> searchAlbums(String query) async => const [];

  /// Artist search. Defaults to none.
  Future<List<OnlineResult>> searchArtists(String query) async => const [];

  /// The page of [name] that [t], a song from here, itself leads to: surer
  /// than a search by name, which can find a namesake. Null when it doesn't
  /// say, and they are searched for instead.
  Future<OnlineResult?> artistOf(Track t, String name) async => null;

  /// Playlist search. Defaults to none.
  Future<List<OnlineResult>> searchPlaylists(String query) async => const [];

  /// The artist's songs beyond [page]'s popular ones, as they are read: for
  /// shuffling all of them. Nothing where the source has no more.
  Stream<List<Track>> moreByArtist(OnlineResult artist, ArtistPageData page) => const Stream.empty();

  /// An artist's page: top songs plus albums/playlists.
  Future<ArtistPageData> artist(OnlineResult artist) async =>
      ArtistPageData(const [], const []);


  /// Discover shelves on Home (trending, new releases, …). Defaults to none.
  List<DiscoverShelf> get cachedDiscover => const [];

  Future<List<DiscoverShelf>> discover() async => const [];

  /// Expand a [ResultKind.collection] result into playable tracks.
  Future<List<Track>> expand(OnlineResult result) async => const [];
}

const userAgent =
    'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36';

final httpClient = OnlineHttpClient();

class OnlineHttpClient extends http.BaseClient {
  final _client = http.Client();
  bool offline = false;

  /// How long a request may take to start answering (status and headers)
  /// before it is given up. Reading the body is not limited here: song
  /// downloads can rightly take minutes.
  static const headerTimeout = Duration(seconds: 30);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (offline) throw const SocketException('Offline mode');
    final cancellation = RequestCancellation.current;
    if (cancellation?.isCancelled ?? false) {
      throw http.RequestAbortedException(request.url);
    }
    // Requests that already carry their own abort (bufferedRequest,
    // downloads) manage their own time limits.
    if (request is! http.Request || request is http.AbortableRequest) {
      return _client.send(request);
    }
    // Otherwise give up on a server that never answers, so a stalled
    // connection can't hold a download slot or a search forever.
    final timedOut = Completer<void>();
    final abortable =
        http.AbortableRequest(
            request.method,
            request.url,
            abortTrigger: Future.any([
              timedOut.future,
              ?cancellation?.signal,
            ]),
          )
          ..headers.addAll(request.headers)
          ..bodyBytes = request.bodyBytes
          ..followRedirects = request.followRedirects
          ..maxRedirects = request.maxRedirects
          ..persistentConnection = request.persistentConnection;
    final timer = Timer(headerTimeout, timedOut.complete);
    try {
      return await _client.send(abortable);
    } on http.RequestAbortedException {
      if (timedOut.isCompleted) {
        throw TimeoutException('${request.url.host} took too long to respond', headerTimeout);
      }
      rethrow;
    } finally {
      timer.cancel();
    }
  }

  /// Bounds both the connection and response body. Aborting releases the
  /// underlying socket even when the caller has already moved to another query.
  Future<http.Response> bufferedRequest(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    String? body,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final abort = Completer<void>();
    final cancellation = RequestCancellation.current;
    final signal = cancellation == null
        ? abort.future
        : Future.any([abort.future, cancellation.signal]);
    final request = http.AbortableRequest(method, uri, abortTrigger: signal)
      ..headers.addAll(headers);
    if (body != null) request.body = body;
    try {
      return await send(request)
          .then(http.Response.fromStream)
          .timeout(
            timeout,
            onTimeout: () => throw TimeoutException(
              '${uri.host} took too long to respond',
              timeout,
            ),
          );
    } finally {
      abort.complete();
    }
  }

  @override
  void close() => _client.close();
}

Future<String> getText(Uri uri) async {
  final res = await httpClient.bufferedRequest(
    'GET',
    uri,
    headers: {'User-Agent': userAgent},
  );
  if (res.statusCode != 200) {
    throw SourceHttpException(
      uri, res.statusCode, deploymentError: res.headers['x-vercel-error'],
    );
  }
  return res.body;
}

Future<Map<String, dynamic>> parseJsonMap(String body) => decodeJsonMap(body);

/// One row in the Discover section on Home.
class DiscoverShelf {
  DiscoverShelf(this.title, this.items, this.source);
  final String title;
  final List<OnlineResult> items;
  final OnlineSource source;
}

/// How many an artist reaches (a month's listeners, and subscribers), and
/// the artists their fans also like.
typedef Audience = ({String? monthly, String? subscribers, List<OnlineResult> fans});

/// A video YouTube's search found. [official]: its music video, not someone's
/// upload.
typedef VideoHit = ({String id, String title, String channel, bool official});

/// Someone in a band, in the source's [group] for them. With the [picture] and
/// their own [artist] page where the source has either.
typedef BandMember = ({String group, String name, String years, String? picture, OnlineResult? artist});

class ArtistPageData {
  ArtistPageData(this.topSongs, this.collections, {this.image, this.subtitle, this.merch, this.links = const [], this.audience, this.fans = const [], this.about, this.followers, this.support, this.members = const []});

  /// What the source itself says about the artist.
  final String? about;

  /// How many follow this very account or page, when the source counts.
  final int? followers;

  /// Where the artist says to buy or support them.
  final ({String? label, String url})? support;

  /// Who is or was in the band, grouped as the source groups them.
  final List<BandMember> members;

  /// Artists their fans also like, from the same source.
  final List<OnlineResult> fans;

  /// YouTube Music's numbers, as it writes them ("163M").
  final Audience? audience;

  /// The artist's own site and profiles, as their page lists them.
  final List<({String label, String url})> links;

  /// The artist's shop page, opened in the browser; null where they have none.
  final String? merch;
  final List<Track> topSongs;
  final List<OnlineResult> collections;
  final String? image;
  final String? subtitle;
}

/// Loads the complete album a streamed track belongs to, when its source has album pages.
Future<List<Track>> Function()? fullAlbumLoader(
  List<OnlineSource> sources,
  Track t,
) {
  // archive.org: the "album" is the item the song is a file of.
  if (t.origin == TrackOrigin.archive) {
    final item = t.albumId ?? ArchiveSource.itemOf(t);
    return item == null
        ? null
        : sources.whereType<ArchiveSource>().firstOrNull.let(
            (s) =>
                () => s.item(item, t.album),
          );
  }
  // Musify's search rows have no album; its song page links to the release.
  if (t.origin == TrackOrigin.musify) {
    return sources.whereType<MusifySource>().firstOrNull.let(
      (s) =>
          () => s.albumOf(t),
    );
  }
  if (t.origin == TrackOrigin.mailru) {
    return sources.whereType<MailRuSource>().firstOrNull.let(
      (s) =>
          () => s.albumOf(t),
    );
  }
  final id = t.albumId;
  if (id == null) return null;
  return switch (t.origin) {
    TrackOrigin.netease => sources.whereType<NetEaseSource>().firstOrNull.let(
      (s) => () => s.album(id),
    ),
    TrackOrigin.hifi => sources.whereType<HifiSource>().firstOrNull.let(
      (s) => () => s.album(id),
    ),
    TrackOrigin.saavn => sources.whereType<SaavnSource>().firstOrNull.let(
      (s) =>
          () => s.album(id),
    ),
    TrackOrigin.listenfree => sources.whereType<ListenFreeSource>().firstOrNull.let(
      (s) =>
          () => s.album(id),
    ),
    TrackOrigin.youtube =>
      sources.whereType<YouTubeMusicSource>().firstOrNull.let(
        (s) =>
            () => s.album(id),
      ),
    TrackOrigin.bandcamp => sources.whereType<BandcampSource>().firstOrNull.let(
      (s) =>
          () => s.album(id),
    ),
    TrackOrigin.audius => sources.whereType<AudiusSource>().firstOrNull.let(
      (s) =>
          () => s.album(id, t.album, pageUrl: t.albumUrl),
    ),
    TrackOrigin.khinsider =>
      sources.whereType<KhinsiderSource>().firstOrNull.let(
        (s) =>
            () => s.album(id),
      ),
    TrackOrigin.zophar => sources.whereType<ZopharSource>().firstOrNull.let(
      (s) => () => s.album(id, artUrl: t.artUrl),
    ),
    _ => null,
  };
}

/// The web address of the album [tracks] are all from, for "Copy link" on a
/// page that was opened from a song or from your library. Null when they
/// aren't one source's album, or the source has no address for it.
String? albumLink(List<Track> tracks) {
  final first = tracks.firstOrNull;
  if (first == null) return null;
  final id = first.albumId ?? (first.origin == TrackOrigin.archive ? ArchiveSource.itemOf(first) : null);
  if (id == null || id.isEmpty || tracks.any((t) => t.origin != first.origin || t.albumId != first.albumId)) return null;
  String? web(String url) => url.startsWith('https://') ? url : null;
  if (first.albumUrl != null) return web(first.albumUrl!);
  return switch (first.origin) {
    TrackOrigin.youtube => id.startsWith('MPRE') ? YouTubeMusicSource.browseUrl(id) : null,
    // A number is JioSaavn's internal id, which has no page.
    TrackOrigin.saavn => RegExp(r'^\d+$').hasMatch(id) ? null : 'https://www.jiosaavn.com/album/album/$id',
    TrackOrigin.archive => 'https://archive.org/details/$id',
    TrackOrigin.hifi => HifiSource.trackId(id) ? HifiSource.page('album', id) : null,
    TrackOrigin.netease => NetEaseSource.numericId(id) ? NetEaseSource.page('album', id) : null,
    TrackOrigin.bandcamp || TrackOrigin.khinsider || TrackOrigin.zophar => web(id),
    TrackOrigin.musify => web(id.startsWith('/') ? '${MusifySource.base}$id' : id),
    TrackOrigin.listenfree => 'https://listenfree.in/album/${Uri.encodeComponent(id)}',
    _ => null,
  };
}

extension _Let<T extends Object> on T? {
  R? let<R>(R Function(T) f) => this == null ? null : f(this as T);
}

/// A source that can be asked for one exact recording.
abstract interface class IsrcLookup {
  Future<Track?> byIsrc(String isrc, String query, Duration? length);
}
