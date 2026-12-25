import 'dart:convert';

import 'package:arion/services/podcast_links.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Apple Podcasts and fyyd links are known', () {
    final show = PodcastLink.parse('https://podcasts.apple.com/de/podcast/made-up/id123')!;
    expect((show.apple, show.id, show.episode, show.country), (true, '123', null, 'de'));
    expect(PodcastLink.parse('https://podcasts.apple.com/us/podcast/made-up/id123?i=456')!.episode, '456');
    expect(PodcastLink.parse('https://fyyd.de/podcast/made-up/0')!.id, 'made-up');
    for (final other in ['https://music.apple.com/us/album/x/1', 'https://podcasts.apple.com/us/charts', 'https://fyyd.de/about']) {
      expect(PodcastLink.parse(other), isNull, reason: other);
    }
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
