import 'dart:convert';

import 'package:arion/services/podcast_links.dart';
import 'package:arion/sources/podcasts.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Apple Podcasts and fyyd links are known', () {
    final show = PodcastLink.parse('https://podcasts.apple.com/de/podcast/made-up/id123')!;
    expect((show.service, show.id, show.episode, show.country), (PodcastService.apple, '123', null, 'de'));
    expect(PodcastLink.parse('https://podcasts.apple.com/us/podcast/made-up/id123?i=456')!.episode, '456');
    expect(PodcastLink.parse('https://fyyd.de/podcast/made-up/0')!.id, 'made-up');
    for (final other in ['https://music.apple.com/us/album/x/1', 'https://podcasts.apple.com/us/charts', 'https://fyyd.de/about']) {
      expect(PodcastLink.parse(other), isNull, reason: other);
    }
  });

  test('a Spotify link is found in the directories by the show’s name', () async {
    expect(PodcastLink.parse('https://open.spotify.com/intl-de/show/abc123')!.episode, isNull);
    expect(PodcastLink.parse('https://open.spotify.com/track/abc123'), isNull);
    Future<String> page(Uri _) async => '<script id="__NEXT_DATA__" type="application/json">${jsonEncode({
          'props': {
            'pageProps': {
              'state': {
                'data': {
                  'entity': {'name': 'Episode One', 'subtitle': 'Made-Up: Talks'},
                },
              },
            },
          },
        })}</script>';
    final link = PodcastLink.parse('https://open.spotify.com/episode/abc123')!;
    const show = PodcastShow(feedUrl: 'https://example.com/feed', title: 'Made Up Talks');
    final found = await link.find(get: page, search: (_) async => [show]);
    expect((found.show.feedUrl, found.title), ('https://example.com/feed', 'Episode One'));
    expect(link.find(get: page, search: (_) async => []), throwsA(isA<UnknownShow>()));
  });

  test('a code’s link names an old episode', () {
    final link = PodcastLink.parse('https://podcasts.apple.com/us/podcast/x/id123?arion=0123456789abcdef01234567')!;
    expect((link.id, link.episode, link.named), ('123', null, '0123456789abcdef01234567'));
  });

  test('an episode link finds its show and episode', () async {
    final found = await PodcastLink.parse('https://podcasts.apple.com/us/podcast/x/id123?i=456')!.find(
      get: (_) async => jsonEncode({
        'results': [
          {'collectionName': 'Made Up', 'feedUrl': 'https://example.com/feed'},
          {'trackId': 456, 'episodeGuid': 'g-1', 'episodeUrl': 'https://example.com/1.mp3'},
        ],
      }),
    );
    expect(found.show.feedUrl, 'https://example.com/feed');
    expect((found.guid, found.audioUrl), ('g-1', 'https://example.com/1.mp3'));
  });
}
