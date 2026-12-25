import 'dart:convert';

import '../core/link_text.dart';
import '../sources/podcasts.dart';
import '../sources/source.dart';

/// A link to a show, or one of its episodes, in a podcast directory Arion
/// searches: Apple Podcasts or fyyd.de.
class PodcastLink {
  const PodcastLink._(this.apple, this.id, this.episode, this.country);

  /// Apple's, else fyyd's.
  final bool apple;

  /// Apple's show number, or fyyd's name for the show.
  final String id;

  /// Apple's episode number, when the link is to one episode.
  final String? episode;
  final String? country;

  static final _number = RegExp(r'^\d{1,20}$');

  static PodcastLink? parse(String text) {
    final uri = readableLink(text.trim());
    if (uri == null || !(uri.scheme == 'https' || uri.scheme == 'http')) return null;
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    final seg = [for (final s in uri.pathSegments) if (s.isNotEmpty) s];
    if (host == 'fyyd.de') {
      return seg.length >= 2 && seg[0] == 'podcast' ? PodcastLink._(false, seg[1], null, null) : null;
    }
    if (host != 'podcasts.apple.com' && host != 'itunes.apple.com') return null;
    if (!seg.contains('podcast')) return null;
    final id = seg.last.startsWith('id') ? seg.last.substring(2) : '';
    if (!_number.hasMatch(id)) return null;
    final episode = uri.queryParameters['i'];
    return PodcastLink._(true, id, episode != null && _number.hasMatch(episode) ? episode : null,
        seg.first.length == 2 ? seg.first : null);
  }

  /// The show behind the link, and what tells its episode apart. [get] is for
  /// tests.
  Future<({PodcastShow show, String? guid, String? audioUrl})> find({Future<String> Function(Uri)? get}) async {
    final read = get ?? getText;
    if (!apple) {
      final json = jsonDecode(await read(Uri.https('api.fyyd.de', '/0.2/podcast', {'podcast_slug': id})));
      final data = json is Map ? json['data'] : null;
      final show = data is Map ? PodcastSource.parseFyyd(jsonEncode({'data': [data]})).firstOrNull : null;
      if (show == null) throw const FormatException('This isn’t a podcast feed');
      return (show: show, guid: null, audioUrl: null);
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
    return (show: show, guid: guid is String ? guid : null, audioUrl: PodcastSource.webUrl(one?['episodeUrl']));
  }
}
