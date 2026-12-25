import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'page_share.dart';
import '../core/errors.dart';
import '../core/track.dart';
import '../l10n/tr.dart';
import '../sources/archive.dart';
import '../sources/podcasts.dart';
import '../sources/source.dart';
import '../ui/widgets/track_actions.dart' show toast;
import 'songlink.dart' show publicSongLink;
import 'song_code.dart';
import 'settings.dart';
import 'sharing.dart' show shareText;

/// The link to hand out for a podcast show or episode: Apple Podcasts where it
/// is listed there, else what the feed itself gives.
class PodcastShare {
  PodcastShare({Future<String> Function(Uri)? get, this.source}) : _get = get ?? getText;

  final Future<String> Function(Uri) _get;

  /// Reads the feed, for an episode's web page. Null when offline.
  final PodcastSource? source;

  /// An address that may carry the listener's own key to a paid feed, which
  /// must not be handed on.
  static bool isPrivate(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.userInfo.isNotEmpty) return true;
    final host = uri.host.toLowerCase();
    if (const ['patreon.com', 'supercast.com', 'supercast.tech', 'supportingcast.fm'].any((h) => host == h || host.endsWith('.$h'))) return true;
    return uri.queryParameters.keys.any((k) => RegExp(r'auth|token|key|secret|^sig', caseSensitive: false).hasMatch(k));
  }

  static String _bare(String url) => url.replaceFirst(RegExp(r'^https?://'), '').replaceFirst(RegExp(r'/$'), '');

  /// Apple's own "?uo=4" says where the link was found: not part of it.
  static String? _clean(Object? url) {
    final web = PodcastSource.webUrl(url);
    if (web == null) return null;
    final uri = Uri.parse(web);
    final query = {...uri.queryParameters}..remove('uo');
    final bare = uri.replace(query: '').toString().replaceFirst(RegExp(r'\?$'), '');
    return query.isEmpty ? bare : uri.replace(queryParameters: query).toString();
  }

  Future<List<Map>> _apple(String path, Map<String, String> query) async {
    try {
      final json = jsonDecode(await _get(Uri.https('itunes.apple.com', path, query)));
      return ((json is Map ? json['results'] as List? : null) ?? const []).whereType<Map>().toList();
    } catch (e) {
      logError('Could not ask Apple for a podcast link', e);
      return const [];
    }
  }

  /// Apple's entry for the show with this feed.
  Future<Map?> _listed(String feedUrl, String title) async {
    final found = await _apple('/search', {'media': 'podcast', 'term': title, 'limit': '25'});
    return found.where((r) => r['feedUrl'] is String && _bare(r['feedUrl'] as String) == _bare(feedUrl)).firstOrNull;
  }

  Future<String?> show(String feedUrl, String title) async {
    if (ArchiveSource.itemOfPage(feedUrl) != null) return feedUrl;
    if (isPrivate(feedUrl)) return null;
    return _clean((await _listed(feedUrl, title))?['collectionViewUrl']) ?? PodcastSource.webUrl(feedUrl);
  }

  /// With [playable], only a link Arion itself can play: not a web page.
  Future<String?> episode(Track t, {bool playable = false}) async {
    final feedUrl = t.albumId;
    final audio = t.uri;
    // A paid feed's episodes are as private as the feed.
    if (feedUrl == null || isPrivate(feedUrl)) return null;
    bool same(Object? guid, Object? url) =>
        (guid is String && PodcastSource.episodeId(feedUrl, guid) == t.id) || (url is String && url == audio);
    if (source != null) {
      final show = await _listed(feedUrl, t.album);
      if (show?['collectionId'] case final Object id) {
        final list = await _apple('/lookup', {'id': '$id', 'media': 'podcast', 'entity': 'podcastEpisode', 'limit': '200'});
        final one = list.where((r) => r['wrapperType'] == 'podcastEpisode' && same(r['episodeGuid'], r['episodeUrl'])).firstOrNull;
        final link = _clean(one?['trackViewUrl']);
        if (link != null) return link;
        // Too old for Apple's list: a code names it by the show's link and
        // Arion's own name for the episode, which is short enough to carry.
        final page = _clean(show?['collectionViewUrl']);
        if (playable && page != null && t.id.startsWith('pod:')) {
          return Uri.parse(page).replace(queryParameters: {'arion': t.id.substring(4)}).toString();
        }
      }
      if (!playable) {
        try {
        final feed = await source!.feed(feedUrl);
        final page = feed.episodes.where((e) => e.id == t.id || e.audioUrl == audio).firstOrNull?.page;
        // Many feeds put the show's own page on every episode: that isn't
        // this episode's link.
        if (page != null && !isPrivate(page) && feed.episodes.where((e) => e.page == page).length == 1) return page;
      } catch (e) {
        logError('Could not read a feed for an episode’s page', e);
        }
      }
    }
    final file = PodcastSource.webUrl(audio);
    return file != null && !isPrivate(file) ? file : null;
  }
}

PodcastShare _shareFor(BuildContext context) {
  final offline = context.read<SettingsService>().offlineMode;
  return PodcastShare(
    source: offline ? null : context.read<PodcastSource>(),
    get: offline ? (_) async => throw const SocketException('Offline') : null,
  );
}

/// A show's link, as its Copy link gives it.
Future<String?> showLink(BuildContext context, String feedUrl, String title) => _shareFor(context).show(feedUrl, title);

/// The Arion code of a podcast episode, or null when there is no link for it
/// to carry: unlike a song, an episode can't be looked for by its name.
Future<String?> podcastCode(BuildContext context, Track t) async {
  // An archive.org episode is a file with a page of its own.
  final link = t.origin == TrackOrigin.podcast ? await _shareFor(context).episode(t, playable: true) : publicSongLink(t);
  if (link == null) return null;
  final code = SongCode(title: t.rawTitle, artist: t.rawArtist, duration: t.duration, link: link).encode();
  // A very long address doesn't fit in a code.
  return SongCode.decode(code)?.link == null ? null : code;
}

/// Copies (on phones: shares) the link of an episode, or with [feedUrl] of a
/// show.
Future<void> sharePodcast(BuildContext context, {Track? episode, String? feedUrl, String title = ''}) async {
  final share = _shareFor(context);
  // With "copied links are Arion links" on, as for songs.
  var link = episode != null && context.read<SettingsService>().shareArionLinks ? await podcastCode(context, episode) : null;
  link ??= episode != null ? await share.episode(episode) : await share.show(feedUrl!, title);
  if (episode == null && link != null && context.mounted && context.read<SettingsService>().shareArionLinks) {
    link = pageCode(CodeKind.show, title: title, subtitle: tr('Podcast'), link: link) ?? link;
  }
  if (!context.mounted) return;
  if (link == null) return toast(context, tr('This podcast has no link that is safe to share'));
  await shareText(context, link, copied: tr('Link copied'));
}
