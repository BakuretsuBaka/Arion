import 'dart:io';

import 'package:arion/services/new_episodes.dart';
import 'package:arion/services/podcast_library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/podcasts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('the newest episode is kept until it has been heard', () async {
    final dir = Directory.systemTemp.createTempSync('arion-new-episodes');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance())..podcasts = true;
    final user = await UserLibrary.load(directory: dir);
    final wanted = <String>[];
    user.onWantOffline = (tracks) => wanted.addAll(tracks.map((t) => t.title));
    final podcasts = await PodcastLibrary.load(dir);
    const show = PodcastShow(feedUrl: 'https://example.com/feed', title: 'Show');
    PodcastEpisode episode(String title, int day) => PodcastEpisode(
      id: 'pod:$title',
      title: title,
      audioUrl: 'https://example.com/$title.mp3',
      show: show,
      published: DateTime(2026, 1, day),
    );
    var episodes = [episode('one', 1), episode('two', 2)];
    String? playing;
    final auto = NewEpisodes(
      podcasts: podcasts,
      user: user,
      settings: settings,
      fetch: (_) async => PodcastFeed(show, episodes),
      playingId: () => playing,
    );
    podcasts.follow(show);
    await auto.check();
    expect(user.newEpisodes.trackIds, isEmpty, reason: 'following alone downloads nothing');

    podcasts.setAutoDownload(show.feedUrl, true);
    await auto.check();
    expect(user.newEpisodes.trackIds, ['pod:two']);
    expect(wanted, ['two']);

    episodes = [...episodes, episode('three', 3)];
    await auto.check();
    expect(user.newEpisodes.trackIds, ['pod:three']);

    // Heard to the end, but still in the player: stays until you move on.
    playing = 'pod:three';
    podcasts.setPlayed(user.stored('pod:three')!, true);
    auto.sweep();
    expect(user.newEpisodes.trackIds, ['pod:three']);
    playing = null;
    auto.sweep();
    expect(user.newEpisodes.trackIds, isEmpty);
    await auto.check();
    expect(user.newEpisodes.trackIds, isEmpty, reason: 'a heard one is not fetched again');

    await user.flush();
    await podcasts.flush();
    expect((await PodcastLibrary.load(dir)).autoDownloads(show.feedUrl), isTrue);
  });
}
