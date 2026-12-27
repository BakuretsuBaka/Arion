import 'dart:convert';

import '../sources/source.dart';

/// What JioSaavn's own site says about an artist. The mirrors Arion plays from
/// leave most of it out.
typedef SaavnProfile = ({int? followers, String? about, List<OnlineResult> similar, List<({String label, String url})> links});

class SaavnProfiles {
  SaavnProfiles({Future<String> Function(Uri)? get}) : _get = get ?? getText;

  static final shared = SaavnProfiles();
  final Future<String> Function(Uri) _get;
  final _known = <String, Future<SaavnProfile?>>{};

  Future<Object?> _call(Map<String, String> query) async {
    final answer = jsonDecode(await _get(Uri.https('www.jiosaavn.com', '/api.php', {
      ...query,
      '_format': 'json',
      '_marker': '0',
      'ctx': 'web6dot0',
      'api_version': '4',
    })).timeout(const Duration(seconds: 10)));
    // Turned away, which says nothing about the artist.
    if (answer is Map && answer['error'] != null) throw const FormatException('JioSaavn answered with an error');
    return answer;
  }

  /// Everything is asked anew next time, for a reload.
  void forget() => _known.clear();

  /// The profile of the artist with JioSaavn's number [id], else of the one
  /// called exactly [name]. Null when there is none or it can't be asked.
  Future<SaavnProfile?> of(String name, {String? id}) => lookUp(name, id: id).then<SaavnProfile?>((p) => p, onError: (Object _) => null);

  /// As [of], but failing when JioSaavn can't be asked.
  Future<SaavnProfile?> lookUp(String name, {String? id}) {
    final number = id != null && RegExp(r'^\d+$').hasMatch(id) ? id : null;
    final key = number ?? _plain(name);
    if (_known.length >= 50) _known.remove(_known.keys.first);
    return _known[key] ??= _load(name, number).then<SaavnProfile?>((p) => p, onError: (Object e, StackTrace at) {
      _known.remove(key);
      return Future<SaavnProfile?>.error(e, at);
    });
  }

  Future<SaavnProfile?> _load(String name, String? id) async {
    if (id == null) {
      final found = await _call({'__call': 'search.getArtistResults', 'q': name, 'n': '10', 'p': '1'});
      final hits = found is Map ? found['results'] : null;
      final hit = (hits as List? ?? const []).whereType<Map>().where((a) => _plain(_text(a['name'])) == _plain(name)).firstOrNull;
      id = hit?['id']?.toString();
      if (id == null) return null;
    }
    final page = await _call({'__call': 'artist.getArtistPageDetails', 'artistId': id});
    return page is Map ? parse(page) : null;
  }

  static SaavnProfile parse(Map<dynamic, dynamic> page) {
    // The biography comes as a list of parts, written into a string.
    var parts = page['bio'];
    if (parts is String && parts.trim().startsWith('[')) {
      try {
        parts = jsonDecode(parts);
      } on FormatException {
        parts = null;
      }
    }
    final about = parts is List
        ? [
            for (final part in parts.whereType<Map>()) _text(part['text']),
          ].where((t) => t.isNotEmpty).join('\n\n')
        : '';
    final similar = <OnlineResult>[];
    for (final a in (page['similarArtists'] as List? ?? const []).whereType<Map>().take(12)) {
      final name = _text(a['name']);
      final link = Uri.tryParse('${a['perma_url'] ?? ''}');
      if (name.isEmpty || link == null || link.host != 'www.jiosaavn.com' || link.pathSegments.isEmpty) continue;
      final picture = '${a['image_url'] ?? ''}';
      similar.add(OnlineResult(
        title: name,
        subtitle: 'Artist',
        kind: ResultKind.artist,
        artUrl: picture.startsWith('https://') ? picture.replaceFirst(RegExp(r'\d+x\d+'), '500x500') : null,
        collectionId: link.pathSegments.last,
        catalogId: a['id']?.toString(),
        pageUrl: '$link',
      ));
    }
    return (
      followers: int.tryParse('${page['follower_count'] ?? ''}'),
      about: about.isEmpty ? null : about,
      similar: similar,
      links: [
        for (final (label, key) in const [('Wikipedia', 'wiki'), ('Facebook', 'fb'), ('Twitter', 'twitter')])
          if (Uri.tryParse('${page[key] ?? ''}') case final uri? when (uri.isScheme('http') || uri.isScheme('https')) && uri.host.contains('.'))
            (label: label, url: '$uri'),
      ],
    );
  }

  static String _text(Object? v) => v is String ? v.replaceAll('&amp;', '&').replaceAll('&#039;', "'").replaceAll('&quot;', '"').trim() : '';

  static String _plain(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
}
