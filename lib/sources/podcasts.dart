import 'dart:convert';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';

import '../core/track.dart';
import 'archive.dart';
import 'source.dart';

/// A podcast: where to find it and how to show it.
class PodcastShow {
  const PodcastShow({
    required this.feedUrl,
    required this.title,
    this.author = '',
    this.artUrl,
    this.description = '',
    this.funding,
  });

  /// Where the show asks for support, when its feed says.
  final ({String url, String label})? funding;

  /// The show's RSS feed; also what identifies it.
  final String feedUrl;
  final String title;
  final String author;
  final String? artUrl;
  final String description;

  Map<String, dynamic> toJson() => {
    'feedUrl': feedUrl,
    'title': title,
    if (author.isNotEmpty) 'author': author,
    if (artUrl != null) 'artUrl': artUrl,
  };

  /// A show from a saved file or another device; null when it isn't usable.
  static PodcastShow? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final feed = PodcastSource.webUrl(raw['feedUrl']);
    final title = raw['title'];
    if (feed == null || title is! String || title.trim().isEmpty) return null;
    return PodcastShow(
      feedUrl: feed,
      title: _clip(title, 200),
      author: raw['author'] is String ? _clip(raw['author'] as String, 200) : '',
      artUrl: PodcastSource.webUrl(raw['artUrl']),
    );
  }
}

/// One episode of a show.
class PodcastEpisode {
  const PodcastEpisode({
    required this.id,
    required this.title,
    required this.audioUrl,
    required this.show,
    this.description = '',
    this.published,
    this.duration,
    this.extension,
    this.artUrl,
    this.track,
    this.page,
    this.season,
    this.number,
    this.chaptersUrl,
    this.transcript,
    this.people = const [],
  });

  final int? season;
  final int? number;
  final String? chaptersUrl;
  final ({String url, String type})? transcript;
  final List<({String name, String role})> people;

  /// "S2 E14", as far as the feed numbers it.
  String get numbering => [if (season != null) 'S$season', if (number != null) 'E$number'].join(' ');

  /// Set when the episode is a song of another source (an archive.org file):
  /// it is played and remembered as that.
  final Track? track;

  /// The episode's own web page, when its feed gives one.
  final String? page;

  final String id;
  final String title;
  final String description;
  final DateTime? published;
  final Duration? duration;
  final String audioUrl;
  final String? extension;
  final String? artUrl;
  final PodcastShow show;

  Track toTrack() => track ?? Track(
    id: id,
    title: title,
    artist: show.title,
    album: show.title,
    origin: TrackOrigin.podcast,
    artUrl: artUrl ?? show.artUrl,
    duration: duration,
    uri: audioUrl,
    albumId: show.feedUrl,
    downloadExtension: extension,
    addedAt: published,
  );
}

class PodcastFeed {
  const PodcastFeed(this.show, this.episodes);

  /// This feed with [art] as the show's picture: the one the show was opened
  /// with, normally from Apple's directory. Feeds often name pictures that no
  /// longer exist. A single episode's own picture doesn't count.
  PodcastFeed preferArt(String? art) {
    if (art == null || art == show.artUrl || episodes.any((e) => e.artUrl == art)) return this;
    final better = PodcastShow(
      feedUrl: show.feedUrl,
      title: show.title,
      author: show.author,
      artUrl: art,
      description: show.description,
      funding: show.funding,
    );
    return PodcastFeed(better, [
      for (final e in episodes)
        PodcastEpisode(
          id: e.id,
          title: e.title,
          description: e.description,
          published: e.published,
          duration: e.duration,
          audioUrl: e.audioUrl,
          extension: e.extension,
          artUrl: e.artUrl == show.artUrl ? null : e.artUrl,
          track: e.track,
          page: e.page,
          season: e.season,
          number: e.number,
          chaptersUrl: e.chaptersUrl,
          transcript: e.transcript,
          people: e.people,
          show: better,
        ),
    ]);
  }
  final PodcastShow show;

  /// Newest first, as feeds list them.
  final List<PodcastEpisode> episodes;
}

/// Podcasts: finding shows in Apple's free podcast directory, and reading
/// each show's own RSS feed for its episodes. Nothing here needs an account.
class PodcastSource {
  static const _searchApi = 'https://itunes.apple.com/search';

  /// Most recent episodes kept from a feed; some have thousands.
  static const maxEpisodes = 300;

  /// Read from a feed before the newest are picked: an oldest-first feed
  /// lists its newest last.
  static const maxParsed = 5000;
  static const _maxFeedBytes = 20 * 1024 * 1024;

  final _popular = <String, Future<List<PodcastShow>>>{};

  /// Apple's podcast charts for [country] (two letters), for Discover.
  Future<List<PodcastShow>> popular(String country) {
    final cached = _popular[country];
    if (cached != null) return cached;
    final result = _charts(country);
    _popular[country] = result;
    result.then<void>((_) {}, onError: (_) {
      _popular.remove(country);
    });
    return result;
  }

  Future<List<PodcastShow>> _charts(String country) async {
    final chart = await getText(Uri.parse('https://rss.marketingtools.apple.com/api/v2/$country/podcasts/top/25/podcasts.json'));
    final ids = parseChart(chart);
    if (ids.isEmpty) return const [];
    // The charts have no feed addresses; one lookup gets them all.
    final lookup = await getText(Uri.parse('https://itunes.apple.com/lookup').replace(queryParameters: {'id': ids.join(',')}));
    return parseSearch(lookup);
  }

  /// The show ids of a chart, in chart order.
  static List<String> parseChart(String body) {
    try {
      final json = jsonDecode(body);
      final feed = json is Map ? json['feed'] : null;
      final results = feed is Map ? feed['results'] : null;
      if (results is! List) return const [];
      return [
        for (final r in results)
          if (r is Map)
            if (r['id'] case final String id when RegExp(r'^\d{1,20}$').hasMatch(id)) id,
      ];
    } on FormatException {
      return const [];
    }
  }

  // The same search is shown in All and under its own chip.
  final _searches = <String, Future<List<PodcastShow>>>{};

  /// Drops the remembered searches, so a reload asks again.
  void forgetSearches() => _searches.clear();

  Future<List<PodcastShow>> search(String query) {
    final cached = _searches[query];
    if (cached != null) return cached;
    if (_searches.length >= 20) _searches.remove(_searches.keys.first);
    final result = _search(query);
    _searches[query] = result;
    // A failed search is asked again next time.
    result.then<void>((_) {}, onError: (_) {
      _searches.remove(query);
    });
    return result;
  }

  /// Whether fyyd.de is asked too when Apple finds nothing or can't be reached.
  bool get otherDirectories => _otherDirectories;
  set otherDirectories(bool v) {
    // What was found with the other answer no longer stands.
    if (v != _otherDirectories) _searches.clear();
    _otherDirectories = v;
  }

  bool _otherDirectories = true;

  Future<List<PodcastShow>> _search(String query) async {
    final uri = Uri.parse(_searchApi).replace(
      queryParameters: {'media': 'podcast', 'entity': 'podcast', 'limit': '25', 'term': query},
    );
    Object? failure;
    try {
      final shows = parseSearch(await getText(uri));
      if (shows.isNotEmpty || !otherDirectories) return shows;
    } catch (error) {
      if (!otherDirectories) rethrow;
      failure = error;
    }
    try {
      final shows = parseFyyd(await getText(Uri.https('api.fyyd.de', '/0.2/search/podcast', {'title': query})));
      if (shows.isNotEmpty || failure == null) return shows;
    } catch (_) {
      // Both are down: Apple's error is the one to show.
      if (failure == null) rethrow;
    }
    throw failure;
  }

  /// The shows in an answer from fyyd.de, a free podcast directory.
  static List<PodcastShow> parseFyyd(String body) {
    final Object? json;
    try {
      json = jsonDecode(body);
    } on FormatException {
      return const [];
    }
    final data = json is Map ? json['data'] : null;
    if (data is! List) return const [];
    final seen = <String>{};
    return [
      for (final r in data.take(25))
        if (r is Map)
          if (webUrl(r['xmlURL']) case final feed? when seen.add(feed))
            if (r['title'] case final String name when name.trim().isNotEmpty)
              PodcastShow(
                feedUrl: feed,
                title: _clip(name, 200),
                author: r['author'] is String ? _clip(r['author'] as String, 200) : '',
                artUrl: webUrl(r['imgURL'] ?? r['layoutImageURL']),
                description: r['description'] is String ? _clip(r['description'] as String, 1000) : '',
              ),
    ];
  }

  /// An archive.org item in the Podcasts collection, which has no feed of its
  /// own with all its files: the show is made from the item.
  Future<PodcastFeed> _archiveShow(String item, String feedUrl) async {
    final (meta, tracks) = await ArchiveSource().show(item);
    if (tracks.isEmpty) throw const FormatException('This isn’t a podcast feed');
    String said(String key) => switch (meta[key]) {
          final List<dynamic> all => all.join(', '),
          final one => one?.toString() ?? '',
        };
    final show = PodcastShow(
      feedUrl: feedUrl,
      title: _clip(said('title').isEmpty ? item : said('title'), 200),
      author: _clip(said('creator'), 200),
      artUrl: 'https://archive.org/services/img/$item',
      description: _clip(_plain(said('description')), 2000),
    );
    return PodcastFeed(show, [
      for (final t in tracks.take(maxEpisodes))
        PodcastEpisode(
          id: t.id,
          title: t.title,
          audioUrl: t.uri!,
          duration: t.duration,
          extension: t.downloadExtension,
          track: t,
          show: show,
        ),
    ]);
  }

  Future<PodcastFeed> feed(String feedUrl) async {
    if (ArchiveSource.itemOfPage(feedUrl) case final item?) return _archiveShow(item, feedUrl);
    final uri = Uri.parse(feedUrl);
    final res = await httpClient.bufferedRequest(
      'GET',
      uri,
      headers: {'User-Agent': userAgent, 'Accept': 'application/rss+xml, application/xml, text/xml, */*'},
      timeout: const Duration(seconds: 40),
    );
    if (res.statusCode != 200) throw Exception('${uri.host} returned HTTP ${res.statusCode}');
    if (res.bodyBytes.length > _maxFeedBytes) throw const FormatException('This feed is too large');
    final body = decodeFeed(res.bodyBytes, res.headers['content-type']);
    final feed = await Isolate.run(() => parseFeed(body, feedUrl));
    if (feed == null) throw const FormatException('This isn’t a podcast feed');
    return feed;
  }

  /// The text of a feed: UTF-8, or an old one in the Latin alphabet of
  /// Windows when it says so.
  static String decodeFeed(List<int> bytes, [String? contentType]) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      final start = latin1.decode(bytes.take(200).toList());
      if (!RegExp('iso-8859-1\\b|windows-1252|latin1', caseSensitive: false).hasMatch('$contentType $start')) {
        return utf8.decode(bytes, allowMalformed: true);
      }
      const high = '€\u0081‚ƒ„…†‡ˆ‰Š‹Œ\u008dŽ\u008f\u0090‘’“”•–—˜™š›œ\u009džŸ';
      return String.fromCharCodes([for (final b in bytes) b >= 0x80 && b < 0xa0 ? high.codeUnitAt(b - 0x80) : b]);
    }
  }

  static List<PodcastShow> parseSearch(String body) {
    final Object? json;
    try {
      json = jsonDecode(body);
    } on FormatException {
      return const [];
    }
    final results = json is Map ? json['results'] : null;
    if (results is! List) return const [];
    final seen = <String>{};
    return [
      for (final r in results)
        if (r is Map)
          if (webUrl(r['feedUrl']) case final feed? when seen.add(feed))
            if (r['collectionName'] case final String name when name.trim().isNotEmpty)
              PodcastShow(
                feedUrl: feed,
                title: _clip(name, 200),
                author: r['artistName'] is String ? _clip(r['artistName'] as String, 200) : '',
                artUrl: webUrl(r['artworkUrl600'] ?? r['artworkUrl100']),
              ),
    ];
  }

  /// Reads an RSS feed. Everything in it is untrusted: only web addresses are
  /// kept, text is clipped, and a feed with no playable episodes gives null.
  static PodcastFeed? parseFeed(String body, String feedUrl) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(body);
    } on XmlException {
      return null;
    }
    final channel = doc.rootElement.childElements.where((e) => e.name.local == 'channel').firstOrNull;
    if (channel == null) return null;
    final title = _text(channel, 'title');
    if (title.isEmpty) return null;
    final show = PodcastShow(
      feedUrl: feedUrl,
      title: _clip(title, 200),
      author: _clip(_text(channel, 'itunes:author'), 200),
      artUrl: webUrl(_imageOf(channel)),
      description: _clip(_plain(_text(channel, 'description')), 2000),
      funding: _funding(channel),
    );
    final people = _people(channel);
    final episodes = <PodcastEpisode>[];
    for (final item in channel.childElements.where((e) => e.name.local == 'item')) {
      if (episodes.length >= maxParsed) break;
      final enclosure = item.childElements.where((e) => e.name.local == 'enclosure').firstOrNull;
      final audio = webUrl(enclosure?.getAttribute('url'));
      final type = enclosure?.getAttribute('type') ?? '';
      if (audio == null || (type.isNotEmpty && !type.startsWith('audio') && !type.startsWith('video'))) continue;
      final epTitle = _text(item, 'title');
      if (epTitle.isEmpty) continue;
      final guid = _text(item, 'guid');
      episodes.add(
        PodcastEpisode(
          id: episodeId(feedUrl, guid.isEmpty ? audio : guid),
          title: _clip(epTitle, 300),
          description: _clip(_plain(_text(item, 'description').isEmpty ? _text(item, 'itunes:summary') : _text(item, 'description')), 4000),
          published: _date(_text(item, 'pubDate')),
          duration: parseDuration(_text(item, 'itunes:duration')),
          audioUrl: audio,
          extension: _extension(audio, type),
          artUrl: webUrl(_imageOf(item)),
          page: webUrl(_text(item, 'link')),
          season: _count(_text(item, 'itunes:season')),
          number: _count(_text(item, 'itunes:episode')),
          chaptersUrl: webUrl(item.childElements.where((e) => e.name.qualified == 'podcast:chapters').firstOrNull?.getAttribute('url')),
          transcript: _transcript(item),
          // An episode that names nobody has the show's usual people.
          people: _people(item).isEmpty ? people : _people(item),
          show: show,
        ),
      );
    }
    if (episodes.isEmpty) return null;
    // With dates on all of them, the newest come first whatever the feed's order.
    if (episodes.every((e) => e.published != null)) {
      final indexed = episodes.indexed.toList()
        ..sort((a, b) {
          final byDate = b.$2.published!.compareTo(a.$2.published!);
          return byDate != 0 ? byDate : a.$1.compareTo(b.$1);
        });
      episodes
        ..clear()
        ..addAll(indexed.map((e) => e.$2));
    }
    if (episodes.length > maxEpisodes) episodes.removeRange(maxEpisodes, episodes.length);
    return PodcastFeed(show, episodes);
  }

  static int? _count(String text) {
    final n = int.tryParse(text.trim());
    return n == null || n < 1 || n > 100000 ? null : n;
  }

  static ({String url, String label})? _funding(XmlElement channel) {
    for (final e in channel.childElements.where((e) => e.name.qualified == 'podcast:funding')) {
      if (webUrl(e.getAttribute('url')) case final url?) return (url: url, label: _clip(e.innerText, 60));
    }
    return null;
  }

  static List<({String name, String role})> _people(XmlElement e) => [
    for (final p in e.childElements.where((c) => c.name.qualified == 'podcast:person').take(20))
      if (p.innerText.trim().isNotEmpty) (name: _clip(p.innerText, 100), role: _clip(p.getAttribute('role') ?? 'host', 40).toLowerCase()),
  ];

  /// The transcript that reads best: one with times before plain text.
  static ({String url, String type})? _transcript(XmlElement item) {
    const order = ['text/vtt', 'application/srt', 'application/x-subrip', 'application/json', 'text/plain', 'text/html'];
    ({String url, String type})? best;
    for (final e in item.childElements.where((e) => e.name.qualified == 'podcast:transcript')) {
      final url = webUrl(e.getAttribute('url'));
      final type = (e.getAttribute('type') ?? '').toLowerCase();
      if (url == null || !order.contains(type)) continue;
      if (best == null || order.indexOf(type) < order.indexOf(best.type)) best = (url: url, type: type);
    }
    return best;
  }

  /// The chapters of an episode, from the file its feed names.
  static List<({Duration at, String title})> parseChapters(String body) {
    try {
      final json = jsonDecode(body);
      final chapters = json is Map ? json['chapters'] : null;
      if (chapters is! List) return const [];
      return [
        for (final c in chapters.whereType<Map>().take(500))
          // "toc": false marks pictures and links that aren't chapters.
          if (c['toc'] != false)
            if (c['startTime'] case final num at when at >= 0)
              if (c['title'] case final String title when title.trim().isNotEmpty) (at: Duration(milliseconds: (at * 1000).round()), title: _clip(title, 200)),
      ]..sort((a, b) => a.at.compareTo(b.at));
    } on FormatException {
      return const [];
    }
  }

  /// A transcript as lines, with their times where the file has them.
  static List<({Duration? at, String text})> parseTranscript(String body, String type) {
    if (type == 'application/json') {
      try {
        final json = jsonDecode(body);
        final segments = json is Map ? json['segments'] : null;
        if (segments is! List) return const [];
        return [
          for (final s in segments.whereType<Map>().take(20000))
            if ('${s['body'] ?? ''}'.trim().isNotEmpty)
              (at: s['startTime'] is num ? Duration(milliseconds: ((s['startTime'] as num) * 1000).round()) : null, text: '${s['body']}'.trim()),
        ];
      } on FormatException {
        return const [];
      }
    }
    if (type == 'text/vtt' || type.contains('srt') || type.contains('subrip')) {
      final time = RegExp(r'^\s*(?:(\d{1,2}):)?(\d{1,2}):(\d{2})[.,](\d{1,3})\s*-->');
      final out = <({Duration? at, String text})>[];
      for (final block in body.replaceAll('\r', '').split(RegExp(r'\n\s*\n')).take(20000)) {
        final lines = block.split('\n');
        final i = lines.indexWhere(time.hasMatch);
        if (i < 0) continue;
        final m = time.firstMatch(lines[i])!;
        final text = _plain(lines.sublist(i + 1).join(' ')).trim();
        if (text.isEmpty) continue;
        out.add((
          at: Duration(hours: int.parse(m[1] ?? '0'), minutes: int.parse(m[2]!), seconds: int.parse(m[3]!), milliseconds: int.parse(m[4]!.padRight(3, '0'))),
          text: text,
        ));
      }
      return out;
    }
    final plain = type == 'text/html' ? _plain(body.replaceAll(RegExp(r'<(script|style)[^>]*>.*?</\1>', dotAll: true, caseSensitive: false), '')) : body;
    return [
      for (final line in const LineSplitter().convert(plain).take(20000))
        if (line.trim().isNotEmpty) (at: null, text: line.trim()),
    ];
  }

  /// The transcript of [episode], if its feed has one.
  Future<List<({Duration? at, String text})>> transcriptOf(Track episode) async {
    final url = episode.showFeed;
    if (url == null) return const [];
    final found = (await feed(url)).episodes.where((e) => e.id == episode.id).firstOrNull?.transcript;
    return found == null ? const [] : parseTranscript(await file(found.url), found.type);
  }

  /// The text of an episode's chapter or transcript file.
  Future<String> file(String url) async {
    final res = await httpClient.bufferedRequest('GET', Uri.parse(url), headers: {'User-Agent': userAgent}, timeout: const Duration(seconds: 30));
    if (res.statusCode != 200) throw Exception('${Uri.parse(url).host} returned HTTP ${res.statusCode}');
    if (res.bodyBytes.length > 5 * 1024 * 1024) throw const FormatException('This file is too large');
    return utf8.decode(res.bodyBytes, allowMalformed: true);
  }

  /// The id an episode gets: the same one every time for the same feed and
  /// guid, so where you stopped is remembered.
  static String episodeId(String feedUrl, String guid) =>
      'pod:${sha256.convert(utf8.encode('$feedUrl\n$guid')).toString().substring(0, 24)}';

  /// iTunes durations are seconds, MM:SS or HH:MM:SS.
  static Duration? parseDuration(String text) {
    final parts = text.trim().split(':');
    if (parts.isEmpty || parts.length > 3) return null;
    var seconds = 0.0;
    for (final part in parts) {
      final n = double.tryParse(part);
      if (n == null || !n.isFinite || n < 0) return null;
      seconds = seconds * 60 + n;
    }
    return seconds <= 0 || seconds > 48 * 3600 ? null : Duration(seconds: seconds.round());
  }

  /// An http(s) address, or null. Feeds are written by strangers.
  static String? webUrl(Object? value) {
    if (value is! String || value.length > 2000) return null;
    final uri = Uri.tryParse(value.trim());
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return null;
    return uri.scheme == 'http' || uri.scheme == 'https' ? uri.toString() : null;
  }
}

String _text(XmlElement parent, String name) {
  for (final e in parent.childElements) {
    if (e.name.qualified == name) return e.innerText.trim();
  }
  return '';
}

String? _imageOf(XmlElement e) {
  for (final c in e.childElements) {
    if (c.name.qualified == 'itunes:image') return c.getAttribute('href');
  }
  for (final c in e.childElements) {
    if (c.name.local == 'image') {
      final url = _text(c, 'url');
      if (url.isNotEmpty) return url;
    }
  }
  return null;
}

String _clip(String s, int max) => s.length <= max ? s.trim() : '${String.fromCharCodes(s.runes.take(max)).trim()}…';

/// Episode notes are HTML; show them as text.
String _plain(String text) {
  final signs = <String, String>{};
  return text
      .replaceAll(RegExp(r'<br\s*/?>|</p>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]*>'), '')
      // Each one by itself: as a page, "a < b" would lose its end.
      .replaceAllMapped(RegExp(r'&(?:#\d+|#[xX][0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]*);'), (m) => signs[m[0]!] ??= html.parseFragment(m[0]!).text ?? m[0]!)
      .replaceAll('\u00a0', ' ')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

const _months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

/// RFC 822 dates as feeds write them ("Tue, 03 Jun 2025 08:00:00 +0000").
DateTime? _date(String text) {
  final m = RegExp(r'(\d{1,2})\s+([A-Za-z]{3})[a-z]*\s+(\d{4})(?:\s+(\d{1,2}):(\d{2})(?::(\d{2}))?(?:\s*([+-])(\d{2}):?(\d{2}))?)?').firstMatch(text);
  if (m == null) return DateTime.tryParse(text)?.toUtc();
  final month = _months.indexOf(m[2]!.toLowerCase()) + 1;
  if (month == 0) return null;
  final offset = Duration(hours: int.parse(m[8] ?? '0'), minutes: int.parse(m[9] ?? '0'));
  final written = DateTime.utc(
    int.parse(m[3]!),
    month,
    int.parse(m[1]!),
    int.tryParse(m[4] ?? '') ?? 0,
    int.tryParse(m[5] ?? '') ?? 0,
    int.tryParse(m[6] ?? '') ?? 0,
  );
  return m[7] == '-' ? written.add(offset) : written.subtract(offset);
}

String? _extension(String url, String type) {
  final fromType = switch (type.toLowerCase()) {
    'audio/mpeg' || 'audio/mp3' => 'mp3',
    'audio/mp4' || 'audio/x-m4a' || 'audio/aac' => 'm4a',
    'audio/ogg' || 'audio/opus' => 'ogg',
    'audio/wav' || 'audio/x-wav' => 'wav',
    _ => null,
  };
  if (fromType != null) return fromType;
  final ext = RegExp(r'\.([a-zA-Z0-9]{2,4})$').firstMatch(Uri.parse(url).path)?.group(1)?.toLowerCase();
  return ext;
}
