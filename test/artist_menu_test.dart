import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/audius.dart';
import 'package:arion/sources/bandcamp.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:flutter_test/flutter_test.dart';

Track song(String artist) => Track(id: 'yt:$artist', title: 'x', artist: artist, origin: TrackOrigin.youtube);

void main() {
  test('a song a blocked artist is on in any way is blocked, and it is kept', () async {
    final folder = await Directory.systemTemp.createTemp('arion_block');
    addTearDown(() => folder.delete(recursive: true));
    final user = await UserLibrary.load(directory: folder);
    user.setBlocked('Paper Ferries', true);
    expect(user.isBlocked('paper ferries '), isTrue);
    expect(user.blocks(song('Paper Ferries')), isTrue);
    expect(user.blocks(song('Paper Ferries, Lamp Post')), isTrue);
    expect(user.blocks(song('Lamp Post, Paper Ferries')), isTrue);
    expect(user.blocks(Track(id: 'yt:f', title: 'Tide (feat. Paper Ferries)', artist: 'Lamp Post', origin: TrackOrigin.youtube)), isTrue);
    expect(user.blocks(song('Lamp Post')), isFalse);
    expect(user.blocks(song('Paper Ferries Club')), isFalse);
    await user.flush();
    final again = await UserLibrary.load(directory: folder);
    expect(again.isBlocked('Paper Ferries'), isTrue);
    again.setBlocked('Paper Ferries', false);
    expect(again.blocks(song('Paper Ferries')), isFalse);
  });

  test('a Bandcamp shop is offered only where the page links one', () {
    const page = 'https://ferries.bandcamp.com';
    expect(BandcampSource.merchPage('<a href="/merch">merch</a>', page), '$page/merch');
    expect(BandcampSource.merchPage('<a href="/music">music</a>', page), isNull);
  });

  test('a YouTube shop comes from the artist’s own channel only', () {
    Map<String, dynamic> channel(String id, String title, String badge) => {
          'channelRenderer': {'channelId': id, 'title': {'simpleText': title}, 'ownerBadges': [{'metadataBadgeRenderer': {'style': badge}}]},
        };
    final found = {'contents': [channel('UCfan', 'Paper Ferries', 'BADGE_STYLE_TYPE_VERIFIED'), channel('UCown', 'PaperFerries', 'BADGE_STYLE_TYPE_VERIFIED_ARTIST')]};
    expect(YouTubeMusicSource.officialChannel(found, 'Paper Ferries'), 'UCown');
    expect(YouTubeMusicSource.officialChannel(found, 'Someone Else'), isNull);
    expect(YouTubeMusicSource.storePage('{"url":"/@paperferries/store"}'), 'https://www.youtube.com/@paperferries/store');
    expect(YouTubeMusicSource.storePage('{"url":"/@paperferries/videos"}'), isNull);
  });

  test('Merch opens the shop the products are sold on', () {
    String tab(List<String> links) => '<script>var ytInitialData = ${jsonEncode({
          'items': [for (final link in links) {'verticalProductCardRenderer': {'thumbnail': {'url': 'https://encrypted-tbn1.gstatic.com/x'}, 'go': {'url': link}}}],
        })};</script>';
    expect(YouTubeMusicSource.ownShop(tab(['https://store.ferries.example/products/hat', 'https://www.youtube.com/redirect?q=https%3A%2F%2Fstore.ferries.example%2Fa'])), 'https://store.ferries.example/');
    // A marketplace's front page isn't theirs, nor is one seller of many.
    expect(YouTubeMusicSource.ownShop(tab(['https://www.amazon.de/dp/1'])), isNull);
    expect(YouTubeMusicSource.ownShop(tab(['https://a.example/1', 'https://b.example/2'])), isNull);
    expect(YouTubeMusicSource.ownShop('<html></html>'), isNull);
  });

  test('an Audius profile’s links are only web addresses and account names', () {
    final links = AudiusSource.linksOf({'website': 'www.ferries.example', 'instagram_handle': '@ferries', 'twitter_handle': 'a/b?c', 'tiktok_handle': ''});
    expect(links.map((l) => l.url), ['https://www.ferries.example', 'https://www.instagram.com/ferries']);
    expect(AudiusSource.linksOf({'website': 'javascript:alert(1)'}), isEmpty);
    expect(AudiusSource.linksOf({'website': 'file:///etc/hosts'}), isEmpty);
  });

  test('an artist’s monthly audience and subscribers are read from their page', () {
    Map<String, dynamic> runs(String text) => {'runs': [{'text': text}]};
    final found = YouTubeMusicSource.audienceOf({
      'header': {'musicImmersiveHeaderRenderer': {'monthlyListenerCount': runs('163M monthly audience'), 'subscriptionButton': {'subscribeButtonRenderer': {'subscriberCountText': runs('13.8M')}}}},
    });
    expect((found.monthly, found.subscribers), ('163M', '13.8M'));
    expect(YouTubeMusicSource.audienceOf({}).monthly, isNull);
  });

  test('“Fans also like” takes the artists of a page, not its albums or channels', () {
    Map<String, dynamic> card(String id, String type, String name) => {'musicTwoRowItemRenderer': {
      'title': {'runs': [{'text': name}]},
      'navigationEndpoint': {'browseEndpoint': {'browseId': id, 'browseEndpointContextSupportedConfigs': {'browseEndpointContextMusicConfig': {'pageType': type}}}},
    }};
    final fans = YouTubeMusicSource.fansOf({'contents': [
      card('UC1', 'MUSIC_PAGE_TYPE_ARTIST', 'Lamp Post'),
      card('MPRE1', 'MUSIC_PAGE_TYPE_ALBUM', 'Tides'),
      card('UC2', 'MUSIC_PAGE_TYPE_USER_CHANNEL', 'Someone'),
      card('UC1', 'MUSIC_PAGE_TYPE_ARTIST', 'Lamp Post'),
    ]});
    expect(fans.map((f) => f.title), ['Lamp Post']);
  });
}
