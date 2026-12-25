import 'dart:convert';

import '../core/link_text.dart';
import '../sources/podcasts.dart';
import '../sources/source.dart';

enum PodcastService { apple, fyyd, spotify }

/// Thrown when a Spotify show isn't in the directories: it has no feed Arion
/// could play.
class UnknownShow implements Exception {
  const UnknownShow();
}

/// A link to a show, or one of its episodes: Apple Podcasts, fyyd.de or
/// Spotify.
class PodcastLink {
  const PodcastLink._(this.service, this.id, this.episode, this.country, [this.named]);

  final PodcastService service;

  /// Arion's own name for one episode, from a code.
  final String? named;

  /// Apple's show number, fyyd's name for the show, or Spotify's id of the
  /// show or episode.
  final String id;

  /// Apple's episode number, or Spotify's episode id, when the link is to one episode.
  final String? episode;
  final String? country;

  static final _number = RegExp(r'^\d{1,20}$');

  static PodcastLink? parse(String text) {
    final uri = readableLink(text.trim());
    if (uri == null || !(uri.scheme == 'https' || uri.scheme == 'http')) return null;
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    final seg = [for (final s in uri.pathSegments) if (s.isNotEmpty) s];
    if (host == 'fyyd.de') {
      return seg.length >= 2 && seg[0] == 'podcast' ? PodcastLink._(PodcastService.fyyd, seg[1], null, null) : null;
    }
    if (host == 'open.spotify.com') {
      seg.removeWhere((s) => s == 'embed' || s.startsWith('intl-'));
      if (seg.length < 2 || !RegExp(r'^[A-Za-z0-9]{1,40}$').hasMatch(seg[1])) return null;
      return switch (seg[0]) {
        'show' => PodcastLink._(PodcastService.spotify, seg[1], null, null),
        'episode' => PodcastLink._(PodcastService.spotify, seg[1], seg[1], null),
        _ => null,
      };
    }
    if (host != 'podcasts.apple.com' && host != 'itunes.apple.com') return null;
    if (!seg.contains('podcast')) return null;
    final id = seg.last.startsWith('id') ? seg.last.substring(2) : '';
    if (!_number.hasMatch(id)) return null;
    final episode = uri.queryParameters['i'];
    final named = uri.queryParameters['arion'];
    return PodcastLink._(PodcastService.apple, id, episode != null && _number.hasMatch(episode) ? episode : null,
        seg.first.length == 2 ? seg.first : null, named != null && RegExp(r'^[a-f0-9]{24}$').hasMatch(named) ? named : null);
  }

  /// Names as they compare: the same show is written with other punctuation.
  static String plain(String name) => name.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

  /// The show behind the link, and what tells its episode apart. [search]
  /// looks a show up by name, for Spotify, which gives no feed. [get] is for
  /// tests.
  Future<({PodcastShow show, String? guid, String? audioUrl, String? title})> find({
    Future<String> Function(Uri)? get,
    Future<List<PodcastShow>> Function(String name)? search,
  }) async {
    final read = get ?? getText;
    if (service == PodcastService.spotify) {
      final html = await read(Uri.https('open.spotify.com', '/embed/${episode == null ? 'show' : 'episode'}/$id'));
      final data = RegExp(r'<script id="__NEXT_DATA__" type="application/json">(.*?)</script>', dotAll: true).firstMatch(html)?.group(1);
      final entity = data == null ? null : (((jsonDecode(data) as Map)['props'] as Map)['pageProps'] as Map)['state']?['data']?['entity'];
      // A show's page holds its latest episode; either way the show is named
      // under the episode's title.
      final name = entity is Map ? entity['subtitle'] : null;
      if (name is! String || plain(name).isEmpty) throw const UnknownShow();
      final show = (await search!(name)).where((s) => plain(s.title) == plain(name)).firstOrNull;
      if (show == null) throw const UnknownShow();
      final title = episode == null ? null : (entity as Map)['name'];
      return (show: show, guid: null, audioUrl: null, title: title is String ? title : null);
    }
    if (service == PodcastService.fyyd) {
      final json = jsonDecode(await read(Uri.https('api.fyyd.de', '/0.2/podcast', {'podcast_slug': id})));
      final data = json is Map ? json['data'] : null;
      final show = data is Map ? PodcastSource.parseFyyd(jsonEncode({'data': [data]})).firstOrNull : null;
      if (show == null) throw const FormatException('This isn’t a podcast feed');
      return (show: show, guid: null, audioUrl: null, title: null);
    }
    Future<List<Map>> lookup(Map<String, String> more) async {
      final json = jsonDecode(await read(Uri.https('itunes.apple.com', '/lookup', {
        'id': id,
        'country': ?country,
        ...more,
      })));
      return ((json is Map ? json['results'] as List? : null) ?? const []).whereType<Map>().toList();
    }

    final results = await lookup(episode == null ? const {} : const {'media': 'podcast', 'entity': 'podcastEpisode', 'limit': '200'});
    final show = PodcastSource.parseSearch(jsonEncode({'results': results.take(1).toList()})).firstOrNull;
    if (show == null) throw const FormatException('This isn’t a podcast feed');
    final one = episode == null ? null : results.where((r) => '${r['trackId']}' == episode).firstOrNull;
    final guid = one?['episodeGuid'];
    return (show: show, guid: guid is String ? guid : null, audioUrl: PodcastSource.webUrl(one?['episodeUrl']), title: null);
  }
}
