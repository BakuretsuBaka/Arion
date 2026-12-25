import 'dart:convert';

import 'package:arion/core/track.dart';
import 'package:arion/services/podcast_share.dart';
import 'package:arion/sources/podcasts.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const feed = 'https://example.com/feed';
  final episode = Track(
      id: PodcastSource.episodeId(feed, 'g-1'), title: 'One', artist: 'Made Up', album: 'Made Up',
      origin: TrackOrigin.podcast, uri: 'https://example.com/1.mp3', albumId: feed);

  Future<String> apple(Uri uri) async => jsonEncode({
        'results': uri.path == '/search'
            ? [
                {'feedUrl': 'http://example.com/feed/', 'collectionId': 5, 'collectionViewUrl': 'https://podcasts.apple.com/us/podcast/x/id5?uo=4'},
              ]
            : [
                {'wrapperType': 'podcastEpisode', 'episodeGuid': 'g-1', 'trackViewUrl': 'https://podcasts.apple.com/us/podcast/x/id5?i=9&uo=4'},
              ],
      });

  test('a listed show and episode get their Apple links', () async {
    final share = PodcastShare(get: apple, source: PodcastSource());
    expect(await share.show(feed, 'Made Up'), 'https://podcasts.apple.com/us/podcast/x/id5');
    expect(await share.episode(episode), 'https://podcasts.apple.com/us/podcast/x/id5?i=9');
  });

  test('without Apple, the feed and the audio file do', () async {
    final share = PodcastShare(get: (_) async => throw Exception('no network'));
    expect(await share.show(feed, 'Made Up'), feed);
    expect(await share.episode(episode), 'https://example.com/1.mp3');
    // A code takes only what Arion can play.
    expect(await share.episode(episode, playable: true), 'https://example.com/1.mp3');
  });

  test('a paid feed’s own key is never handed out', () async {
    for (final url in [
      'https://www.patreon.com/rss/x?auth=abc',
      'https://x.supercast.com/episodes/abc',
      'https://user:pass@example.com/feed',
      'https://example.com/feed?token=abc',
    ]) {
      expect(PodcastShare.isPrivate(url), isTrue, reason: url);
      expect(await PodcastShare(get: apple).show(url, 'Made Up'), isNull);
    }
    expect(PodcastShare.isPrivate('https://example.com/1.mp3?utm_source=rss'), isFalse);
  });
}
