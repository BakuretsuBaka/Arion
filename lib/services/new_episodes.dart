import 'dart:async';

import 'package:flutter/foundation.dart';

import '../sources/podcasts.dart';
import 'player.dart';
import 'podcast_library.dart';
import 'settings.dart';
import 'user_library.dart';

/// For shows set to download new episodes: keeps the newest one on the device
/// and removes it once you've heard it. Looks when Arion starts and every few
/// hours while it runs.
class NewEpisodes {
  NewEpisodes({
    required this.podcasts,
    required this.user,
    required this.settings,
    required this.fetch,
    required this.playingId,
  });

  final PodcastLibrary podcasts;
  final UserLibrary user;
  final SettingsService settings;
  final Future<PodcastFeed> Function(String feedUrl) fetch;

  /// The episode in the player, which is never removed under its feet.
  final String? Function() playingId;

  static const every = Duration(hours: 6);

  Timer? _first, _timer;
  var _shows = <String>{};
  var _wasActive = false;
  var _checking = false;
  var _again = false;

  bool get _active => settings.podcasts && !settings.offlineMode;

  void start([PlayerService? player]) {
    _shows = podcasts.autoDownloadFeeds;
    _wasActive = _active;
    podcasts.addListener(_changed);
    settings.addListener(_changed);
    player?.addListener(sweep);
    // Not in the way of startup.
    _first = Timer(const Duration(seconds: 10), check);
    _timer = Timer.periodic(every, (_) => check());
  }

  void dispose() {
    _first?.cancel();
    _timer?.cancel();
    podcasts.removeListener(_changed);
    settings.removeListener(_changed);
  }

  void _changed() {
    sweep();
    final shows = podcasts.autoDownloadFeeds;
    final more = shows.difference(_shows).isNotEmpty || (_active && !_wasActive);
    _shows = shows;
    _wasActive = _active;
    if (more) unawaited(check());
  }

  /// Removes what was heard to the end, or belongs to a show no longer set to
  /// download.
  void sweep() {
    for (final id in List.of(user.newEpisodes.trackIds)) {
      if (id == playingId()) continue;
      final track = user.stored(id);
      if (track == null || podcasts.isPlayed(track) || !podcasts.autoDownloads(track.albumId ?? '')) {
        user.dropNewEpisode(id);
      }
    }
  }

  Future<void> check() async {
    if (!_active) return;
    if (_checking) {
      _again = true;
      return;
    }
    _checking = true;
    try {
      do {
        _again = false;
        for (final show in podcasts.shows) {
          if (!podcasts.autoDownloads(show.feedUrl)) continue;
          try {
            final feed = (await fetch(show.feedUrl)).preferArt(show.artUrl);
            // Things may have been switched off while the feed loaded.
            if (_active && podcasts.autoDownloads(show.feedUrl)) _keep(show.feedUrl, feed);
          } catch (e) {
            debugPrint('Could not look for new episodes: ${e.runtimeType}');
          }
        }
      } while (_again);
    } finally {
      _checking = false;
    }
  }

  void _keep(String feedUrl, PodcastFeed feed) {
    if (feed.episodes.isEmpty) return;
    final never = DateTime.fromMillisecondsSinceEpoch(0);
    final newest = feed.episodes.reduce((a, b) => (b.published ?? never).isAfter(a.published ?? never) ? b : a).toTrack();
    if (!podcasts.isPlayed(newest)) user.keepNewEpisode(newest);
    for (final id in List.of(user.newEpisodes.trackIds)) {
      final track = user.stored(id);
      if (id == newest.id || track == null || track.showFeed != feedUrl) continue;
      // An older one you're in the middle of stays until you finish it.
      if (id != playingId() && podcasts.positionOf(track) == null) user.dropNewEpisode(id);
    }
  }
}
