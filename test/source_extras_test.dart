import 'package:arion/core/isrc.dart';
import 'package:arion/core/play_counts.dart';
import 'package:arion/core/song_tags.dart';
import 'package:arion/core/told_loudness.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/song_match.dart';
import 'package:arion/services/loudness.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:arion/services/album_details.dart';
import 'package:arion/services/artist_profile.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/sources/bandcamp.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/podcasts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;

class _Fixed implements OnlineSource {
  _Fixed(this.tracks);
  final List<Track> tracks;
  @override
  Future<List<OnlineResult>> search(String query) async =>
      [for (final t in tracks) OnlineResult(title: t.title, subtitle: t.artist, kind: ResultKind.track, track: t)];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('word times are read, and only where they spell the line', () {
    const file = '''
version: '1.0'
lines:
- text: Paper boats go
  start_ms: 1000
  words:
  - text: 'Paper '
    start_ms: 1000
  - text: 'boats '
    start_ms: 1500
  - text: go
    start_ms: 2000
- text: Another line
  start_ms: 3000
  words:
  - text: Something else
    start_ms: 3000
''';
    final lines = Lyrics.parseWords(file);
    expect(lines.map((l) => l.text), ['Paper boats go', 'Another line']);
    expect(lines.first.words.length, 3);
    expect(lines.first.wordAt(const Duration(milliseconds: 500)), -1);
    expect(lines.first.wordAt(const Duration(milliseconds: 1600)), 1);
    expect(lines.last.words, isEmpty);
    expect(Lyrics.parseWords('not: [valid'), isEmpty);
    // Lines only, no words: nothing gained over the plain timed text.
    expect(Lyrics.parseWords('lines:\n- text: a b\n  start_ms: 1\n'), isEmpty);
  });

  test('a feed gives numbers, people, chapters, transcript and support', () {
    final feed = PodcastSource.parseFeed('''
<rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" xmlns:podcast="https://podcastindex.org/namespace/1.0">
<channel><title>Made Up Show</title>
<podcast:funding url="https://example.invalid/support">Chip in</podcast:funding>
<podcast:person>Usual Host</podcast:person>
<item><title>One</title><enclosure url="https://example.invalid/1.mp3" type="audio/mpeg"/>
<itunes:season>2</itunes:season><itunes:episode>14</itunes:episode>
<podcast:chapters url="https://example.invalid/c.json" type="application/json+chapters"/>
<podcast:transcript url="https://example.invalid/t.txt" type="text/plain"/>
<podcast:transcript url="https://example.invalid/t.vtt" type="text/vtt"/>
</item></channel></rss>''', 'https://example.invalid/feed')!;
    expect(feed.show.funding, (url: 'https://example.invalid/support', label: 'Chip in'));
    final e = feed.preferArt('https://example.invalid/art.jpg').episodes.single;
    expect(e.numbering, 'S2 E14');
    expect(e.people, [(name: 'Usual Host', role: 'host')]);
    expect(e.chaptersUrl, 'https://example.invalid/c.json');
    expect(e.transcript?.type, 'text/vtt');
  });

  test('chapter and transcript files', () {
    expect(PodcastSource.parseChapters('{"chapters":[{"startTime":60,"title":"Later"},{"startTime":0,"title":"Start"},{"startTime":5,"title":"A picture","toc":false}]}').map((c) => c.title), ['Start', 'Later']);
    final vtt = PodcastSource.parseTranscript('WEBVTT\n\n00:01.500 --> 00:03.000\nHello there\n\n01:00:00.000 --> 01:00:01.000\nBye', 'text/vtt');
    expect(vtt, [(at: const Duration(milliseconds: 1500), text: 'Hello there'), (at: const Duration(hours: 1), text: 'Bye')]);
    final srt = PodcastSource.parseTranscript('1\r\n00:00:02,000 --> 00:00:03,000\r\nOne\r\n', 'application/srt');
    expect(srt.single.at, const Duration(seconds: 2));
    expect(PodcastSource.parseTranscript('<p>Words</p><script>no()</script>', 'text/html'), [(at: null, text: 'Words')]);
    expect(PodcastSource.parseTranscript('{', 'application/json'), isEmpty);
  });

  test('JioSaavn profile', () {
    final p = SaavnProfiles.parse({
      'follower_count': '1200',
      'bio': '[{"text":"First part."},{"text":"Second."}]',
      'wiki': 'http://en.wikipedia.org/wiki/Made_Up',
      'fb': '',
      'similarArtists': [
        {'name': 'Other Band', 'id': '7', 'perma_url': 'https://www.jiosaavn.com/artist/other-band-songs/abc_', 'image_url': 'https://c.example.invalid/x_150x150.jpg'},
        {'name': 'Elsewhere', 'perma_url': 'https://example.invalid/artist/x'},
      ],
    });
    expect(p.followers, 1200);
    expect(p.about, 'First part.\n\nSecond.');
    expect(p.similar.single.collectionId, 'abc_');
    expect(p.similar.single.artUrl, 'https://c.example.invalid/x_500x500.jpg');
    expect(p.links.map((l) => l.label), ['Wikipedia']);
  });

  test('Musify members, about and similar artists, in either language', () {
    final doc = html.parse('''
<h2>Состав группы</h2><h3>Основатели</h3>
<div><a class="artist-chip" href="/artist/ann-example-7"><span class="artist-chip__avatar"><img src="https://img.invalid/ann.jpg"></span><span class="artist-chip__name">Ann Example</span><span class="artist-chip__meta">since 1997</span></a></div>
<ul><li><span>Bo Sample</span><span> — 1998–2014</span></li>
<li><a href="/artist/cy-linked-9">Cy Linked</a><span> — 2001–2002</span></li>
<li><a href="/artist/cy-linked-9">Cy Linked</a><span> — since 2010</span></li>
<li><a href="/artist/cy-linked-9">Cy Linked</a><span> — since 2010</span></li></ul>
<h2>О группе Made Up</h2><div><p>Words about them.</p></div>
<h3>С этим часто слушают</h3><div><a class="artist-chip" title="Near Band" href="/artist/near-band-5"></a></div>''');
    final members = MusifySource.parseMembers(doc);
    // Someone listed once per stint is one member.
    expect([for (final m in members) (m.group, m.name, m.years)], [
      ('Основатели', 'Ann Example', 'since 1997'),
      ('Основатели', 'Bo Sample', '1998–2014'),
      ('Основатели', 'Cy Linked', '2001–2002, since 2010'),
    ]);
    // A picture and a page of their own, where Musify has either.
    expect(members[0].picture, 'https://img.invalid/ann.jpg');
    expect(members[0].artist?.pageUrl, '${MusifySource.base}/artist/ann-example-7');
    expect(members[1].artist, isNull);
    expect(members[2].artist?.collectionId, '/artist/cy-linked-9');
    expect(members[2].picture, isNull);
    expect(MusifySource.parseAbout(doc), 'Words about them.');
    expect(MusifySource.parseSimilar(doc).single.title, 'Near Band');
  });

  test('album lines and Bandcamp bio', () {
    final facts = AlbumDetails.fromBandcamp('<script type="application/ld+json">{"datePublished":"12 Mar 2021 00:00:00 GMT","copyrightNotice":"All Rights Reserved"}</script>');
    expect(facts.released, DateTime(2021, 3, 12));
    expect(facts.copyright, 'All Rights Reserved');
    expect(AlbumDetails.fromSaavn({'more_info': {'release_date': '2024-03-27', 'label': 'Label', 'copyright_text': '© Label'}}).label, 'Label');
    expect(BandcampSource.bioOf('<p id="band-name-location"><span class="location">Town</span></p><p id="bio-text">We play.<span class="peekaboo-link">more</span></p>'), 'Town\n\nWe play.');
  });

  test('codes match one recording, and lengths still count', () {
    Isrcs.remember('a', 'us-abc-12-34567');
    Isrcs.remember('b', 'not a code');
    expect(Isrcs.of('a'), 'USABC1234567');
    expect(Isrcs.of('b'), isNull);
    const long = Duration(minutes: 3);
    expect(Isrcs.same('USABC1234567', 'a', long, long), isTrue);
    expect(Isrcs.same('USABC1234567', 'a', long, const Duration(minutes: 5)), isFalse);
    expect(Isrcs.same(null, 'a', long, long), isFalse);
  });

  test("HiFi's loudness counts until a song is measured", () {
    ToldLoudness.tidal('hifi:1', -6, 1.0);
    ToldLoudness.tidal('hifi:2', 'loud', 1.0);
    expect(ToldLoudness.of('hifi:1'), (lufs: -12.0, peak: 0.0));
    expect(ToldLoudness.of('hifi:2'), isNull);
    expect(LoudnessService.decibels(ToldLoudness.of('hifi:1')), -2.0);
  });

  test('tags are unpacked and ranked', () {
    SongTags.remember('t1', ['Dreampop', SongTags.soundCloud('chill "late night" key:value dreampop')]);
    SongTags.remember('t2', ['chill, rain', ['Chill']]);
    expect(SongTags.of(['t1', 't2']), ['chill', 'Dreampop', 'late night', 'rain']);
    expect(BandcampSource.keywordsOf('<script type="application/ld+json">{"keywords":["ambient","Town"]}</script>'), ['ambient', 'Town']);
  });

  test('other versions, charts and moods are read from their pages', () {
    Map<String, dynamic> runs(String t) => {'runs': [{'text': t}]};
    Map<String, dynamic> card(String id, String title) => {'musicTwoRowItemRenderer': {'title': runs(title), 'navigationEndpoint': {'browseEndpoint': {'browseId': id}}}};
    Map<String, dynamic> shelf(String title, List<Object> items) => {'musicCarouselShelfRenderer': {'header': {'musicCarouselShelfBasicHeaderRenderer': {'title': runs(title)}}, 'contents': items}};
    final album = {'a': [shelf('Other versions', [card('MPREb_1', 'Deluxe')]), shelf('Releases for you', [card('MPREb_2', 'Else')])]};
    expect(YouTubeMusicSource.otherVersionsOf(album).map((r) => r.title), ['Deluxe']);
    final artist = {'musicResponsiveListItemRenderer': {
      'flexColumns': [{'musicResponsiveListItemFlexColumnRenderer': {'text': runs('Somebody')}}],
      'navigationEndpoint': {'browseEndpoint': {'browseId': 'UC123'}},
    }};
    final charts = YouTubeMusicSource.chartsOf({'a': [shelf('Video charts', [card('VLPL1', 'Top')]), shelf('Top artists', [artist]), shelf('Top songs', [card('VLPL2', 'Songs')])]});
    // Arion plays no videos: their shelf is left out.
    expect(charts.map((s) => s.title), ['Top artists', 'Top songs']);
    expect(charts.first.items.single.kind, ResultKind.artist);
    final moods = YouTubeMusicSource.moodsOf({'gridRenderer': {
      'header': {'gridHeaderRenderer': {'title': runs('Genres')}},
      'items': [{'musicNavigationButtonRenderer': {'buttonText': runs('Jazz'), 'clickCommand': {'browseEndpoint': {'params': 'abc'}}}}],
    }});
    expect(moods.single.title, 'Genres');
    expect((moods.single.items.single.title, moods.single.items.single.collectionId), ('Jazz', 'abc'));
  });

  test("among releases of one recording, the wanted album's is taken", () async {
    Isrcs.remember('x:1', 'USABC1234567');
    Isrcs.remember('x:2', 'USABC1234567');
    Track t(String id, String album) => Track(id: id, title: 'Made Up', artist: 'Nobody', album: album, origin: TrackOrigin.hifi, uri: id, duration: const Duration(minutes: 3));
    final source = _Fixed([t('x:1', 'Now Hits 99'), t('x:2', 'First Album')]);
    expect((await findSong('Nobody - Made Up', [source], isrc: 'USABC1234567', album: 'First Album'))?.id, 'x:2');
    expect((await findSong('Nobody - Made Up', [source], isrc: 'USABC1234567', album: 'Elsewhere'))?.id, 'x:1');
  });

  test('play counts are short', () {
    expect([950, 1000, 12345, 999999, 1200000, 3000000000].map(PlayCounts.short), ['950', '1K', '12K', '999K', '1.2M', '3B']);
  });
}
