import 'dart:convert';
import 'dart:io';

import '../core/errors.dart';
import '../core/names.dart';
import '../sources/source.dart';
import 'recent_item.dart';
import 'snapshot_writer.dart';

/// What one source's artist page said, as it was loaded.
class ArtistFacts {
  const ArtistFacts({this.merch, this.support, this.about, this.counts = const {}, this.monthly, this.links = const [], this.members = const [], this.fans = const []});

  final String? merch, support, about, monthly;

  /// Follower counts, by who counted: the source, or 'deezer'.
  final Map<String, int> counts;
  final List<({String label, String url})> links;
  final List<BandMember> members;
  final List<OnlineResult> fans;

  /// These, with what [newer] knows in place of them. Something it doesn't
  /// have stays: pages drop parts they couldn't load.
  ArtistFacts plus(ArtistFacts newer) => ArtistFacts(
        merch: newer.merch ?? merch,
        support: newer.support ?? support,
        about: newer.about ?? about,
        counts: {...counts, ...newer.counts},
        monthly: newer.monthly ?? monthly,
        links: newer.links.isEmpty ? links : newer.links,
        members: newer.members.isEmpty ? members : newer.members,
        fans: newer.fans.isEmpty ? fans : newer.fans,
      );

  bool get isEmpty => merch == null && support == null && about == null && counts.isEmpty && monthly == null && links.isEmpty && members.isEmpty && fans.isEmpty;

  Map<String, dynamic> toJson(String source) => {
        'merch': ?merch,
        'support': ?support,
        'about': ?about,
        if (counts.isNotEmpty) 'counts': counts,
        'monthly': ?monthly,
        if (links.isNotEmpty) 'links': [for (final l in links) [l.label, l.url]],
        if (members.isNotEmpty)
          'members': [
            for (final m in members)
              {
                'group': m.group,
                'name': m.name,
                'years': m.years,
                'picture': ?m.picture,
                if (m.artist case final a?) 'artist': RecentItem.page(source, a).encode(),
              },
          ],
        if (fans.isNotEmpty) 'fans': [for (final f in fans) RecentItem.page(source, f).encode()],
      };

  static ArtistFacts fromJson(Map<String, dynamic> j) => ArtistFacts(
        merch: j['merch'] as String?,
        support: j['support'] as String?,
        about: j['about'] as String?,
        counts: (j['counts'] as Map?)?.cast<String, int>() ?? const {},
        monthly: j['monthly'] as String?,
        links: [for (final l in j['links'] as List? ?? const []) (label: (l as List)[0] as String, url: l[1] as String)],
        members: [
          for (final m in (j['members'] as List? ?? const []).cast<Map<String, dynamic>>())
            (
              group: m['group'] as String,
              name: m['name'] as String,
              years: m['years'] as String,
              picture: m['picture'] as String?,
              artist: m['artist'] is String ? RecentItem.decode(m['artist'] as String)?.result : null,
            ),
        ],
        fans: [for (final f in j['fans'] as List? ?? const []) ?RecentItem.decode(f as String)?.result],
      );
}

/// An artist's numbers as last looked up in full, kept so they aren't asked
/// for again.
class ArtistTally {
  const ArtistTally({required this.asked, this.counts = const {}, this.monthly, this.subscribers});

  /// What was asked: a source switched on since needs asking.
  final Set<String> asked;
  final Map<String, int> counts;
  final String? monthly, subscribers;

  Map<String, dynamic> toJson() => {
        'asked': [...asked],
        if (counts.isNotEmpty) 'counts': counts,
        'monthly': ?monthly,
        'subscribers': ?subscribers,
      };

  static ArtistTally fromJson(Map<String, dynamic> j) => ArtistTally(
        asked: {...(j['asked'] as List).cast<String>()},
        counts: (j['counts'] as Map?)?.cast<String, int>() ?? const {},
        monthly: j['monthly'] as String?,
        subscribers: j['subscribers'] as String?,
      );
}

/// One artist as seen on one or more sources.
class _Artist {
  _Artist(this.name);
  final String name;
  int seen = 0;
  ArtistTally? tally;

  /// Their songs and releases, to tell them from others of the same name.
  final titles = <String>{};

  /// By source id: the page there, and what it said.
  final pages = <String, ({OnlineResult page, ArtistFacts facts})>{};

  Map<String, dynamic> toJson() => {
        'name': name,
        'seen': seen,
        'tally': ?tally?.toJson(),
        'titles': [...titles],
        'pages': {
          for (final e in pages.entries) e.key: {'page': RecentItem.page(e.key, e.value.page).encode(), 'facts': e.value.facts.toJson(e.key)},
        },
      };

  static _Artist? fromJson(Object? json) {
    try {
      final j = json as Map<String, dynamic>;
      final artist = _Artist(j['name'] as String)
        ..seen = j['seen'] as int
        ..titles.addAll((j['titles'] as List).cast<String>())
        ..tally = j['tally'] is Map ? ArtistTally.fromJson((j['tally'] as Map).cast()) : null;
      for (final MapEntry(:key, :value) in (j['pages'] as Map<String, dynamic>).entries) {
        final page = RecentItem.decode((value as Map)['page'] as String)?.result;
        if (page != null) artist.pages[key] = (page: page, facts: ArtistFacts.fromJson((value['facts'] as Map).cast()));
      }
      return artist;
    } catch (_) {
      return null;
    }
  }
}

/// What other sources' pages told about the artist you are looking at.
class CarriedFacts {
  const CarriedFacts({this.merch, this.support, this.about, this.aboutFrom, this.monthly, this.links = const [], this.members = const [], this.counts = const {}, this.fans = const [], this.fansFrom, this.memberOf = const []});

  final String? merch, support, about, aboutFrom, monthly;
  final List<({String label, String url})> links;
  final List<BandMember> members;

  /// Every count remembered for this artist, this page's own too: what has
  /// just loaded goes over it.
  final Map<String, int> counts;

  /// Similar artists, and the source whose pages they open on.
  final List<OnlineResult> fans;
  final String? fansFrom;

  /// Bands this artist is listed in, each with the page that lists them.
  final List<({String source, OnlineResult page})> memberOf;
}

/// Remembers what artist pages say, so one source's page can show what
/// another's told. Nothing is looked up for it: only what a page loaded anyway.
/// Kept on this device, and in backups.
class ArtistMemory {
  ArtistMemory(this._file);

  /// Set once the app has started; null in tests that don't use it.
  static ArtistMemory? shared;

  final File? _file;
  final _writer = SnapshotWriter();
  final _artists = <_Artist>[];

  /// The setting: off, nothing new is kept and nothing is shown.
  bool enabled = true;

  static const _mostArtists = 600;
  static const _mostTitles = 300;

  /// Titles too many artists have to tell them apart.
  static const _anyones = {'intro', 'outro', 'interlude', 'untitled', 'live', 'demo', 'ep', 'singles', 'greatest hits', 'the best of', 'best of'};

  static Set<String> _plain(Iterable<String> titles) => {
        for (final t in titles) normalizeName(t),
      }..removeWhere((t) => t.isEmpty || _anyones.contains(t));

  static String _pageId(OnlineResult page) => page.collectionId ?? page.pageUrl ?? normalizeName(page.title);

  /// The same artist: that very page, or one of this name with a song or
  /// release in common.
  List<_Artist> _find(String source, OnlineResult page, Set<String> titles) {
    final name = normalizeName(page.title), id = _pageId(page);
    return [
      for (final a in _artists)
        if (a.name == name && (a.pages[source] != null && _pageId(a.pages[source]!.page) == id || a.titles.any(titles.contains))) a,
    ];
  }

  void note(String source, OnlineResult page, Iterable<String> titles, ArtistFacts facts, {DateTime? now}) {
    if (!enabled) return;
    final songs = _plain(titles);
    final found = _find(source, page, songs);
    // With neither songs nor anything to say there is nothing to match it by.
    if (found.isEmpty && (normalizeName(page.title).isEmpty || facts.isEmpty && songs.isEmpty)) return;
    final artist = found.firstOrNull ?? _Artist(normalizeName(page.title));
    if (found.isEmpty) _artists.add(artist);
    final before = found.firstOrNull == null ? null : jsonEncode(artist.toJson()..remove('seen'));
    // Pages told apart until now turn out to be one artist's.
    for (final other in found.skip(1)) {
      artist.tally ??= other.tally;
      artist.titles.addAll(other.titles);
      for (final e in other.pages.entries) {
        artist.pages.putIfAbsent(e.key, () => e.value);
      }
      _artists.remove(other);
    }
    artist.titles.addAll(songs.take(_mostTitles - artist.titles.length > 0 ? _mostTitles - artist.titles.length : 0));
    // Another page of this source by the same name replaces the old one whole.
    final had = artist.pages[source];
    // One only known from a fallback ([noteFallback]) is this very page now.
    final same = had != null && (_pageId(had.page) == _pageId(page) || had.page.collectionId == null && had.page.pageUrl == null);
    artist.pages[source] = (page: page, facts: same ? had.facts.plus(facts) : facts);
    artist.seen = (now ?? DateTime.now()).millisecondsSinceEpoch;
    if (before != jsonEncode(artist.toJson()..remove('seen'))) _save();
  }

  /// The kept numbers of this artist, if everything in [wanted] was asked.
  ArtistTally? tally(String source, OnlineResult page, Iterable<String> titles, Set<String> wanted) {
    if (!enabled) return null;
    return [for (final a in _find(source, page, _plain(titles))) ?a.tally].where((t) => t.asked.containsAll(wanted)).firstOrNull;
  }

  void keepTally(String source, OnlineResult page, Iterable<String> titles, ArtistTally tally) {
    if (!enabled) return;
    note(source, page, titles, const ArtistFacts());
    final artist = _find(source, page, _plain(titles)).firstOrNull;
    if (artist == null) return;
    artist.tally = tally;
    _save();
  }

  /// What [from] told on [source]'s page of an artist, where that page had
  /// nothing of its own: kept as [from]'s. What its own page said stays.
  void noteFallback(String from, String source, OnlineResult page, Iterable<String> titles, ArtistFacts facts) {
    if (!enabled || facts.isEmpty) return;
    final artist = _find(source, page, _plain(titles)).firstOrNull;
    if (artist == null) return;
    final before = jsonEncode(artist.toJson());
    final had = artist.pages[from];
    // Where only fallbacks have spoken for [from], the newest one does.
    final real = had != null && (had.page.collectionId != null || had.page.pageUrl != null);
    artist.pages[from] = (
      page: had?.page ?? OnlineResult(title: page.title, subtitle: '', kind: ResultKind.artist),
      facts: had == null ? facts : real ? facts.plus(had.facts) : had.facts.plus(facts),
    );
    if (before != jsonEncode(artist.toJson())) _save();
  }

  /// What pages other than [source]'s said, the sources in [order] first.
  /// Without a [page], as on your own artist page, every source counts.
  CarriedFacts carried(String name, Iterable<String> titles, {String source = '', OnlineResult? page, List<String> order = const []}) {
    if (!enabled) return const CarriedFacts();
    final songs = _plain(titles);
    final matches = _find(source, page ?? OnlineResult(title: name, subtitle: '', kind: ResultKind.artist), songs);
    int rank(String id) => order.contains(id) ? order.indexOf(id) : order.length;
    final others = [
      for (final a in matches)
        for (final e in a.pages.entries)
          if (e.key != source) e,
    ]..sort((a, b) => rank(a.key).compareTo(rank(b.key)));

    T? first<T>(T? Function(ArtistFacts) of) => [for (final e in others) ?of(e.value.facts)].firstOrNull;
    final links = <String, ({String label, String url})>{};
    for (final e in others) {
      for (final l in e.value.facts.links) {
        links.putIfAbsent(linkKey(l.url), () => l);
      }
    }
    final counts = <String, int>{
      for (final a in matches)
        for (final e in a.pages.values) ...e.facts.counts,
    };
    final fans = others.where((e) => e.value.facts.fans.isNotEmpty).firstOrNull;
    return CarriedFacts(
      merch: first((f) => f.merch),
      support: first((f) => f.support),
      about: first((f) => f.about),
      aboutFrom: others.where((e) => e.value.facts.about != null).firstOrNull?.key,
      monthly: first((f) => f.monthly),
      links: [...links.values],
      members: first((f) => f.members.isEmpty ? null : f.members) ?? const [],
      counts: counts,
      fans: fans?.value.facts.fans ?? const [],
      fansFrom: fans?.key,
      memberOf: _bandsOf(source, page, matches),
    );
  }

  /// Bands that link to this artist's Musify page: the page being looked at,
  /// or one remembered as theirs. By the link, never by the name alone.
  List<({String source, OnlineResult page})> _bandsOf(String source, OnlineResult? page, List<_Artist> matches) {
    String id(String href) => href.split('/').last;
    final own = {
      if (source == 'musify' && page?.collectionId != null) id(page!.collectionId!),
      for (final a in matches)
        if (a.pages['musify']?.page.collectionId case final href?) id(href),
    };
    if (own.isEmpty) return const [];
    return [
      for (final band in _artists)
        for (final e in band.pages.entries)
          if (e.value.facts.members.any((m) => m.artist?.collectionId != null && own.contains(id(m.artist!.collectionId!)))) (source: e.key, page: e.value.page),
    ];
  }

  /// A count as a source writes it ("1.2M", "163K", "12,345"), as a number.
  static int? parseCount(String? text) {
    final match = RegExp(r'^(\d[\d.,]*)\s*([KMB]?)$').firstMatch(text?.trim() ?? '');
    if (match == null) return null;
    final unit = switch (match[2]) { 'K' => 1000, 'M' => 1000000, 'B' => 1000000000, _ => 1 };
    // With a unit the mark is a decimal point, without one it groups digits.
    final number = unit == 1 ? match[1]!.replaceAll(RegExp(r'[.,]'), '') : match[1]!.replaceAll(',', '.');
    final value = double.tryParse(number);
    return value == null ? null : (value * unit).round();
  }

  /// One address written in different ways is one link.
  static String linkKey(String url) => url.toLowerCase().replaceFirst(RegExp(r'^https?://(www\.)?'), '').replaceFirst(RegExp(r'/+$'), '');

  List<Map<String, dynamic>> toBackup() => [for (final a in _artists) a.toJson()];

  /// Adds a backup's artists. What is here already was seen on this device and
  /// stays where both know a page.
  void merge(Object? backup) {
    if (backup is! List) return;
    for (final json in backup) {
      final other = _Artist.fromJson(json);
      if (other == null) continue;
      final mine = _artists.where((a) => a.name == other.name && (a.titles.any(other.titles.contains) || a.pages.entries.any((e) => other.pages[e.key] != null && _pageId(other.pages[e.key]!.page) == _pageId(e.value.page)))).firstOrNull;
      if (mine == null) {
        _artists.add(other);
        continue;
      }
      mine.tally ??= other.tally;
      mine.titles.addAll(other.titles);
      for (final e in other.pages.entries) {
        final had = mine.pages[e.key];
        if (had == null) {
          mine.pages[e.key] = e.value;
        } else if (_pageId(had.page) == _pageId(e.value.page)) {
          // The backup fills what wasn't loaded here; what was stays.
          mine.pages[e.key] = (page: had.page, facts: e.value.facts.plus(had.facts));
        }
      }
    }
    _save();
  }

  /// For leaving the app: what was noted last is on disk.
  Future<void> flush() => _writer.idle;

  Future<void> load() async {
    final file = _file;
    if (file == null || !await file.exists()) return;
    try {
      for (final json in jsonDecode(savedText(await file.readAsString())) as List) {
        if (_Artist.fromJson(json) case final a?) _artists.add(a);
      }
    } catch (e) {
      logError('Could not read the remembered artists', e);
    }
  }

  void _save() {
    if (_artists.length > _mostArtists) {
      _artists.sort((a, b) => b.seen.compareTo(a.seen));
      _artists.removeRange(_mostArtists, _artists.length);
    }
    if (_file case final file?) _writer.saveLatestJson(file, toBackup()).ignore();
  }
}
