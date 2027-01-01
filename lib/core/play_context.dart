import 'track.dart';

/// What a queue was started from when it's an album or playlist. Recently
/// played shows these instead of each song, like Spotify.
class PlayContext {
  const PlayContext({
    required this.kind,
    required this.title,
    this.subtitle = '',
    this.artUrl,
    this.playlistId,
    this.trackIds = const [],
    this.pageUrl,
    this.playlistKey,
  });

  /// How many songs are remembered; the rest of a longer list is read again
  /// when it is opened.
  static const mostKept = 300;

  /// One of your playlists (opened by id, so it's always up to date).
  factory PlayContext.playlist(String id, String name) => PlayContext(kind: 'playlist', title: name, playlistId: id);

  static const liked = PlayContext(kind: 'liked', title: 'Liked Songs');

  /// An album or an online playlist: remembered with its songs.
  factory PlayContext.collection({
    required String title,
    required String subtitle,
    required bool isAlbum,
    required List<Track> tracks,
    String? artUrl,
    String? pageUrl,
    String? playlistKey,
  }) =>
      PlayContext(
        kind: isAlbum ? 'album' : 'online',
        title: title,
        subtitle: subtitle,
        artUrl: artUrl ?? tracks.map((t) => t.artUrl).whereType<String>().firstOrNull,
        trackIds: [for (final t in tracks.take(mostKept)) t.id],
        pageUrl: pageUrl,
        playlistKey: playlistKey,
      );

  /// 'playlist', 'liked', 'album' or 'online' (a playlist from a source).
  final String kind;
  final String title;
  final String subtitle;
  final String? artUrl;
  final String? playlistId;
  final List<String> trackIds;
  final String? pageUrl;
  final String? playlistKey;

  /// Same album / playlist (for de-duplicating Recently played).
  String get key => switch (kind) {
        'playlist' => 'playlist:$playlistId',
        'liked' => 'liked',
        _ => '$kind:${pageUrl ?? playlistKey ?? '$title|$subtitle'}',
      };

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'title': title,
        'subtitle': subtitle,
        'artUrl': ?artUrl,
        'playlistId': ?playlistId,
        'tracks': trackIds,
        'pageUrl': ?pageUrl,
        'playlistKey': ?playlistKey,
      };

  factory PlayContext.fromJson(Map<String, dynamic> j) => PlayContext(
        kind: j['kind'] as String,
        title: j['title'] as String? ?? '',
        subtitle: j['subtitle'] as String? ?? '',
        artUrl: j['artUrl'] as String?,
        playlistId: j['playlistId'] as String?,
        trackIds: ((j['tracks'] as List?) ?? const []).cast<String>(),
        pageUrl: j['pageUrl'] as String?,
        playlistKey: j['playlistKey'] as String?,
      );
}

/// One entry of Recently played: a song played on its own, or an album /
/// playlist you played from.
class RecentItem {
  RecentItem.song(Track this.track) : context = null;
  RecentItem.from(PlayContext this.context) : track = null;

  final Track? track;
  final PlayContext? context;

  /// When it was played (milliseconds); 0 when from before this was kept.
  int at = 0;

  String get key => track != null ? 'song:${track!.id}' : context!.key;

  Map<String, dynamic> toJson() => {
    ...track != null ? track!.toJson() : {'context': context!.toJson()},
    if (at > 0) 'at': at,
  };

  /// Old files stored plain songs; those still load.
  factory RecentItem.fromJson(Map<String, dynamic> j) => (j['context'] is Map
      ? RecentItem.from(PlayContext.fromJson((j['context'] as Map).cast()))
      : RecentItem.song(Track.fromJson(j)))..at = j['at'] is int ? j['at'] as int : 0;
}
