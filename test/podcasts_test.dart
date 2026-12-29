import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/podcast_library.dart';
import 'package:arion/sources/podcasts.dart';
import 'package:flutter_test/flutter_test.dart';

const _feed = '''<?xml version="1.0"?>
<rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" version="2.0"><channel>
<title>Test Show</title><itunes:author>Someone</itunes:author>
<itunes:image href="https://example.com/a.jpg"/>
<description>&lt;p&gt;Hello &amp;amp; welcome&lt;/p&gt;</description>
<item><title>Ep 2</title><guid>g2</guid><pubDate>Tue, 03 Jun 2025 08:00:00 +0000</pubDate>
<itunes:duration>1:02:03</itunes:duration>
<enclosure url="https://example.com/2.mp3" type="audio/mpeg"/></item>
<item><title>Bad scheme</title><enclosure url="file:///etc/passwd" type="audio/mpeg"/></item>
<item><title>Ep 1</title><enclosure url="https://example.com/1.m4a" type="audio/mp4"/><itunes:duration>90</itunes:duration></item>
</channel></rss>''';

void main() {
  test('switching other directories forgets what was found the other way', () async {
    await HttpOverrides.runZoned(() async {
      final source = PodcastSource();
      final first = source.search('a show')..ignore();
      expect(identical(source.search('a show')..ignore(), first), isTrue);
      source.otherDirectories = false;
      expect(identical(source.search('a show')..ignore(), first), isFalse);
      await pumpEventQueue();
    }, createHttpClient: (_) => throw const SocketException('no network in tests'));
  });

  test('the picture a show was opened with outlasts a feed naming another', () {
    const show = PodcastShow(feedUrl: 'https://example.com/f', title: 'S', artUrl: 'https://example.com/gone.jpg');
    PodcastEpisode episode(String id, String? art) =>
        PodcastEpisode(id: id, title: id, audioUrl: 'https://example.com/$id.mp3', show: show, artUrl: art);
    final feed = PodcastFeed(show, [episode('a', show.artUrl), episode('b', 'https://example.com/own.jpg')]);
    final kept = feed.preferArt('https://example.com/apple.jpg');
    expect(kept.show.artUrl, 'https://example.com/apple.jpg');
    expect(kept.episodes.first.toTrack().artUrl, 'https://example.com/apple.jpg');
    expect(kept.episodes.last.toTrack().artUrl, 'https://example.com/own.jpg');
    // Coming from an episode with its own picture, the show keeps its own.
    expect(feed.preferArt('https://example.com/own.jpg'), same(feed));
    expect(feed.preferArt(null), same(feed));
  });

  test('signs written as codes are shown as themselves, once', () {
    String shown(String description) => PodcastSource.parseFeed(
      _feed.replaceFirst('&lt;p&gt;Hello &amp;amp; welcome&lt;/p&gt;', '<![CDATA[$description]]>'), 'https://example.com/feed')!.show.description;
    expect(shown('<p>It&#8217;s caf&eacute; &ndash; &#x201C;live&rdquo;&hellip;</p>'), 'It’s café – “live”…');
    expect(shown('R&amp;B&nbsp;&#39;n&#39; a < b, AT&T; &amp;lt;'), "R&B 'n' a < b, AT&T; &lt;");
  });

  test('parses a feed and ignores unsafe enclosures', () {
    final feed = PodcastSource.parseFeed(_feed, 'https://example.com/feed')!;
    expect(feed.show.title, 'Test Show');
    expect(feed.show.artUrl, 'https://example.com/a.jpg');
    expect(feed.show.description, contains('Hello & welcome'));
    expect(feed.episodes.map((e) => e.title), ['Ep 2', 'Ep 1']);
    expect(feed.episodes.first.duration, const Duration(hours: 1, minutes: 2, seconds: 3));
    expect(feed.episodes.first.published, DateTime.utc(2025, 6, 3, 8));
    expect(feed.episodes.last.extension, 'm4a');
    final t = feed.episodes.first.toTrack();
    expect(t.origin, TrackOrigin.podcast);
    expect(t.id, startsWith('pod:'));
    expect(t.id, PodcastSource.episodeId('https://example.com/feed', 'g2'));
  });

  test('a non-feed gives null', () {
    expect(PodcastSource.parseFeed('<html></html>', 'https://x.com/f'), isNull);
    expect(PodcastSource.parseFeed('not xml', 'https://x.com/f'), isNull);
  });

  test('parses directory search results', () {
    final shows = PodcastSource.parseSearch(
      '{"results":[{"feedUrl":"https://a.com/f","collectionName":"A","artistName":"B","artworkUrl600":"https://a.com/i.jpg"},'
      '{"feedUrl":"ftp://a.com/f","collectionName":"Bad"},{"collectionName":"No feed"}]}',
    );
    expect(shows.length, 1);
    expect(shows.single.author, 'B');
    expect(PodcastSource.parseSearch('nope'), isEmpty);
  });

  test('reads the show ids of a chart', () {
    expect(PodcastSource.parseChart('{"feed":{"results":[{"id":"12"},{"id":"x,y"},{"name":"no id"},{"id":"34"}]}}'), ['12', '34']);
    expect(PodcastSource.parseChart('<html>'), isEmpty);
  });

  test('durations', () {
    expect(PodcastSource.parseDuration('90'), const Duration(seconds: 90));
    expect(PodcastSource.parseDuration('12:30'), const Duration(minutes: 12, seconds: 30));
    expect(PodcastSource.parseDuration('abc'), isNull);
  });

  test('library remembers position, finishes, and persists', () async {
    final dir = await Directory.systemTemp.createTemp('pod');
    addTearDown(() => dir.delete(recursive: true));
    final lib = await PodcastLibrary.load(dir);
    final t = PodcastSource.parseFeed(_feed, 'https://example.com/feed')!.episodes.first.toTrack();
    lib.follow(const PodcastShow(feedUrl: 'https://example.com/feed', title: 'Test Show'));
    lib.report(t, const Duration(minutes: 10), t.duration!);
    expect(lib.positionOf(t), const Duration(minutes: 10));
    expect(lib.continueListening.single.id, t.id);
    await lib.flush();
    final again = await PodcastLibrary.load(dir);
    expect(again.positionOf(t), const Duration(minutes: 10));
    expect(again.isFollowing('https://example.com/feed'), isTrue);
    again.report(t, t.duration! - const Duration(seconds: 10), t.duration!);
    expect(again.isPlayed(t), isTrue);
    expect(again.positionOf(t), isNull);
    expect(again.continueListening, isEmpty);
    await again.flush();
  });

  test('an oldest-first feed still gives its newest episodes', () {
    final items = [
      for (var n = 1; n <= 320; n++)
        '<item><title>Ep $n</title><guid>g$n</guid><pubDate>${HttpDate.format(DateTime.utc(2020).add(Duration(days: n)))}</pubDate>'
            '<enclosure url="https://example.com/$n.mp3" type="audio/mpeg"/></item>',
    ];
    String feed(Iterable<String> list) =>
        '<?xml version="1.0"?><rss version="2.0"><channel><title>S</title>${list.join()}</channel></rss>';
    for (final order in [items, items.reversed]) {
      final episodes = PodcastSource.parseFeed(feed(order), 'https://example.com/f')!.episodes;
      expect(episodes, hasLength(PodcastSource.maxEpisodes));
      expect(episodes.first.title, 'Ep 320');
    }
    expect(PodcastSource.parseDuration('NaN'), isNull);
  });

  test('restoring a backup keeps one state per episode', () async {
    final dir = await Directory.systemTemp.createTemp('arion_restore');
    addTearDown(() => dir.delete(recursive: true));
    final lib = await PodcastLibrary.load(dir);
    lib.applySync({}, {'heard:done': true, 'pos:part': {'ms': 90000, 'track': null}});
    lib.restore({'pos:done': {'ms': 60000}, 'heard:part': true, 'heard:other': true});
    expect(lib.syncState().keys.toSet(), {'heard:done', 'pos:part', 'heard:other'});
    // A backup that says both of one episode: it was heard.
    lib.restore({'pos:both': {'ms': 60000}, 'heard:both': true});
    expect(lib.syncState().keys, contains('heard:both'));
    expect(lib.syncState().keys, isNot(contains('pos:both')));
    await lib.flush();
  });
}
